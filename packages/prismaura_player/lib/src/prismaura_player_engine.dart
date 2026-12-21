import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:prismaura_core/prismaura_core.dart';

/// Cross-platform audio & MV playback engine backed by `media_kit` (libmpv).
/// Lazily initializes native `Player` instances on first actual playback to keep
/// startup lightweight and avoid Windows Hot Restart native disposal issues.
class PrismauraPlayerEngine {
  PrismauraPlayerEngine({
    LocalAudioStreamProxy? streamProxy,
  }) : _proxy = streamProxy ?? LocalAudioStreamProxy() {
    _proxy.onUpstreamError = (targetUrl, statusCode, message) {
      if (_activeProxyTargetUrl == targetUrl && !_errorCtrl.isClosed) {
        _errorCtrl.add('Proxy upstream error ($statusCode): $message');
      }
    };
  }

  static bool get _isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  static bool _mediaKitInitialized = false;

  static void ensureInitialized() {
    if (!_mediaKitInitialized) {
      MediaKit.ensureInitialized();
      _mediaKitInitialized = true;
    }
  }

  final LocalAudioStreamProxy _proxy;
  Player? _audioPlayer;
  Player? _mvPlayer;
  VideoController? _mvVideoController;
  final List<StreamSubscription<dynamic>> _audioSubs = [];

  final _playingCtrl = StreamController<bool>.broadcast();
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferCtrl = StreamController<Duration>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _completedCtrl = StreamController<bool>.broadcast();
  final _errorCtrl = StreamController<String>.broadcast();
  final _volumeCtrl = StreamController<double>.broadcast();

  double _cachedVolume = 85;
  String _lastDemuxerLavfOpts = '';
  bool _repeatOne = false;
  String? _activeProxyTargetUrl;

  static const String _httpReconnectLavfOpts =
      'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_on_http_error=5xx,reconnect_delay_max=3,rw_timeout=8000000';

  Player _ensureAudioPlayer() {
    if (_audioPlayer != null) return _audioPlayer!;
    ensureInitialized();
    final bufferBytes =
        _isDesktop ? 64 * 1024 * 1024 : 32 * 1024 * 1024;
    final p = Player(
      configuration: PlayerConfiguration(
        title: 'PrismAura',
        osc: false,
        bufferSize: bufferBytes,
      ),
    );
    _audioPlayer = p;
    p.setVolume(_cachedVolume);
    p.setPlaylistMode(_repeatOne ? PlaylistMode.single : PlaylistMode.none);
    // Pre-buffer full tracks into RAM (64 MiB / 300s on desktop, 32 MiB / 180s
    // on mobile) so signed CDN URLs (e.g. QQ vkey) expire safely AFTER the whole
    // track is already buffered locally, preventing mid-song drops/auto-pauses.
    unawaited(_configureReadAheadCache(p.platform));
    _audioSubs.addAll([
      p.stream.playing.listen(_playingCtrl.add),
      p.stream.position.listen(_positionCtrl.add),
      p.stream.duration.listen(_durationCtrl.add),
      p.stream.buffer.listen(_bufferCtrl.add),
      p.stream.buffering.listen(_bufferingCtrl.add),
      p.stream.completed.listen(_completedCtrl.add),
      p.stream.error.listen(_errorCtrl.add),
      p.stream.volume.listen((v) {
        _cachedVolume = v;
        _volumeCtrl.add(v);
      }),
    ]);
    return p;
  }

  Player get mvPlayer {
    ensureInitialized();
    return _mvPlayer ??= Player(
      configuration: const PlayerConfiguration(
        title: 'PrismAura MV',
        osc: false,
      ),
    );
  }

  VideoController get mvVideoController =>
      _mvVideoController ??= VideoController(mvPlayer);

  Stream<bool> get playingStream => _playingCtrl.stream;
  Stream<Duration> get positionStream => _positionCtrl.stream;
  Stream<Duration> get durationStream => _durationCtrl.stream;
  Stream<Duration> get bufferStream => _bufferCtrl.stream;
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  Stream<bool> get completedStream => _completedCtrl.stream;
  Stream<String> get errorStream => _errorCtrl.stream;
  Stream<double> get volumeStream => _volumeCtrl.stream;

