import 'package:prismaura_core/prismaura_core.dart';
import 'package:test/test.dart';

void main() {
  group('DynamicBufferController 8-scenario acceptance (240s track)', () {
    const trackKey = 'qq:song_240s';
    const trackDur = Duration(seconds: 240);
    const bitrate = 160 * 1024; // 160 KB/s (~38.4 MB for 4 min)

    test('Scenario 1: normal network keeps ~30s/60s sliding window, 0 stalls, prefetch enabled when healthy', () {
      final ctrl = DynamicBufferController(isDesktop: true);
      var d = ctrl.onTrackChanged(trackKey: trackKey, duration: trackDur);
      expect(d.mode, BufferStateMode.starting);
      expect(d.policy.startupSeconds, 5);
      expect(d.policy.targetSeconds, 30);
      expect(d.policy.minSafeSeconds, 10);
      expect(d.policy.maxSeconds, 60);
      expect(d.canPrefetchNext, isFalse);

      // Fast healthy download: 800 KB/s (5x bitrate), 120ms TTFB.
      d = ctrl.onNetworkSample(
        trackKey: trackKey,
        bytesPerSec: bitrate * 5.0,
        bytesDelta: 512 * 1024,
        ttfbMs: 120,
        totalTrackBytes: bitrate * 240,
      );
      expect(d.tier, NetworkQualityTier.good);

      // Reach 5s startup -> begin playing smoothly.
      d = ctrl.onProgress(
        trackKey: trackKey,
        position: Duration.zero,
        buffered: const Duration(seconds: 6),
        isPlaying: true,
      );
      expect(d.mode, BufferStateMode.emergency); // < minSafe (10s) until filled
      expect(d.canPrefetchNext, isFalse);

      // Reach high watermark (35s >= 30s target) -> PARK & STOP pulling!
      d = ctrl.onProgress(
        trackKey: trackKey,
        position: const Duration(seconds: 15),
        buffered: const Duration(seconds: 50),
      );
      expect(d.mode, BufferStateMode.healthy);
      expect(d.shouldPauseReadAhead, isTrue);
      expect(d.readAheadSecs, 0);
      expect(d.canPrefetchNext, isTrue);

      // Drain peacefully from 35s down to 18s (> minSafe 10s) -> STILL parked!
      d = ctrl.onProgress(
        trackKey: trackKey,
        position: const Duration(seconds: 32),
        buffered: const Duration(seconds: 50),
      );
      expect(d.mode, BufferStateMode.healthy);
      expect(d.shouldPauseReadAhead, isTrue);
      expect(d.readAheadSecs, 0);

      // Hit low watermark (9s <= minSafe 10s) -> burst refill back to 30s!
      d = ctrl.onProgress(
        trackKey: trackKey,
        position: const Duration(seconds: 41),
        buffered: const Duration(seconds: 50),
      );
      expect(d.mode, BufferStateMode.emergency);
      expect(d.shouldPauseReadAhead, isFalse);
      expect(d.readAheadSecs, 30);
      expect(d.canPrefetchNext, isFalse);
      // ignore: avoid_print
      print('[Scenario 1] ${ctrl.snapshot()}');
    });

    test('Scenario 2 & 3: disconnect at 1:55 consumes existing buffer, then recovery prioritizes active track before prefetch', () {
      final ctrl = DynamicBufferController(isDesktop: true);
      ctrl.onTrackChanged(trackKey: trackKey, duration: trackDur);
      ctrl.onProgress(
        trackKey: trackKey,
        position: const Duration(seconds: 115), // 1:55
        buffered: const Duration(seconds: 150), // 35s cushion
        isPlaying: true,
      );

      // Sudden disconnect at 1:55.
      var d = ctrl.onNetworkFailure(trackKey, immediateOffline: true);
      expect(d.tier, NetworkQualityTier.offline);
      expect(d.mode, BufferStateMode.offline);
      expect(d.shouldPauseReadAhead, isTrue);
      expect(d.canPrefetchNext, isFalse);

      // Continue playing from existing buffer (1:55 -> 2:10, still 20s left).
      d = ctrl.onProgress(
        trackKey: trackKey,
        position: const Duration(seconds: 130),
        buffered: const Duration(seconds: 150),
      );
      expect(d.bufferAheadSecs, closeTo(20, 0.1));
      expect(d.canPrefetchNext, isFalse);

      // Network recovers -> MUST refill active track first (weak tier target=60s), NOT prefetch!
      d = ctrl.onNetworkRecovered(trackKey);
      expect(d.tier, NetworkQualityTier.weak);
      expect(d.shouldPauseReadAhead, isFalse);
      expect(d.policy.targetSeconds, 60);
      expect(d.canPrefetchNext, isFalse);
      // ignore: avoid_print
      print('[Scenario 2/3] ${ctrl.snapshot()}');
    });

    test('Scenario 4: throughput below realtime bitrate escalates to extremeWeak + emergency and blocks prefetch', () {
      final ctrl = DynamicBufferController(isDesktop: true);
      ctrl.onTrackChanged(trackKey: trackKey, duration: trackDur);
      ctrl.onProgress(
        trackKey: trackKey,
        position: const Duration(seconds: 20),
        buffered: const Duration(seconds: 35),
        isPlaying: true,
      );

      // Two consecutive slow samples (< 1.1x bitrate) -> hysteresis triggers extremeWeak.
      ctrl.onNetworkSample(
        trackKey: trackKey,
        bytesPerSec: bitrate * 0.7,
        bytesDelta: 256 * 1024,
        ttfbMs: 1800,
        totalTrackBytes: bitrate * 240,
      );
      final d = ctrl.onNetworkSample(
        trackKey: trackKey,
        bytesPerSec: bitrate * 0.65,
        bytesDelta: 256 * 1024,
        ttfbMs: 2600,
        totalTrackBytes: bitrate * 240,
      );
      expect(d.tier, NetworkQualityTier.extremeWeak);
      expect(d.policy.startupSeconds, 15);
      expect(d.policy.targetSeconds, 90);
      expect(d.policy.minSafeSeconds, 20);
      expect(d.policy.maxSeconds, 120);
      expect(d.mode, BufferStateMode.emergency);
      expect(d.canPrefetchNext, isFalse);
      // ignore: avoid_print
      print('[Scenario 4] ${ctrl.snapshot()}');
    });

    test('Scenario 5 & 8: track switch isolates stale telemetry and prevents cache pollution', () {
      final ctrl = DynamicBufferController(isDesktop: true);
      ctrl.onTrackChanged(trackKey: 'track_A', duration: trackDur);
      ctrl.onNetworkSample(
        trackKey: 'track_A',
        bytesPerSec: 900 * 1024,
        bytesDelta: 2 * 1024 * 1024,
      );
      expect(ctrl.totalDownloadedBytes, 2 * 1024 * 1024);

      // Switch to track_B.
      ctrl.onTrackChanged(trackKey: 'track_B', duration: trackDur);
      expect(ctrl.totalDownloadedBytes, 0);

      // Late async sample from track_A MUST be ignored!
      ctrl.onNetworkSample(
        trackKey: 'track_A',
        bytesPerSec: 100 * 1024,
        bytesDelta: 10 * 1024 * 1024,
      );
      expect(ctrl.totalDownloadedBytes, 0);
      // ignore: avoid_print
      print('[Scenario 5/8] ${ctrl.snapshot()}');
    });

    test('Scenario 6: pause stops unnecessary read-ahead traffic while preserving buffer', () {
      final ctrl = DynamicBufferController(isDesktop: true);
      ctrl.onTrackChanged(trackKey: trackKey, duration: trackDur);
      ctrl.onProgress(
        trackKey: trackKey,
        position: const Duration(seconds: 40),
        buffered: const Duration(seconds: 85),
        isPlaying: true,
      );
      final paused = ctrl.onPauseChanged(true);
      expect(paused.mode, BufferStateMode.paused);
      expect(paused.shouldPauseReadAhead, isTrue);
      expect(paused.readAheadSecs, 0);
      expect(paused.bufferAheadSecs, closeTo(45, 0.1));
      expect(paused.canPrefetchNext, isFalse);

      // Resume -> stays parked while preserved 45s cushion is >= 30s target!
      final resumed = ctrl.onPauseChanged(false);
      expect(resumed.shouldPauseReadAhead, isTrue);
      expect(resumed.mode, BufferStateMode.healthy);
      expect(resumed.bufferAheadSecs, closeTo(45, 0.1));
      // ignore: avoid_print
      print('[Scenario 6] ${ctrl.snapshot()}');
    });

    test('Scenario 7: seek resets buffer-ahead cursor and enters emergency priority for new position', () {
      final ctrl = DynamicBufferController(isDesktop: true);
      ctrl.onTrackChanged(trackKey: trackKey, duration: trackDur);
      ctrl.onProgress(
        trackKey: trackKey,
        position: const Duration(seconds: 10),
        buffered: const Duration(seconds: 55),
        isPlaying: true,
      );
      expect(ctrl.evaluate().canPrefetchNext, isTrue);

      final afterSeek = ctrl.onSeek(trackKey, const Duration(seconds: 160));
      expect(afterSeek.mode, BufferStateMode.emergency);
      expect(afterSeek.bufferAheadSecs, 0);
      expect(afterSeek.canPrefetchNext, isFalse);
      expect(afterSeek.readAheadSecs, 30);
      // ignore: avoid_print
      print('[Scenario 7] ${ctrl.snapshot()}');
    });
  });
}
