import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:prismaura_core/prismaura_core.dart';

class NetworkSampleEvent {
  const NetworkSampleEvent({
    required this.trackKey,
    required this.bytesPerSec,
    required this.bytesDelta,
    this.ttfbMs,
    this.totalTrackBytes,
  });

  final String trackKey;
  final double bytesPerSec;
  final int bytesDelta;
  final int? ttfbMs;
  final int? totalTrackBytes;
}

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
    _proxy.onNetworkSample = ({
      required String trackKey,
      required double bytesPerSec,
      required int bytesDelta,
      int? ttfbMs,
      int? totalTrackBytes,
    }) {
      if (!_networkSampleCtrl.isClosed) {
        _networkSampleCtrl.add(NetworkSampleEvent(
          trackKey: trackKey,
          bytesPerSec: bytesPerSec,
          bytesDelta: bytesDelta,
          ttfbMs: ttfbMs,
          totalTrackBytes: totalTrackBytes,
        ));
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
  final _networkSampleCtrl = StreamController<NetworkSampleEvent>.broadcast();

  double _cachedVolume = 85;
  String _lastDemuxerLavfOpts = '';
  bool _repeatOne = false;
  String? _activeProxyTargetUrl;
  int _lastReadAheadSecs = -1;
  int _lastMaxBytes = -1;
  Future<void>? _cacheConfigFuture;

  static const String _httpReconnectLavfOpts =
      'seg_max_retry=5,strict=experimental,reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_on_http_error=5xx,reconnect_delay_max=3,rw_timeout=8000000';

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
    // Pre-buffer full tracks into RAM (64 MiB / 600s on desktop, 32 MiB / 300s
    // on mobile). Awaited in playAudioSource() BEFORE player.open() so the very
    // first track never races with libmpv's small default read-ahead!
    _cacheConfigFuture = _configureReadAheadCache(p.platform);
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
  Stream<NetworkSampleEvent> get networkSampleStream =>
      _networkSampleCtrl.stream;

  bool get isPlaying => _audioPlayer?.state.playing ?? false;
  Duration get position => _audioPlayer?.state.position ?? Duration.zero;
  Duration get duration => _audioPlayer?.state.duration ?? Duration.zero;
  double get volume => _audioPlayer?.state.volume ?? _cachedVolume;

  bool isHeadCached(String url) => _proxy.headCache.contains(url);

  /// Silently swaps the active proxy session's upstream signed URL/headers/cipher
  /// in place when a background re-sign succeeds (e.g. after HTTP 403 while RAM
  /// buffer is still healthy), so `libmpv` never pauses or drops audio.
  bool updateActiveProxySource(MediaSource fresh) {
    final oldUrl = _activeProxyTargetUrl;
    if (oldUrl == null || fresh.url.isEmpty) return false;
    final cipher = (fresh.ekey != null && fresh.ekey!.trim().isNotEmpty)
        ? Qmc2Cipher.fromEkey(fresh.ekey!)
        : null;
    final count = _proxy.updateSession(
      oldTargetUrl: oldUrl,
      newTargetUrl: fresh.url,
      newHeaders: fresh.effectiveHeaders,
      newCipher: cipher,
    );
    if (count > 0) {
      _activeProxyTargetUrl = fresh.url;
      return true;
    }
    return false;
  }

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
  /// - Single-stream playback + transparent disk caching via [LocalAudioStreamProxy]
  /// - Transparent HTTP 401/403/410 re-sign & Range resume via [onRefreshSource]
  /// - QMC2 (`ekey`) on-the-fly decryption via [LocalAudioStreamProxy]
  /// - CENC (`cek`) ClearKey decryption via FFmpeg/mpv `decryption_key`
  /// - Two-stage bandwidth-saving read-ahead (small 20s/6MiB start window;
  ///   call [expandReadAheadBuffer] after 5s of stable playback).
  Future<void> playAudioSource(
    MediaSource source, {
    Duration? startPosition,
    bool autoPlay = true,
    String? trackKey,
    String? preferredQuality,
    ProxySourceRefresher? onRefreshSource,
    AudioDiskCache? diskCache,
  }) async {
    final player = _ensureAudioPlayer();
    final native = player.platform;
    if (_cacheConfigFuture != null) {
      await _cacheConfigFuture;
    }

    String openUrl = source.url;
    final isRemote =
        openUrl.startsWith('http://') || openUrl.startsWith('https://');
    Map<String, String> headers = isRemote ? source.effectiveHeaders : const {};

    // Keep a rock-solid sliding cushion ahead of playback right from second 0
    // (PC: 60s / 20 MiB, mobile: 45s / 14 MiB). Unlike 600s/64MiB it won't
    // blindly pull a whole lossless album on rapid skips, and unlike 15s/4MiB
    // it never starves on brief network hiccups.
    if (isRemote) {
      await _applyReadAheadWindow(
        native,
        readAheadSecs: _isDesktop ? 60 : 45,
        maxBytes: _isDesktop ? 20 * 1024 * 1024 : 14 * 1024 * 1024,
      );
    }

    // Immediately cancel any previous track's in-flight upstream HTTP stream
    // so track switches stop wasted traffic and never pollute the new cache.
    cancelActiveProxySession();

    var targetLavfOpts = '';
    _activeProxyTargetUrl = null;
    final isCenc = source.cek != null && source.cek!.trim().isNotEmpty;
    final hasEkey = source.ekey != null && source.ekey!.trim().isNotEmpty;
    final useUnifiedProxy = isRemote && !isCenc;
    if (useUnifiedProxy) {
      final cipher = hasEkey ? Qmc2Cipher.fromEkey(source.ekey!) : null;
      _activeProxyTargetUrl = source.url;
      openUrl = await _proxy.register(
        targetUrl: source.url,
        headers: headers,
        qmc2Cipher: cipher,
        trackKey: trackKey,
        preferredQuality: preferredQuality,
        actualQuality: source.quality ?? preferredQuality,
        onRefreshSource: onRefreshSource,
        diskCache: diskCache,
      );
      headers = const {};
      targetLavfOpts = _httpReconnectLavfOpts;
    } else if (isRemote && isCenc) {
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

  /// Immediately cancels the active track's upstream proxy download(s).
  void cancelActiveProxySession() {
    final oldUrl = _activeProxyTargetUrl;
    if (oldUrl != null) {
      _proxy.cancelSessionsForUrl(oldUrl);
      _activeProxyTargetUrl = null;
    }
  }

  /// Dynamically updates `libmpv`'s sliding read-ahead window (deduplicated to
  /// skip redundant IPC calls when unchanged). Passing `readAheadSecs: 0`
  /// pauses unnecessary upstream fetching while preserving existing cache.
  Future<void> applyBufferWindow({
    required int readAheadSecs,
    required int maxBytes,
  }) async {
    final platform = _audioPlayer?.platform;
    if (platform == null) return;
    if (_lastReadAheadSecs == readAheadSecs && _lastMaxBytes == maxBytes) {
      return;
    }
    await _applyReadAheadWindow(
      platform,
      readAheadSecs: readAheadSecs,
      maxBytes: maxBytes,
    );
  }

  /// Ensures libmpv's sliding buffer stays comfortably ahead (PC: 60s/20MiB,
  /// mobile: 45s/14MiB) without blindly pulling the entire file upfront.
  Future<void> expandReadAheadBuffer() async {
    await applyBufferWindow(
      readAheadSecs: _isDesktop ? 60 : 45,
      maxBytes: _isDesktop ? 20 * 1024 * 1024 : 14 * 1024 * 1024,
    );
  }

  Future<void> _applyReadAheadWindow(
    dynamic platform, {
    required int readAheadSecs,
    required int maxBytes,
  }) async {
    _lastReadAheadSecs = readAheadSecs;
    _lastMaxBytes = maxBytes;
    await _setMpvProperty(platform, 'cache-secs', '$readAheadSecs');
    await _setMpvProperty(platform, 'demuxer-readahead-secs', '$readAheadSecs');
    await _setMpvProperty(platform, 'demuxer-max-bytes', '$maxBytes');
  }

  Future<void> _configureReadAheadCache(dynamic platform) async {
    await _setMpvProperty(platform, 'cache', 'yes');
    await _setMpvProperty(platform, 'force-seekable', 'yes');
    await _setMpvProperty(platform, 'cache-pause-initial', 'no');
    await _setMpvProperty(platform, 'cache-pause-wait', '0.5');
    await _applyReadAheadWindow(
      platform,
      readAheadSecs: _isDesktop ? 60 : 45,
      maxBytes: _isDesktop ? 20 * 1024 * 1024 : 14 * 1024 * 1024,
    );
    await _setMpvProperty(
      platform,
      'demuxer-max-back-bytes',
      _isDesktop ? '12582912' : '8388608',
    );
    await _setMpvProperty(
      platform,
      'demuxer-lavf-buffersize',
      _isDesktop ? '1048576' : '524288',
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
    await _networkSampleCtrl.close();
    _audioPlayer = null;
    _mvPlayer = null;
    _mvVideoController = null;
    _cacheConfigFuture = null;
    _activeProxyTargetUrl = null;
    _lastReadAheadSecs = -1;
    _lastMaxBytes = -1;
  }
}