  bool get isPlaying => _audioPlayer?.state.playing ?? false;
  Duration get position => _audioPlayer?.state.position ?? Duration.zero;
  Duration get duration => _audioPlayer?.state.duration ?? Duration.zero;
  double get volume => _audioPlayer?.state.volume ?? _cachedVolume;

  bool isHeadCached(String url) => _proxy.headCache.contains(url);

  /// Prefetches the first ~512 KiB into bounded RAM cache for QMC2-proxied tracks.
  /// Direct unencrypted streams open straight in libmpv for lowest CPU & best FLAC/seek reliability.
  Future<bool> prefetchAudioHead(MediaSource source) {
    if (source.url.isEmpty ||
        source.ekey == null ||
        source.ekey!.trim().isEmpty) {
      return Future.value(false);
    }
    return _proxy.headCache.prefetch(
      source.url,
      headers: source.effectiveHeaders,
    );
  }

  /// Plays a resolved [MediaSource], automatically handling:
  /// - Precached head bytes (~10s) via [LocalAudioStreamProxy] for instant start
  /// - QMC2 (`ekey`) on-the-fly decryption via [LocalAudioStreamProxy]
  /// - CENC (`cek`) ClearKey decryption via FFmpeg/mpv `decryption_key`
  Future<void> playAudioSource(
    MediaSource source, {
    Duration? startPosition,
    bool autoPlay = true,
  }) async {
    final player = _ensureAudioPlayer();
    final native = player.platform;

    String openUrl = source.url;
    final isRemote =
        openUrl.startsWith('http://') || openUrl.startsWith('https://');
    Map<String, String> headers = isRemote ? source.effectiveHeaders : const {};

    var targetLavfOpts = '';
    _activeProxyTargetUrl = null;
    if (isRemote && source.ekey != null && source.ekey!.trim().isNotEmpty) {
      final cipher = Qmc2Cipher.fromEkey(source.ekey!);
      _activeProxyTargetUrl = source.url;
      openUrl = await _proxy.register(
        targetUrl: source.url,
        headers: headers,
        qmc2Cipher: cipher,
      );
      headers = const {};
      targetLavfOpts = _httpReconnectLavfOpts;
    } else if (isRemote && source.cek != null && source.cek!.trim().isNotEmpty) {
      final hexKey = CencKey.toHex(source.cek!);
      targetLavfOpts = '$_httpReconnectLavfOpts,decryption_key=$hexKey';
    } else if (isRemote) {
      targetLavfOpts = _httpReconnectLavfOpts;
    }

    if (_lastDemuxerLavfOpts != targetLavfOpts) {
      await _setMpvProperty(native, 'demuxer-lavf-o', targetLavfOpts);
      _lastDemuxerLavfOpts = targetLavfOpts;
    }

    await player.open(
      Media(
        openUrl,
        httpHeaders: headers.isEmpty ? null : headers,
        start: startPosition,
      ),
      play: autoPlay,
    );
  }

