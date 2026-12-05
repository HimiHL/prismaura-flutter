import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_providers.dart';

enum SleepTimerMode {
  off,
  countdown,
  afterCurrentTrack,
}

class SleepTimerState {
  const SleepTimerState({
    this.mode = SleepTimerMode.off,
    this.totalDuration = Duration.zero,
    this.remaining = Duration.zero,
    this.finishCurrentTrack = false,
    this.waitingTrackEnd = false,
    this.activePresetMinutes,
  });

  final SleepTimerMode mode;
  final Duration totalDuration;
  final Duration remaining;

  /// Classic NetEase option: when countdown reaches 00:00, wait until the
  /// currently playing song finishes before pausing.
  final bool finishCurrentTrack;

  /// True once countdown reached 0 (or mode == afterCurrentTrack) and we are
  /// waiting for the current track to end.
  final bool waitingTrackEnd;

  /// Preset minutes if chosen from quick presets (10/15/30/45/60/90), else null.
  final int? activePresetMinutes;

  bool get isActive => mode != SleepTimerMode.off;

  String get shortLabel {
    if (!isActive) return '未开启';
    if (waitingTrackEnd || mode == SleepTimerMode.afterCurrentTrack) {
      return '播完本首';
    }
    return formatRemaining(remaining);
  }

  static String formatRemaining(Duration d) {
    final ms = d.inMilliseconds;
    final totalSecs = ms <= 0 ? 0 : (ms + 999) ~/ 1000;
    final h = totalSecs ~/ 3600;
    final m = (totalSecs % 3600) ~/ 60;
    final s = totalSecs % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    if (h > 0) return '$h:$mm:$ss';
    return '$mm:$ss';
  }

  SleepTimerState copyWith({
    SleepTimerMode? mode,
    Duration? totalDuration,
    Duration? remaining,
    bool? finishCurrentTrack,
    bool? waitingTrackEnd,
    int? activePresetMinutes,
    bool clearPreset = false,
  }) {
    return SleepTimerState(
      mode: mode ?? this.mode,
      totalDuration: totalDuration ?? this.totalDuration,
      remaining: remaining ?? this.remaining,
      finishCurrentTrack: finishCurrentTrack ?? this.finishCurrentTrack,
      waitingTrackEnd: waitingTrackEnd ?? this.waitingTrackEnd,
      activePresetMinutes: clearPreset
          ? null
          : (activePresetMinutes ?? this.activePresetMinutes),
    );
  }
}

final sleepTimerProvider =
    StateNotifierProvider<SleepTimerNotifier, SleepTimerState>(
  (ref) => SleepTimerNotifier(ref),
);

class SleepTimerNotifier extends StateNotifier<SleepTimerState> {
  SleepTimerNotifier(this._ref) : super(const SleepTimerState()) {
    _sub = _ref.listen<PlaybackState>(playbackProvider, _onPlaybackChanged);
  }

  final Ref _ref;
  ProviderSubscription<PlaybackState>? _sub;
  Timer? _ticker;
  DateTime? _endsAt;
  String? _armedTrackKey;
  Duration _lastTrackPos = Duration.zero;

  static const presetMinutes = [10, 15, 30, 45, 60, 90];

  void setCountdown(Duration duration, {int? presetMinutes}) {
    if (duration <= Duration.zero) {
      cancel();
      return;
    }
    _ticker?.cancel();
    _endsAt = DateTime.now().add(duration);
    _armedTrackKey = null;
    state = state.copyWith(
      mode: SleepTimerMode.countdown,
      totalDuration: duration,
      remaining: duration,
      waitingTrackEnd: false,
      activePresetMinutes: presetMinutes,
      clearPreset: presetMinutes == null,
    );
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  void setAfterCurrentTrack() {
    _ticker?.cancel();
    _endsAt = null;
    final pb = _ref.read(playbackProvider);
    _armedTrackKey = pb.currentTrack?.key;
    _lastTrackPos = pb.position;
    state = state.copyWith(
      mode: SleepTimerMode.afterCurrentTrack,
      totalDuration: Duration.zero,
      remaining: Duration.zero,
      waitingTrackEnd: true,
      clearPreset: true,
    );
  }

  void setFinishCurrentTrack(bool value) {
    if (!value &&
        state.mode == SleepTimerMode.countdown &&
        state.waitingTrackEnd) {
      state = state.copyWith(finishCurrentTrack: false);
      _pauseAndReset();
      return;
    }
    state = state.copyWith(finishCurrentTrack: value);
  }

  void cancel() {
    _ticker?.cancel();
    _ticker = null;
    _endsAt = null;
    _armedTrackKey = null;
    state = SleepTimerState(finishCurrentTrack: state.finishCurrentTrack);
  }

  void _onTick() {
    if (!mounted || state.mode != SleepTimerMode.countdown || _endsAt == null) {
      return;
    }
    final left = _endsAt!.difference(DateTime.now());
    if (left <= Duration.zero) {
      _ticker?.cancel();
      _ticker = null;
      _endsAt = null;
      final pb = _ref.read(playbackProvider);
      if (state.finishCurrentTrack &&
          (pb.isPlaying || pb.isBuffering) &&
          pb.currentTrack != null) {
        _armedTrackKey = pb.currentTrack!.key;
        _lastTrackPos = pb.position;
        state = state.copyWith(
          remaining: Duration.zero,
          waitingTrackEnd: true,
        );
      } else {
        _pauseAndReset();
      }
      return;
    }
    state = state.copyWith(remaining: left);
  }

  void _onPlaybackChanged(PlaybackState? prev, PlaybackState next) {
    if (!state.waitingTrackEnd) return;
    final nextKey = next.currentTrack?.key;

    // If armed while nothing was playing yet, lock onto the first track that starts.
    if (_armedTrackKey == null) {
      if (nextKey != null) {
        _armedTrackKey = nextKey;
        _lastTrackPos = next.position;
      }
      return;
    }

    // Track switched (auto-next fired when previous track completed) -> pause immediately!
    // Note: _playCurrent() sets isPlaying=false while resolving the next track,
    // so _pauseAndReset() MUST call explicit pause() rather than checking isPlaying.
    if (nextKey != _armedTrackKey) {
      _pauseAndReset();
      return;
    }

    // Single-track repeat wrapped back near 0 after playing past 5s -> pause immediately!
    if (_lastTrackPos.inSeconds >= 5 &&
        next.position.inSeconds <= 1 &&
        next.duration.inSeconds > 10) {
      _pauseAndReset();
      return;
    }

    // Track naturally stopped at end of queue.
    if (prev != null &&
        prev.isPlaying &&
        !next.isPlaying &&
        !next.isBuffering &&
        next.duration > Duration.zero &&
        (next.duration - next.position).inSeconds <= 2) {
      _pauseAndReset();
      return;
    }

    _lastTrackPos = next.position;
  }

  void _pauseAndReset() {
    unawaited(_ref.read(playbackProvider.notifier).pause());
    cancel();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _sub?.close();
    super.dispose();
  }
}
