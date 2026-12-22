import 'dart:collection';
import 'dart:math' as math;

/// Network quality tier inferred purely from observed transfer behavior
/// (never from Wi-Fi/4G/5G labels alone).
enum NetworkQualityTier {
  good,
  weak,
  extremeWeak,
  offline,
}

/// High-level buffer state machine mode for the currently playing track.
enum BufferStateMode {
  starting,
  filling,
  healthy,
  emergency,
  paused,
  offline,
}

/// Immutable per-tier playback-duration buffering targets.
class BufferTierPolicy {
  const BufferTierPolicy({
    required this.startupSeconds,
    required this.targetSeconds,
    required this.minSafeSeconds,
    required this.maxSeconds,
  });

  final int startupSeconds;
  final int targetSeconds;
  final int minSafeSeconds;
  final int maxSeconds;
}

/// Centralized, configurable dynamic buffer policy parameters.
class BufferPolicyConfig {
  const BufferPolicyConfig({
    this.good = const BufferTierPolicy(
      startupSeconds: 5,
      targetSeconds: 30,
      minSafeSeconds: 10,
      maxSeconds: 60,
    ),
    this.weak = const BufferTierPolicy(
      startupSeconds: 10,
      targetSeconds: 60,
      minSafeSeconds: 15,
      maxSeconds: 90,
    ),
    this.extremeWeak = const BufferTierPolicy(
      startupSeconds: 15,
      targetSeconds: 90,
      minSafeSeconds: 20,
      maxSeconds: 120,
    ),
    this.defaultBitrateBytesPerSec = 160 * 1024,
    this.minWindowBytes = 4 * 1024 * 1024,
    this.maxWindowBytesDesktop = 64 * 1024 * 1024,
    this.maxWindowBytesMobile = 32 * 1024 * 1024,
    this.prefetchHeadSeconds = 4,
    this.stallWindowMs = 60 * 1000,
    this.tierHysteresisSamples = 2,
  });

  final BufferTierPolicy good;
  final BufferTierPolicy weak;
  final BufferTierPolicy extremeWeak;

  /// Fallback audio bitrate (bytes/s) when track size/duration aren't known yet.
  final int defaultBitrateBytesPerSec;
  final int minWindowBytes;
  final int maxWindowBytesDesktop;
  final int maxWindowBytesMobile;

  /// Target head duration for gated adjacent-track prefetching.
  final int prefetchHeadSeconds;

  /// Sliding window for counting recent stalls/buffering events.
  final int stallWindowMs;

  /// Consecutive samples needed before changing network tier (prevents flapping).
  final int tierHysteresisSamples;

  BufferTierPolicy forTier(NetworkQualityTier tier) => switch (tier) {
        NetworkQualityTier.good => good,
        NetworkQualityTier.weak => weak,
        NetworkQualityTier.extremeWeak => extremeWeak,
        NetworkQualityTier.offline => extremeWeak,
      };
}

/// Output instruction from [DynamicBufferController] for the native player engine.
class BufferDecision {
  const BufferDecision({
    required this.tier,
    required this.mode,
    required this.policy,
    required this.readAheadSecs,
    required this.maxBytes,
    required this.bufferAheadSecs,
    required this.canPrefetchNext,
    required this.shouldPauseReadAhead,
    required this.estimatedBytesPerSec,
  });

  final NetworkQualityTier tier;
  final BufferStateMode mode;
  final BufferTierPolicy policy;
  final int readAheadSecs;
  final int maxBytes;
  final double bufferAheadSecs;
  final bool canPrefetchNext;
  final bool shouldPauseReadAhead;
  final double estimatedBytesPerSec;

  @override
  bool operator ==(Object other) =>
      other is BufferDecision &&
      other.tier == tier &&
      other.mode == mode &&
      other.readAheadSecs == readAheadSecs &&
      other.maxBytes == maxBytes &&
      other.canPrefetchNext == canPrefetchNext &&
      other.shouldPauseReadAhead == shouldPauseReadAhead;

  @override
  int get hashCode => Object.hash(
        tier,
        mode,
        readAheadSecs,
        maxBytes,
        canPrefetchNext,
        shouldPauseReadAhead,
      );
}

