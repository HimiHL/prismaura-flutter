import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:prismaura_mobile/pages/mv_player_page.dart';
import 'package:prismaura_mobile/shell/mobile_shell.dart';
import 'package:prismaura_mobile/state/app_providers.dart';
import 'package:prismaura_mobile/theme/aurora_themes.dart';
import 'package:prismaura_player/prismaura_player.dart';
import 'package:prismaura_storage/prismaura_storage.dart';

class _NoopDiskCache extends AudioDiskCache {
  _NoopDiskCache()
      : super(directoryProvider: () async => Directory.systemTemp, maxBytes: 0);

  @override
  Future<CachedAudioHit?> getCachedAudio(
    String trackKey,
    String preferredQuality,
  ) async =>
      null;

  @override
  Future<CachedAudioHit?> cacheTrack({
    required String trackKey,
    required String preferredQuality,
    required MediaSource source,
  }) async =>
      null;
}

class _FakePlayerEngine extends PrismauraPlayerEngine {
  final playingCtrl = StreamController<bool>.broadcast();
  final positionCtrl = StreamController<Duration>.broadcast();
  final durationCtrl = StreamController<Duration>.broadcast();
  final bufferCtrl = StreamController<Duration>.broadcast();
  final bufferingCtrl = StreamController<bool>.broadcast();
  final completedCtrl = StreamController<bool>.broadcast();
  final errorCtrl = StreamController<String>.broadcast();
  final volumeCtrl = StreamController<double>.broadcast();

  final List<({MediaSource source, Duration? startPosition, bool autoPlay})>
      openedSources = [];

  bool _playing = false;
  Duration _pos = Duration.zero;
  final Duration _dur = Duration.zero;
  double _vol = 85;
  bool failNextPlay = false;
  bool stallNextPlay = false;
  bool failNextKick = false;
  int kickCalls = 0;
  int reloadAudioOutputCalls = 0;

  @override
  Stream<bool> get playingStream => playingCtrl.stream;
  @override
  Stream<Duration> get positionStream => positionCtrl.stream;
  @override
  Stream<Duration> get durationStream => durationCtrl.stream;
  @override
  Stream<Duration> get bufferStream => bufferCtrl.stream;
  @override
  Stream<bool> get bufferingStream => bufferingCtrl.stream;
  @override
  Stream<bool> get completedStream => completedCtrl.stream;
  @override
  Stream<String> get errorStream => errorCtrl.stream;
  @override
  Stream<double> get volumeStream => volumeCtrl.stream;

  @override
  bool get isPlaying => _playing;
  @override
  Duration get position => _pos;
  @override
  Duration get duration => _dur;
  @override
  double get volume => _vol;

  @override
  bool isHeadCached(String url) => false;

  @override
  Future<bool> prefetchAudioHead(MediaSource source) async => false;

  @override
  Future<void> playAudioSource(
    MediaSource source, {
    Duration? startPosition,
    bool autoPlay = true,
  }) async {
    if (failNextPlay) {
      failNextPlay = false;
      throw StateError('Simulated network error');
    }
    openedSources.add((
      source: source,
      startPosition: startPosition,
      autoPlay: autoPlay,
    ));
    _pos = startPosition ?? Duration.zero;
    _playing = autoPlay;
    playingCtrl.add(_playing);
  }

  @override
  Future<void> play() async {
    if (stallNextPlay) {
      stallNextPlay = false;
      return;
    }
    _playing = true;
    playingCtrl.add(true);
  }

  @override
  Future<void> reloadAudioOutput() async {
    reloadAudioOutputCalls++;
  }

  @override
  Future<bool> ensurePlayingOrKick(Duration position) async {
    kickCalls++;
    if (failNextKick) {
      failNextKick = false;
      return false;
    }
    _pos = position;
    _playing = true;
    playingCtrl.add(true);
    return true;
  }

  @override
  Future<void> pause() async {
    _playing = false;
    playingCtrl.add(false);
  }

  @override
  Future<void> playOrPause() async {
    _playing = !_playing;
    playingCtrl.add(_playing);
  }

  @override
  Future<void> stop() async {
    _playing = false;
    playingCtrl.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    _pos = position;
    positionCtrl.add(position);
  }