  /// Plays an MV with optional DASH separate `audioUrl` merging and fallback URLs.
  Future<void> playMvSource(
    MvSource mv, {
    Duration? startPosition,
  }) async {
    final player = mvPlayer;
    final native = player.platform;
    final headers = mv.effectiveHeaders;

    await _setMpvProperty(native, 'audio-files', '');

    final videoCandidates = [mv.url, ...mv.backupUrls];
    final audioCandidates = [
      if (mv.audioUrl != null && mv.audioUrl!.isNotEmpty) mv.audioUrl!,
      ...mv.backupAudioUrls,
    ];

    Object? lastError;
    for (var i = 0; i < videoCandidates.length; i++) {
      final vUrl = videoCandidates[i];
      try {
        if (audioCandidates.isNotEmpty) {
          final aUrl = i < audioCandidates.length
              ? audioCandidates[i]
              : audioCandidates.first;
          await _setMpvProperty(native, 'audio-files', aUrl);
        }
        await player.open(
          Media(
            vUrl,
            httpHeaders: headers.isEmpty ? null : headers,
            start: startPosition,
          ),
          play: true,
        );
        return;
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
  }

  /// Stops and completely disposes the MV player + GPU video buffers (~50-80 MiB)
  /// immediately on leaving the MV page; recreated lazily if another MV is played.
  Future<void> stopMv() async {
    final p = _mvPlayer;
    _mvPlayer = null;
    _mvVideoController = null;
    if (p == null) return;
    try {
      await p.stop();
    } catch (_) {}
    try {
      await p.dispose();
    } catch (_) {}
  }

  Future<void> play() async => _audioPlayer?.play();
  Future<void> pause() async => _audioPlayer?.pause();
  Future<void> playOrPause() async => _audioPlayer?.playOrPause();
  Future<void> stop() async => _audioPlayer?.stop();
  Future<void> seek(Duration position) async => _audioPlayer?.seek(position);

  /// Reinitializes libmpv's native audio output (e.g. CoreAudio `ao_audiounit`
  /// on iOS after an `AVAudioSession` interruption tears down the AudioUnit).
  Future<void> reloadAudioOutput() async {
    final platform = _audioPlayer?.platform;
    try {
      if (platform is NativePlayer) {
        await platform.command(['ao-reload']);
      }
    } catch (_) {}
  }

  /// Ensures audio output is actually running after an OS audio session
  /// interruption (e.g. iOS CoreAudio AudioUnit suspension). Reloads the native
  /// audio output, seeks to [position], and issues `play()` so a silently
  /// stalled `AudioUnit` resumes producing sound.
  Future<bool> ensurePlayingOrKick(Duration position) async {
    final p = _audioPlayer;
    if (p == null) return false;
    await reloadAudioOutput();
    if (position > Duration.zero) {
      await p.seek(position);
    }
    await p.play();
    return p.state.playing;
  }

  Future<void> setVolume(double volume) async {
    _cachedVolume = volume.clamp(0, 100);
    _volumeCtrl.add(_cachedVolume);
    await _audioPlayer?.setVolume(_cachedVolume);
  }

  /// Enables native `libmpv` single-track looping (`PlaylistMode.single`) so
  /// repeating the current song loops seamlessly from RAM with zero reload.
  Future<void> setRepeatOne(bool enabled) async {
    _repeatOne = enabled;
    await _audioPlayer
        ?.setPlaylistMode(enabled ? PlaylistMode.single : PlaylistMode.none);
  }

  Future<void> _configureReadAheadCache(dynamic platform) async {
    await _setMpvProperty(platform, 'cache', 'yes');
    await _setMpvProperty(platform, 'cache-pause-initial', 'no');
    await _setMpvProperty(platform, 'cache-pause-wait', '0.2');
    await _setMpvProperty(platform, 'cache-secs', _isDesktop ? '300' : '180');
    await _setMpvProperty(
      platform,
      'demuxer-readahead-secs',
      _isDesktop ? '300' : '180',
    );
    await _setMpvProperty(
      platform,
      'demuxer-max-bytes',
      _isDesktop ? '67108864' : '33554432',
    );
    await _setMpvProperty(
      platform,
      'demuxer-max-back-bytes',
      _isDesktop ? '20971520' : '12582912',
    );
  }

  Future<void> _setMpvProperty(
    dynamic platform,
    String key,
    String value,
  ) async {
    try {
      if (platform is NativePlayer) {
        await platform.setProperty(key, value);
      }
    } catch (_) {}
  }

  Future<void> dispose() async {
    for (final s in _audioSubs) {
      await s.cancel();
    }
    _audioSubs.clear();
    await _audioPlayer?.dispose();
    await _mvPlayer?.dispose();
    await _proxy.stop();
    await _playingCtrl.close();
    await _positionCtrl.close();
    await _durationCtrl.close();
    await _bufferCtrl.close();
    await _bufferingCtrl.close();
    await _completedCtrl.close();
    await _errorCtrl.close();
    await _volumeCtrl.close();
    _audioPlayer = null;
    _mvPlayer = null;
    _mvVideoController = null;
  }
}