/// Immutable metrics snapshot for logging & automated verification.
class BufferTelemetrySnapshot {
  const BufferTelemetrySnapshot({
    required this.positionSecs,
    required this.bufferedSecs,
    required this.bufferAheadSecs,
    required this.minBufferAheadSecs,
    required this.downloadBytesPerSec,
    required this.totalDownloadedBytes,
    required this.stallCount,
    required this.tier,
    required this.mode,
    required this.canPrefetchNext,
  });

  final double positionSecs;
  final double bufferedSecs;
  final double bufferAheadSecs;
  final double minBufferAheadSecs;
  final double downloadBytesPerSec;
  final int totalDownloadedBytes;
  final int stallCount;
  final NetworkQualityTier tier;
  final BufferStateMode mode;
  final bool canPrefetchNext;

  @override
  String toString() =>
      'pos=${positionSecs.toStringAsFixed(1)}s buf=${bufferedSecs.toStringAsFixed(1)}s '
      'ahead=${bufferAheadSecs.toStringAsFixed(1)}s min=${minBufferAheadSecs.toStringAsFixed(1)}s '
      'speed=${(downloadBytesPerSec / 1024).toStringAsFixed(0)}KB/s '
      'dl=${(totalDownloadedBytes / (1024 * 1024)).toStringAsFixed(2)}MB '
      'stalls=$stallCount tier=${tier.name} mode=${mode.name} prefetch=$canPrefetchNext';
}

