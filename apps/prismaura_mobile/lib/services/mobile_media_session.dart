import 'dart:async';

import 'package:audio_service/audio_service.dart' as audio_svc;
import 'package:flutter/foundation.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart' as app;
import '../widgets/artwork_image.dart';
import 'artwork_disk_cache.dart';

/// Bridges PrismAura's shared [PlaybackNotifier] to iOS Control Center / Lock Screen
/// (`MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`) and Android Media Notification
/// (`MediaSessionCompat` + foreground `AudioService`) without altering `app_providers.dart`.
class PrismMediaSessionHandler extends audio_svc.BaseAudioHandler
    with audio_svc.SeekHandler {
  static PrismMediaSessionHandler? instance;

  static Future<PrismMediaSessionHandler?> ensureInitialized() async {
    if (instance != null) return instance;
    try {
      final handler = await audio_svc.AudioService.init<PrismMediaSessionHandler>(
        builder: () => PrismMediaSessionHandler(),
        config: const audio_svc.AudioServiceConfig(
          androidNotificationChannelId:
              'com.prismaura.prismaura_mobile.channel.audio',
          androidNotificationChannelName: 'PrismAura 播放控制',
          androidNotificationOngoing: false,
          androidStopForegroundOnPause: false,
          androidNotificationIcon: 'mipmap/ic_launcher',
        ),
      );
      instance = handler;
      return handler;
    } catch (e) {
      debugPrint('[PrismAura MediaSession] init failed: $e');
      return null;
    }
  }

  app.PlaybackNotifier? _notifier;
  String? _lastItemKey;
  Duration? _lastDuration;
  bool? _lastPlaying;
  bool? _lastBuffering;
  int _lastPositionSyncMs = 0;

  void attach(app.PlaybackNotifier notifier, app.PlaybackState initial) {
    _notifier = notifier;
    syncFromPlayback(initial, force: true);
  }

  void detach(app.PlaybackNotifier notifier) {
    if (identical(_notifier, notifier)) {
      _notifier = null;
    }
  }

  void syncFromPlayback(app.PlaybackState s, {bool force = false}) {
    final track = s.currentTrack;
    if (track == null) {
      if (_lastItemKey != null || force) {
        _lastItemKey = null;
        _lastDuration = null;
        _lastPlaying = false;
        _lastBuffering = false;
        mediaItem.add(null);
        playbackState.add(
          audio_svc.PlaybackState(
            controls: const [],
            processingState: audio_svc.AudioProcessingState.idle,
            playing: false,
          ),
        );
      }
      return;
    }

    final effectiveDuration =
        s.duration > Duration.zero ? s.duration : (track.duration ?? Duration.zero);
    final itemKey = '${track.key}|${track.artwork ?? ''}';
    if (force || itemKey != _lastItemKey || effectiveDuration != _lastDuration) {
      _lastItemKey = itemKey;
      _lastDuration = effectiveDuration;
      final rawArt = cleanArtworkUrl(track.artwork);
      final cachedArt =
          rawArt.startsWith('http') ? ArtworkDiskCache.instance.getCachedFileSync(rawArt) : null;
      final baseItem = audio_svc.MediaItem(
        id: track.key,
        title: decodeHtmlEntities(track.title),
        artist: decodeHtmlEntities(track.artist),
        album: track.album.trim().isNotEmpty
            ? decodeHtmlEntities(track.album)
            : null,
        duration: effectiveDuration > Duration.zero ? effectiveDuration : null,
        artUri: cachedArt != null ? Uri.file(cachedArt.path) : null,
      );
      mediaItem.add(baseItem);

      if (cachedArt == null && rawArt.startsWith('http')) {
        final targetKey = itemKey;
        unawaited(
          ArtworkDiskCache.instance.getOrFetch(rawArt).then((file) {
            if (file == null || _lastItemKey != targetKey) return;
            mediaItem.add(baseItem.copyWith(artUri: Uri.file(file.path)));
          }),
        );
      }
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final stateChanged = force ||
        _lastPlaying != s.isPlaying ||
        _lastBuffering != s.isBuffering;
    // Sync position to native MediaSession on state changes or every ~1.5s
    // (native OS extrapolates playback position smoothly using speed).
    if (!stateChanged && (nowMs - _lastPositionSyncMs) < 1500) {
      return;
    }
    _lastPlaying = s.isPlaying;
    _lastBuffering = s.isBuffering;
    _lastPositionSyncMs = nowMs;

    final processing = s.isBuffering
        ? audio_svc.AudioProcessingState.buffering
        : audio_svc.AudioProcessingState.ready;

    playbackState.add(
      audio_svc.PlaybackState(
        controls: [
          audio_svc.MediaControl.skipToPrevious,
          s.isPlaying
              ? audio_svc.MediaControl.pause
              : audio_svc.MediaControl.play,
          audio_svc.MediaControl.skipToNext,
        ],
        systemActions: const {
          audio_svc.MediaAction.seek,
          audio_svc.MediaAction.seekForward,
          audio_svc.MediaAction.seekBackward,
          audio_svc.MediaAction.playPause,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processing,
        playing: s.isPlaying,
        updatePosition: s.position,
        bufferedPosition: s.buffered,
        speed: s.isPlaying ? 1.0 : 0.0,
      ),
    );
  }

  @override
  Future<void> play() async {
    final n = _notifier;
    if (n == null) return;
    if (_lastPlaying != true) {
      await n.togglePlayPause();
    }
  }

  @override
  Future<void> pause() async {
    final n = _notifier;
    if (n == null) return;
    if (_lastPlaying == true) {
      await n.togglePlayPause();
    }
  }

  @override
  Future<void> skipToNext() async {
    await _notifier?.next();
  }

  @override
  Future<void> skipToPrevious() async {
    await _notifier?.previous();
  }

  @override
  Future<void> seek(Duration position) async {
    await _notifier?.seek(position);
  }

  @override
  Future<void> stop() async {
    final n = _notifier;
    if (n != null && _lastPlaying == true) {
      await n.togglePlayPause();
    }
    await super.stop();
  }
}