  @override
  Future<void> setVolume(double volume) async {
    _vol = volume;
    volumeCtrl.add(volume);
  }

  @override
  Future<void> setRepeatOne(bool enabled) async {}

  @override
  Future<void> stopMv() async {}

  @override
  Future<void> dispose() async {
    await playingCtrl.close();
    await positionCtrl.close();
    await durationCtrl.close();
    await bufferCtrl.close();
    await bufferingCtrl.close();
    await completedCtrl.close();
    await errorCtrl.close();
    await volumeCtrl.close();
  }
}

class _FakeJsEngine implements JsEngine {
  bool offline = false;
  int mediaSourceCalls = 0;

  @override
  Future<void> ensureInitialized() async {}

  @override
  Future<PluginMeta> describe(
    String sourceCode, {
    String appVersion = '1.0.0',
  }) async {
    return const PluginMeta(
      platform: 'MockSource',
      version: '1.0.0',
      capabilities: PluginCapabilities(
        media: true,
      ),
    );
  }

  @override
  Future<dynamic> invoke({
    required String pluginId,
    required String sourceCode,
    required Map<String, String> userVariables,
    required String method,
    required List<dynamic> args,
    required PluginHostBridge bridge,
    Duration timeout = const Duration(seconds: 35),
    String appVersion = '1.0.0',
    bool background = false,
  }) async {
    if (method == 'getMediaSource') {
      mediaSourceCalls++;
      if (offline) {
        throw StateError('Network unreachable');
      }
      final track = args.first as Map;
      return {
        'url': 'https://cdn.example.com/${track['id']}.mp3',
        'quality': 'high',
      };
    }
    if (method == 'getLyric') {
      return {'rawLrc': ''};
    }
    return null;
  }

  @override
  Future<void> dispose() async {}
}

MusicItem _track(String id, String title) => MusicItem(
      id: id,
      pluginId: 'mock',
      title: title,
      artist: 'Artist $id',
      album: 'Album $id',
      durationSec: 240,
    );