/// Evaluates real-time network quality from observed throughput, TTFB latency,
/// speed volatility (CV), and recent playback stalls.
class NetworkQualityEstimator {
  NetworkQualityEstimator({
    this.config = const BufferPolicyConfig(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final BufferPolicyConfig config;
  final DateTime Function() _now;

  static const double _emaAlpha = 0.35;
  static const int _maxSamples = 8;

  final Queue<double> _speedSamples = Queue<double>();
  final Queue<int> _ttfbSamplesMs = Queue<int>();
  final Queue<int> _stallTimestampsMs = Queue<int>();

  double _emaSpeedBytesPerSec = 0;
  int _consecutiveFailures = 0;
  NetworkQualityTier _tier = NetworkQualityTier.good;
  NetworkQualityTier? _pendingTier;
  int _pendingTierCount = 0;

  NetworkQualityTier get tier => _tier;
  double get emaSpeedBytesPerSec => _emaSpeedBytesPerSec;
  int get recentStallCount {
    _pruneStalls();
    return _stallTimestampsMs.length;
  }

  void recordTransferSample({
    required double bytesPerSec,
    int? ttfbMs,
    required double bitrateBytesPerSec,
  }) {
    if (bytesPerSec.isFinite && bytesPerSec > 0) {
      _consecutiveFailures = 0;
      _emaSpeedBytesPerSec = _emaSpeedBytesPerSec <= 0
          ? bytesPerSec
          : (_emaAlpha * bytesPerSec + (1 - _emaAlpha) * _emaSpeedBytesPerSec);
      _speedSamples.addLast(bytesPerSec);
      while (_speedSamples.length > _maxSamples) {
        _speedSamples.removeFirst();
      }
    }
    if (ttfbMs != null && ttfbMs >= 0) {
      _ttfbSamplesMs.addLast(ttfbMs);
      while (_ttfbSamplesMs.length > 5) {
        _ttfbSamplesMs.removeFirst();
      }
    }
    _reevaluate(bitrateBytesPerSec);
  }

  void recordStall({required double bitrateBytesPerSec}) {
    final nowMs = _now().millisecondsSinceEpoch;
    _stallTimestampsMs.addLast(nowMs);
    _pruneStalls();
    _reevaluate(bitrateBytesPerSec);
  }

  void recordNetworkFailure({bool immediateOffline = false}) {
    _consecutiveFailures++;
    if (immediateOffline || _consecutiveFailures >= 2) {
      _tier = NetworkQualityTier.offline;
      _pendingTier = null;
      _pendingTierCount = 0;
    }
  }

  void recordRecovered({double? bitrateBytesPerSec}) {
    _consecutiveFailures = 0;
    if (_tier == NetworkQualityTier.offline) {
      _tier = NetworkQualityTier.weak;
      _pendingTier = null;
      _pendingTierCount = 0;
    }
    if (bitrateBytesPerSec != null) {
      _reevaluate(bitrateBytesPerSec);
    }
  }

  double get speedVolatilityCv {
    if (_speedSamples.length < 2) return 0;
    var sum = 0.0;
    for (final s in _speedSamples) {
      sum += s;
    }
    final mean = sum / _speedSamples.length;
    if (mean <= 0) return 0;
    var variance = 0.0;
    for (final s in _speedSamples) {
      final d = s - mean;
      variance += d * d;
    }
    variance /= _speedSamples.length;
    return math.sqrt(variance) / mean;
  }

  double get avgTtfbMs {
    if (_ttfbSamplesMs.isEmpty) return 0;
    var sum = 0;
    for (final t in _ttfbSamplesMs) {
      sum += t;
    }
    return sum / _ttfbSamplesMs.length;
  }

  void _pruneStalls() {
    final cutoff = _now().millisecondsSinceEpoch - config.stallWindowMs;
    while (_stallTimestampsMs.isNotEmpty && _stallTimestampsMs.first < cutoff) {
      _stallTimestampsMs.removeFirst();
    }
  }

  void _reevaluate(double bitrateBytesPerSec) {
    _pruneStalls();
    final safeBitrate =
        bitrateBytesPerSec > 0 ? bitrateBytesPerSec : config.defaultBitrateBytesPerSec.toDouble();
    final speedRatio =
        _emaSpeedBytesPerSec > 0 ? (_emaSpeedBytesPerSec / safeBitrate) : 2.5;
    final ttfb = avgTtfbMs;
    final cv = speedVolatilityCv;
    final stalls = _stallTimestampsMs.length;

    NetworkQualityTier candidate;
    if (speedRatio < 1.1 || ttfb > 2500 || stalls >= 2) {
      candidate = NetworkQualityTier.extremeWeak;
    } else if (speedRatio < 2.2 || ttfb > 900 || cv > 0.65 || stalls >= 1) {
      candidate = NetworkQualityTier.weak;
    } else {
      candidate = NetworkQualityTier.good;
    }

    if (candidate == _tier) {
      _pendingTier = null;
      _pendingTierCount = 0;
      return;
    }

    // Degrade quickly on severe signals; upgrade smoothly with hysteresis.
    if (candidate == NetworkQualityTier.extremeWeak && stalls >= 2) {
      _tier = candidate;
      _pendingTier = null;
      _pendingTierCount = 0;
      return;
    }
    if (_pendingTier == candidate) {
      _pendingTierCount++;
    } else {
      _pendingTier = candidate;
      _pendingTierCount = 1;
    }
    if (_pendingTierCount >= config.tierHysteresisSamples) {
      _tier = candidate;
      _pendingTier = null;
      _pendingTierCount = 0;
    }
  }
}

/// Event-driven sliding-window dynamic buffer controller.
/// Computes continuous `readAheadSecs`, `maxBytes`, emergency state, pause
/// read-ahead suppression, and `canPrefetchNext` gating with zero polling.
class DynamicBufferController {
  DynamicBufferController({
    this.config = const BufferPolicyConfig(),
    this.isDesktop = true,
    NetworkQualityEstimator? estimator,
  }) : estimator = estimator ?? NetworkQualityEstimator(config: config);

  final BufferPolicyConfig config;
  final bool isDesktop;
  final NetworkQualityEstimator estimator;

  String? _activeTrackKey;
  Duration _position = Duration.zero;
  Duration _buffered = Duration.zero;
  Duration _duration = Duration.zero;
  int _totalTrackBytes = 0;
  int _totalDownloadedBytes = 0;
  int _totalStalls = 0;
  double _minBufferAheadSecs = double.infinity;
  bool _isPaused = false;
  bool _hasStartedPlayback = false;
  bool _inEmergency = false;
  bool _burstFilling = true;

  String? get activeTrackKey => _activeTrackKey;
  int get totalDownloadedBytes => _totalDownloadedBytes;
  int get totalStalls => _totalStalls;
  double get minBufferAheadSecs =>
      _minBufferAheadSecs.isFinite ? _minBufferAheadSecs : 0;

  double get estimatedBitrateBytesPerSec {
    if (_totalTrackBytes > 0 && _duration.inSeconds > 0) {
      return (_totalTrackBytes / _duration.inSeconds).clamp(8 * 1024, 1024 * 1024);
    }
    return config.defaultBitrateBytesPerSec.toDouble();
  }

  /// Starts tracking a new playback track (isolates old track's telemetry).
  BufferDecision onTrackChanged({
    required String trackKey,
    Duration? duration,
    bool paused = false,
  }) {
    _activeTrackKey = trackKey;
    _position = Duration.zero;
    _buffered = Duration.zero;
    _duration = duration ?? Duration.zero;
    _totalTrackBytes = 0;
    _totalDownloadedBytes = 0;
    _totalStalls = 0;
    _minBufferAheadSecs = double.infinity;
    _isPaused = paused;
    _hasStartedPlayback = false;
    _inEmergency = false;
    _burstFilling = true;
    return evaluate();
  }

  /// Updates position / buffered / duration from `libmpv` streams.
  BufferDecision onProgress({
    required String trackKey,
    Duration? position,
    Duration? buffered,
    Duration? duration,
    bool? isPlaying,
  }) {
    if (trackKey != _activeTrackKey) return evaluate();
    if (position != null) _position = position;
    if (buffered != null) _buffered = buffered;
    if (duration != null && duration > Duration.zero) _duration = duration;
    if (isPlaying != null) {
      _isPaused = !isPlaying;
      if (isPlaying) _hasStartedPlayback = true;
    }
    final ahead = _bufferAheadSecs();
    if (_hasStartedPlayback && !_isPaused && ahead >= 0 && ahead < _minBufferAheadSecs) {
      _minBufferAheadSecs = ahead;
    }
    return evaluate();
  }

  /// Records a throughput sample from `LocalAudioStreamProxy`.
  /// Strictly ignores samples belonging to an old/superseded track!
  BufferDecision onNetworkSample({
    required String trackKey,
    required double bytesPerSec,
    required int bytesDelta,
    int? ttfbMs,
    int? totalTrackBytes,
  }) {
    if (trackKey != _activeTrackKey) return evaluate();
    if (bytesDelta > 0) _totalDownloadedBytes += bytesDelta;
    if (totalTrackBytes != null && totalTrackBytes > 0) {
      _totalTrackBytes = totalTrackBytes;
    }
    estimator.recordTransferSample(
      bytesPerSec: bytesPerSec,
      ttfbMs: ttfbMs,
      bitrateBytesPerSec: estimatedBitrateBytesPerSec,
    );
    return evaluate();
  }

  BufferDecision onStall(String trackKey) {
    if (trackKey != _activeTrackKey) return evaluate();
    _totalStalls++;
    estimator.recordStall(bitrateBytesPerSec: estimatedBitrateBytesPerSec);
    _inEmergency = true;
    return evaluate();
  }

  BufferDecision onNetworkFailure(
    String trackKey, {
    bool immediateOffline = false,
  }) {
    if (trackKey != _activeTrackKey) return evaluate();
    estimator.recordNetworkFailure(immediateOffline: immediateOffline);
    return evaluate();
  }

  BufferDecision onNetworkRecovered(String trackKey) {
    if (trackKey != _activeTrackKey) return evaluate();
    estimator.recordRecovered(bitrateBytesPerSec: estimatedBitrateBytesPerSec);
    return evaluate();
  }

  BufferDecision onPauseChanged(bool paused) {
    _isPaused = paused;
    return evaluate();
  }

  /// Resets the current track's buffer-ahead cursor after a user seek so the
  /// controller immediately prioritizes fetching the new playback position.
  BufferDecision onSeek(String trackKey, Duration newPosition) {
    if (trackKey != _activeTrackKey) return evaluate();
    _position = newPosition;
    _buffered = newPosition;
    _inEmergency = true;
    _burstFilling = true;
    return evaluate();
  }

  double _bufferAheadSecs() {
    final diffMs = _buffered.inMilliseconds - _position.inMilliseconds;
    return diffMs <= 0 ? 0.0 : diffMs / 1000.0;
  }

  BufferDecision evaluate() {
    final tier = estimator.tier;
    final policy = config.forTier(tier);
    final ahead = _bufferAheadSecs();
    final bitrate = estimatedBitrateBytesPerSec;

    // High/low watermark burst hysteresis (like NetEase Cloud Music):
    // - Pull a full chunk up to `targetSeconds` (30s / 60s / 90s).
    // - Once `ahead >= targetSeconds`, STOP pulling (`readAheadSecs = 0`) so
    //   the buffer bar stays parked while playback consumes it peacefully.
    // - Only resume pulling when `ahead <= minSafeSeconds` (10s / 15s / 20s).
    BufferStateMode mode;
    if (_isPaused) {
      mode = BufferStateMode.paused;
    } else if (tier == NetworkQualityTier.offline) {
      mode = BufferStateMode.offline;
      if (ahead <= policy.minSafeSeconds) {
        _inEmergency = true;
        _burstFilling = true;
      }
    } else if (!_hasStartedPlayback && ahead < policy.startupSeconds) {
      _burstFilling = true;
      mode = BufferStateMode.starting;
    } else if (ahead <= policy.minSafeSeconds) {
      _inEmergency = true;
      _burstFilling = true;
      mode = BufferStateMode.emergency;
    } else if (ahead >= policy.targetSeconds) {
      _inEmergency = false;
      _burstFilling = false;
      mode = BufferStateMode.healthy;
    } else if (_burstFilling) {
      mode = _inEmergency ? BufferStateMode.emergency : BufferStateMode.filling;
    } else {
      // Between `minSafeSeconds` and `targetSeconds` while draining: stay idle!
      mode = BufferStateMode.healthy;
    }

    // Stop pulling while paused, offline, or parked at/draining from high water.
    final shouldPauseReadAhead =
        mode == BufferStateMode.paused ||
        mode == BufferStateMode.offline ||
        !_burstFilling;

    final desiredSecs = shouldPauseReadAhead ? 0 : policy.targetSeconds;

    final maxCap = isDesktop
        ? config.maxWindowBytesDesktop
        : config.maxWindowBytesMobile;
    final targetBytes = desiredSecs == 0
        ? config.minWindowBytes
        : (desiredSecs * bitrate * 1.35)
            .round()
            .clamp(config.minWindowBytes, maxCap);

    // Adjacent prefetching is strictly gated: only when parked/draining in
    // healthy state (not actively burst-filling the current track), network is
    // `good`, not paused/offline, and no emergency refill active.
    final canPrefetchNext = mode == BufferStateMode.healthy &&
        !_burstFilling &&
        tier == NetworkQualityTier.good &&
        !_inEmergency &&
        !_isPaused;

    return BufferDecision(
      tier: tier,
      mode: mode,
      policy: policy,
      readAheadSecs: desiredSecs,
      maxBytes: targetBytes,
      bufferAheadSecs: ahead,
      canPrefetchNext: canPrefetchNext,
      shouldPauseReadAhead: shouldPauseReadAhead,
      estimatedBytesPerSec: estimator.emaSpeedBytesPerSec,
    );
  }

  BufferTelemetrySnapshot snapshot() {
    final d = evaluate();
    return BufferTelemetrySnapshot(
      positionSecs: _position.inMilliseconds / 1000.0,
      bufferedSecs: _buffered.inMilliseconds / 1000.0,
      bufferAheadSecs: d.bufferAheadSecs,
      minBufferAheadSecs: minBufferAheadSecs,
      downloadBytesPerSec: d.estimatedBytesPerSec,
      totalDownloadedBytes: _totalDownloadedBytes,
      stallCount: _totalStalls,
      tier: d.tier,
      mode: d.mode,
      canPrefetchNext: d.canPrefetchNext,
    );
  }
}