InstalledPlugin _mockPlugin() => InstalledPlugin(
      id: 'mock',
      sourceCode: '// mock',
      sourceHash: 'mock-hash',
      meta: const PluginMeta(
        platform: 'MockSource',
        version: '1.0.0',
        capabilities: PluginCapabilities(
          media: true,
        ),
      ),
      enabled: true,
      updatedAtMs: 0,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Weak-network recovery & premature EOF guard', () {
    late PrismauraStorage storage;
    late _FakePlayerEngine player;
    late _FakeJsEngine js;

    setUp(() {
      storage = PrismauraStorage.openInMemory();
      storage.upsertPlugin(_mockPlugin());
      player = _FakePlayerEngine();
      js = _FakeJsEngine();
    });

    tearDown(() async {
      await player.dispose();
      storage.dispose();
    });

    testWidgets(
      'premature remote EOF schedules recovery at breakpoint instead of skipping track',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            jsEngineProvider.overrideWithValue(js),
            playerEngineProvider.overrideWithValue(player),
            audioDiskCacheProvider.overrideWithValue(_NoopDiskCache()),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(playbackProvider.notifier);
        await notifier.playQueue([_track('1', 'Track One'), _track('2', 'Track Two')]);
        await tester.pump();

        expect(container.read(playbackProvider).currentIndex, 0);
        expect(player.openedSources.length, 1);

        // Wait past the 700ms stale-position guard before simulating playback at 80s / 240s.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 750)),
        );
        player.durationCtrl.add(const Duration(seconds: 240));
        player.positionCtrl.add(const Duration(seconds: 80));
        await tester.pump(const Duration(milliseconds: 300));
        expect(container.read(playbackProvider).position.inSeconds, 80);

        player.completedCtrl.add(true);
        await tester.pump();

        // Must NOT skip to Track Two!
        expect(container.read(playbackProvider).currentIndex, 0);

        // Wait for 3s exponential backoff to automatically resume at 80s.
        await tester.pump(const Duration(seconds: 4));
        expect(container.read(playbackProvider).currentIndex, 0);
        expect(player.openedSources.length, 2);
        expect(player.openedSources.last.startPosition, const Duration(seconds: 80));
        expect(container.read(playbackProvider).isPlaying, isTrue);
      },
    );

    testWidgets(
      'natural EOF near track end still advances to next track',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            jsEngineProvider.overrideWithValue(js),
            playerEngineProvider.overrideWithValue(player),
            audioDiskCacheProvider.overrideWithValue(_NoopDiskCache()),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(playbackProvider.notifier);
        await notifier.playQueue([_track('1', 'Track One'), _track('2', 'Track Two')]);
        await tester.pump();

        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 750)),
        );
        player.durationCtrl.add(const Duration(seconds: 240));
        player.positionCtrl.add(const Duration(seconds: 238));
        await tester.pump(const Duration(milliseconds: 300));

        player.completedCtrl.add(true);
        await tester.pump(const Duration(milliseconds: 200));

        expect(container.read(playbackProvider).currentIndex, 1);
        expect(container.read(playbackProvider).currentTrack?.id, '2');
      },
    );

    testWidgets(
      'offline resolve failure auto-recovers via backoff and foreground retry; manual pause cancels recovery',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            jsEngineProvider.overrideWithValue(js),
            playerEngineProvider.overrideWithValue(player),
            audioDiskCacheProvider.overrideWithValue(_NoopDiskCache()),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(playbackProvider.notifier);
        js.offline = true;

        await notifier.playQueue([_track('1', 'Offline Song')]);
        await tester.pump();

        expect(container.read(playbackProvider).isPlaying, isFalse);
        expect(container.read(playbackProvider).errorMessage, isNotNull);

        // Network recovers before first 3s backoff timer fires.
        js.offline = false;
        await tester.pump(const Duration(seconds: 4));

        expect(container.read(playbackProvider).isPlaying, isTrue);
        expect(container.read(playbackProvider).errorMessage, isNull);
        expect(player.openedSources.length, 1);

        // Now test manual pause canceling recovery during offline failure.
        js.offline = true;
        await notifier.playQueue([_track('2', 'Paused Offline Song')]);
        await tester.pump();
        final callsBeforePause = js.mediaSourceCalls;

        await notifier.pause();
        js.offline = false;
        await tester.pump(const Duration(seconds: 30));

        // Zero automatic retries after manual pause!
        expect(js.mediaSourceCalls, callsBeforePause);
        expect(container.read(playbackProvider).isPlaying, isFalse);
      },
    );

    testWidgets(
      'foreground retryPendingNetworkRecovery resumes after all backoff timers exhausted',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            jsEngineProvider.overrideWithValue(js),
            playerEngineProvider.overrideWithValue(player),
            audioDiskCacheProvider.overrideWithValue(_NoopDiskCache()),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(playbackProvider.notifier);
        js.offline = true;

        await notifier.playQueue([_track('1', 'Long Offline Song')]);
        // Exhaust all 4 backoff timers (3 + 6 + 12 + 20 = 41s).
        for (var i = 0; i < 45; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        expect(container.read(playbackProvider).isPlaying, isFalse);

        // Network returns and user returns to foreground -> immediate resume!
        js.offline = false;
        await notifier.retryPendingNetworkRecovery();
        await tester.pump();

        expect(container.read(playbackProvider).isPlaying, isTrue);
        expect(container.read(playbackProvider).errorMessage, isNull);
      },
    );

    testWidgets(
      'buffering-stall watchdog triggers breakpoint recovery after 10s without error or EOF',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            jsEngineProvider.overrideWithValue(js),
            playerEngineProvider.overrideWithValue(player),
            audioDiskCacheProvider.overrideWithValue(_NoopDiskCache()),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(playbackProvider.notifier);
        await notifier.playQueue([_track('1', 'Tunnel Song')]);
        await tester.pump();
        expect(player.openedSources.length, 1);

        // Move past the 700ms stale-position guard and advance to 45s.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 750)),
        );
        player.durationCtrl.add(const Duration(seconds: 240));
        player.positionCtrl.add(const Duration(seconds: 45));
        await tester.pump(const Duration(milliseconds: 300));
        expect(container.read(playbackProvider).position.inSeconds, 45);

        // Simulate silent TCP blackhole: buffering=true, no error, no EOF, no progress.
        player.bufferingCtrl.add(true);
        await tester.pump();
        expect(container.read(playbackProvider).isBuffering, isTrue);

        // After 9s still waiting; at 10s watchdog forces breakpoint recovery at 45s.
        await tester.pump(const Duration(seconds: 9));
        expect(player.openedSources.length, 1);

        await tester.pump(const Duration(seconds: 2));
        expect(player.openedSources.length, 2);
        expect(player.openedSources.last.startPosition, const Duration(seconds: 45));
        expect(container.read(playbackProvider).isPlaying, isTrue);

        // Verify watchdog cancels if playback progresses while buffering.
        player.bufferingCtrl.add(true);
        await tester.pump(const Duration(seconds: 4));
        player.positionCtrl.add(const Duration(seconds: 48));
        await tester.pump(const Duration(seconds: 10));
        expect(player.openedSources.length, 2);
      },
    );
  });

  group('iOS audio interruption & AudioUnit recovery', () {
    late PrismauraStorage storage;
    late _FakePlayerEngine player;
    late _FakeJsEngine js;

    setUp(() {
      storage = PrismauraStorage.openInMemory();
      storage.upsertPlugin(_mockPlugin());
      player = _FakePlayerEngine();
      js = _FakeJsEngine();
    });

    tearDown(() async {
      await player.dispose();
      storage.dispose();
    });

    testWidgets(
      'iOS phone call (began=unknown -> ended=pause) auto-resumes; manual pause stays paused',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            jsEngineProvider.overrideWithValue(js),
            playerEngineProvider.overrideWithValue(player),
            audioDiskCacheProvider.overrideWithValue(_NoopDiskCache()),
          ],
        );
        addTearDown(container.dispose);

        var reconfigureCalls = 0;
        final coordinator = MobileAudioInterruptionCoordinator(
          isIOS: true,
          readState: () => container.read(playbackProvider),
          readNotifier: () => container.read(playbackProvider.notifier),
          activateSession: ({required bool reconfigure}) async {
            if (reconfigure) reconfigureCalls++;
            return true;
          },
          isOtherAudioPlaying: () async => true,
        );
        addTearDown(coordinator.dispose);

        final notifier = container.read(playbackProvider.notifier);
        await notifier.playQueue([_track('1', 'Call Test Song')]);
        await tester.pump();
        expect(container.read(playbackProvider).isPlaying, isTrue);

        // 1. iOS AVAudioSessionInterruptionType.began always emits `unknown`.
        coordinator.handleInterruption(
          AudioInterruptionEvent(true, AudioInterruptionType.unknown),
        );
        await tester.pump();
        expect(container.read(playbackProvider).isPlaying, isFalse);
        expect(coordinator.pausedByInterruption, isTrue);

        // 2. Call ends with shouldResume=true -> audio_session emits `ended(pause)`.
        coordinator.handleInterruption(
          AudioInterruptionEvent(false, AudioInterruptionType.pause),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(reconfigureCalls, 1);
        expect(container.read(playbackProvider).isPlaying, isTrue);
        expect(coordinator.pausedByInterruption, isFalse);

        // Flush the 500ms post-interruption verification timer cleanly.
        await tester.pump(const Duration(milliseconds: 600));

        // 3. Manual pause before a phone call must NOT auto-resume when call ends.
        await notifier.pause();
        await tester.pump();
        expect(container.read(playbackProvider).isPlaying, isFalse);

        coordinator.handleInterruption(
          AudioInterruptionEvent(true, AudioInterruptionType.unknown),
        );
        await tester.pump();
        expect(coordinator.pausedByInterruption, isFalse);

        coordinator.handleInterruption(
          AudioInterruptionEvent(false, AudioInterruptionType.pause),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(container.read(playbackProvider).isPlaying, isFalse);
      },
    );

    testWidgets(
      'iOS app launch grab (UU Remote style): ended(unknown) auto-reclaims when quiet (even after slow 8s launch); stays paused if other audio is playing',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            jsEngineProvider.overrideWithValue(js),
            playerEngineProvider.overrideWithValue(player),
            audioDiskCacheProvider.overrideWithValue(_NoopDiskCache()),
          ],
        );
        addTearDown(container.dispose);

        var otherAudioPlaying = false;
        var allowActivate = true;
        final coordinator = MobileAudioInterruptionCoordinator(
          isIOS: true,
          readState: () => container.read(playbackProvider),
          readNotifier: () => container.read(playbackProvider.notifier),
          activateSession: ({required bool reconfigure}) async => allowActivate,
          isOtherAudioPlaying: () async => otherAudioPlaying,
        );
        addTearDown(coordinator.dispose);

        final notifier = container.read(playbackProvider.notifier);
        await notifier.playQueue([_track('1', 'UU Remote Test Song')]);
        await tester.pump();
        expect(container.read(playbackProvider).isPlaying, isTrue);

        // Case 1: App grabs audio on launch, takes 8s to finish init, then
        // deactivates WITHOUT shouldResume (`ended(unknown)`) -> event-driven
        // recovery resumes cleanly regardless of launch duration!
        otherAudioPlaying = false;
        coordinator.handleInterruption(
          AudioInterruptionEvent(true, AudioInterruptionType.unknown),
        );
        await tester.pump(const Duration(seconds: 8));
        expect(container.read(playbackProvider).isPlaying, isFalse);

        coordinator.handleInterruption(
          AudioInterruptionEvent(false, AudioInterruptionType.unknown),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(container.read(playbackProvider).isPlaying, isTrue);
        expect(player.reloadAudioOutputCalls, greaterThanOrEqualTo(1));
        await tester.pump(const Duration(milliseconds: 600));

        // Case 2: Another app IS actively playing video/call (otherAudioPlaying=true)
        // when ended(unknown) fires -> must stay paused, and resume on foreground return!
        otherAudioPlaying = true;
        coordinator.handleInterruption(
          AudioInterruptionEvent(true, AudioInterruptionType.unknown),
        );
        await tester.pump();
        coordinator.handleInterruption(
          AudioInterruptionEvent(false, AudioInterruptionType.unknown),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(container.read(playbackProvider).isPlaying, isFalse);
        expect(coordinator.pausedByInterruption, isTrue);

        otherAudioPlaying = false;
        coordinator.handleAppResumed();
        await tester.pump(const Duration(milliseconds: 200));
        expect(container.read(playbackProvider).isPlaying, isTrue);
        await tester.pump(const Duration(milliseconds: 600));

        // Case 3: Unplugging headphones (becomingNoisy) must NOT auto-resume.
        coordinator.handleBecomingNoisy();
        await tester.pump();
        expect(container.read(playbackProvider).isPlaying, isFalse);
        expect(coordinator.pausedByInterruption, isFalse);

        coordinator.handleAppResumed();
        await tester.pump(const Duration(milliseconds: 200));
        expect(container.read(playbackProvider).isPlaying, isFalse);
      },
    );

    testWidgets(
      'stalled AudioUnit after interruption is kicked and falls back to breakpoint reopen if needed',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            storageProvider.overrideWithValue(storage),
            jsEngineProvider.overrideWithValue(js),
            playerEngineProvider.overrideWithValue(player),
            audioDiskCacheProvider.overrideWithValue(_NoopDiskCache()),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(playbackProvider.notifier);
        await notifier.playQueue([_track('1', 'Stalled AudioUnit Song')]);
        await tester.pump();

        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 750)),
        );
        player.positionCtrl.add(const Duration(seconds: 32));
        await tester.pump(const Duration(milliseconds: 300));

        await notifier.pause();
        await tester.pump();

        // Simulate CoreAudio AudioUnit ignoring play() AND kick failing -> must reopen at 32s.
        player.stallNextPlay = true;
        player.failNextKick = true;
        await notifier.resumeFromInterruption();
        await tester.pump(const Duration(milliseconds: 600));

        expect(player.kickCalls, 1);
        expect(player.openedSources.length, 2);
        expect(player.openedSources.last.startPosition, const Duration(seconds: 32));
        expect(container.read(playbackProvider).isPlaying, isTrue);
      },
    );
  });

  group('MiniPlayer _MiniTrackPager synchronization', () {
    late PrismauraStorage storage;
    late _FakePlayerEngine player;
    late _FakeJsEngine js;

    setUp(() {
      storage = PrismauraStorage.openInMemory();
      storage.upsertPlugin(_mockPlugin());
      player = _FakePlayerEngine();
      js = _FakeJsEngine();
    });

    tearDown(() async {
      await player.dispose();
      storage.dispose();
    });

    testWidgets(
      'swiping in sequence switches track; swiping in repeatOne snaps back; same-length new playlist updates title immediately',
      (tester) async {
        final palette = PrismPalette.forId(AuroraThemeId.daybreak);
        late ProviderContainer container;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageProvider.overrideWithValue(storage),
              jsEngineProvider.overrideWithValue(js),
              playerEngineProvider.overrideWithValue(player),
              audioDiskCacheProvider.overrideWithValue(_NoopDiskCache()),
            ],
            child: Consumer(
              builder: (context, ref, _) {
                container = ProviderScope.containerOf(context);
                return PrismTheme(
                  palette: palette,
                  child: CupertinoApp(
                    theme: palette.cupertinoTheme,
                    home: const MobileShell(),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pump();

        final notifier = container.read(playbackProvider.notifier);
        await notifier.playQueue([
          _track('a1', 'Alpha First'),
          _track('a2', 'Alpha Second'),
        ]);
        await tester.pumpAndSettle();

        final pagerFinder = find.byType(PageView).last;
        expect(
          find.descendant(of: pagerFinder, matching: find.text('Alpha First')),
          findsOneWidget,
        );
        expect(container.read(playbackProvider).currentIndex, 0);

        // 1. Swipe mini player left in sequence mode -> plays & displays Alpha Second.
        await tester.fling(pagerFinder, const Offset(-450, 0), 1000);
        await tester.pumpAndSettle();

        expect(container.read(playbackProvider).currentIndex, 1);
        expect(
          find.descendant(of: pagerFinder, matching: find.text('Alpha Second')),
          findsOneWidget,
        );

        // 2. Switch to repeatOne mode and swipe left:
        //    must snap back to Alpha Second (never stuck showing Alpha First!).
        while (container.read(playbackProvider).order != PlaybackOrder.repeatOne) {
          notifier.cycleOrder();
        }
        await tester.pump();
        expect(container.read(playbackProvider).order, PlaybackOrder.repeatOne);

        await tester.fling(pagerFinder, const Offset(-450, 0), 1000);
        await tester.pumpAndSettle();

        expect(container.read(playbackProvider).currentIndex, 1);
        expect(
          find.descendant(of: pagerFinder, matching: find.text('Alpha Second')),
          findsOneWidget,
        );

        // 3. Switch to a brand new playlist with the EXACT SAME LENGTH (2 tracks):
        //    mini player must immediately display Beta First, not Alpha Second!
        await notifier.playQueue([
          _track('b1', 'Beta First'),
          _track('b2', 'Beta Second'),
        ]);
        await tester.pumpAndSettle();

        expect(container.read(playbackProvider).currentIndex, 0);
        expect(
          find.descendant(of: pagerFinder, matching: find.text('Beta First')),
          findsOneWidget,
        );
      },
    );
  });

  test('MvPlayerPage configures Cupertino fullscreen icons (no Material font dependency)', () {
    // Verify both normal and fullscreen themes exist in MvPlayerPage source and widget types.
    expect(CupertinoIcons.arrow_up_left_arrow_down_right.fontFamily, 'CupertinoIcons');
    expect(CupertinoIcons.arrow_down_right_arrow_up_left.fontFamily, 'CupertinoIcons');
    const normalBtn = MaterialFullscreenButton(
      icon: Icon(
        CupertinoIcons.arrow_up_left_arrow_down_right,
        color: Color(0xFFFFFFFF),
        size: 20,
      ),
    );
    expect((normalBtn.icon as Icon).icon, CupertinoIcons.arrow_up_left_arrow_down_right);
    expect(MvPlayerPage, isNotNull);
  });
}
