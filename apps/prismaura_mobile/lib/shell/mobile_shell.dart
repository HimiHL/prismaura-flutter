import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../pages/cloud_page.dart';
import '../pages/discover_page.dart';
import '../pages/library_page.dart';
import '../pages/now_playing_page.dart';
import '../pages/search_page.dart';
import '../pages/settings_page.dart';
import '../services/artwork_disk_cache.dart';
import '../services/mobile_media_session.dart';
import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/artwork_image.dart';
import '../widgets/prism_ui.dart';
import 'prism_tab_bar.dart';

/// Coordinates OS audio session interruptions (phone calls, Siri, other apps),
/// route changes (unplugging headphones), iOS media service resets, and
/// foreground return recovery.
///
/// Key iOS subtlety: `AVAudioSessionInterruptionType.began` does not distinguish
/// transient vs permanent interruptions, so `audio_session` ALWAYS emits
/// `AudioInterruptionEvent(true, AudioInterruptionType.unknown)` on iOS when an
/// interruption starts, and only maps `shouldResume` to `pause` on `.ended`.
class MobileAudioInterruptionCoordinator {
  MobileAudioInterruptionCoordinator({
    required this.isIOS,
    required this.readState,
    required this.readNotifier,
    required this.activateSession,
    this.isOtherAudioPlaying = _neverOtherAudio,
    this.isMounted = _alwaysMounted,
    this.iosResumeDelay = const Duration(milliseconds: 150),
    this.maxUnknownResumeWindow = const Duration(seconds: 10),
    this.now = DateTime.now,
  });

  static bool _alwaysMounted() => true;
  static Future<bool> _neverOtherAudio() async => false;

  final bool isIOS;
  final PlaybackState Function() readState;
  final PlaybackNotifier Function() readNotifier;
  final Future<bool> Function({required bool reconfigure}) activateSession;
  final Future<bool> Function() isOtherAudioPlaying;
  final bool Function() isMounted;
  final Duration iosResumeDelay;
  final Duration maxUnknownResumeWindow;
  final DateTime Function() now;

  bool _pausedByInterruption = false;
  bool _duckedByInterruption = false;
  bool _resuming = false;
  double? _volumeBeforeDuck;
  DateTime? _interruptionBeganAt;
  Timer? _endedCheckTimer;

  bool get pausedByInterruption => _pausedByInterruption;
  bool get duckedByInterruption => _duckedByInterruption;

  bool get _isWithinUnknownResumeWindow {
    final beganAt = _interruptionBeganAt;
    if (beganAt == null) return true;
    return now().difference(beganAt) <= maxUnknownResumeWindow;
  }

  void _clearInterruptionState() {
    _pausedByInterruption = false;
    _interruptionBeganAt = null;
    _cancelEndedCheck();
  }

  void _cancelEndedCheck() {
    _endedCheckTimer?.cancel();
    _endedCheckTimer = null;
  }

  void dispose() {
    _cancelEndedCheck();
  }

  void onPlaybackStarted() {
    _clearInterruptionState();
    unawaited(activateSession(reconfigure: false));
  }

  void restoreDuckVolume() {
    if (!_duckedByInterruption) return;
    _duckedByInterruption = false;
    final prev = _volumeBeforeDuck;
    _volumeBeforeDuck = null;
    if (prev != null && isMounted()) {
      unawaited(readNotifier().setVolume(prev));
    }
  }

  Future<bool> resumeAfterInterruption({bool requireQuiet = false}) async {
    if (!isMounted() || !_pausedByInterruption || _resuming) return false;
    _resuming = true;
    try {
      if (requireQuiet && isIOS && await isOtherAudioPlaying()) {
        debugPrint(
          '[PrismAura AudioSession] other audio still playing -> staying paused',
        );
        return false;
      }
      final activated = await activateSession(reconfigure: isIOS);
      if (!isMounted() || !_pausedByInterruption) return false;
      if (!activated) {
        debugPrint(
          '[PrismAura AudioSession] setActive(true) rejected -> staying paused',
        );
        return false;
      }
      if (requireQuiet && isIOS && await isOtherAudioPlaying()) {
        debugPrint(
          '[PrismAura AudioSession] other audio resumed during activation -> staying paused',
        );
        return false;
      }
      _clearInterruptionState();
      if (isIOS && iosResumeDelay > Duration.zero) {
        await Future<void>.delayed(iosResumeDelay);
        if (!isMounted()) return false;
      }
      debugPrint('[PrismAura AudioSession] resuming playback after interruption');
      await readNotifier().resumeFromInterruption();
      return true;
    } finally {
      _resuming = false;
    }
  }

  void handleInterruption(AudioInterruptionEvent event) {
    if (!isMounted()) return;
    final pb = readState();
    final isActivePlayback = pb.isPlaying || pb.isBuffering;
    debugPrint(
      '[PrismAura AudioSession] interruption begin=${event.begin} type=${event.type} active=$isActivePlayback pausedByInt=$_pausedByInterruption',
    );
    if (event.begin) {
      _cancelEndedCheck();
      switch (event.type) {
        case AudioInterruptionType.duck:
          if (pb.isPlaying && !_duckedByInterruption) {
            _duckedByInterruption = true;
            _volumeBeforeDuck = pb.volume;
            final ducked = (pb.volume * 0.25).clamp(5.0, pb.volume);
            unawaited(readNotifier().setVolume(ducked));
          }
        case AudioInterruptionType.pause:
          if (isActivePlayback) {
            _pausedByInterruption = true;
            _interruptionBeganAt = now();
            unawaited(readNotifier().pause());
          }
        case AudioInterruptionType.unknown:
          if (isActivePlayback) {
            // On iOS, AVAudioSessionInterruptionType.began ALWAYS emits `unknown`
            // (it only sends `shouldResume` on `.ended`). On Android, `unknown`
            // corresponds to permanent AUDIOFOCUS_LOSS.
            _pausedByInterruption = isIOS;
            _interruptionBeganAt = isIOS ? now() : null;
            unawaited(readNotifier().pause());
          }
      }
    } else {
      switch (event.type) {
        case AudioInterruptionType.duck:
          restoreDuckVolume();
        case AudioInterruptionType.pause:
          restoreDuckVolume();
          _cancelEndedCheck();
          // System explicitly signaled shouldResume == true (e.g. phone call
          // or Siri ended): resume regardless of duration.
          unawaited(resumeAfterInterruption());
        case AudioInterruptionType.unknown:
          restoreDuckVolume();
          if (isIOS && _pausedByInterruption) {
            if (!_isWithinUnknownResumeWindow) {
              debugPrint(
                '[PrismAura AudioSession] unknown interruption exceeded ${maxUnknownResumeWindow.inSeconds}s (e.g. Douyin/video app) -> staying paused',
              );
              _clearInterruptionState();
              return;
            }
            // Brief third-party interruption (<= 10s, e.g. UU Remote launch /
            // splash ad) without `.notifyOthersOnDeactivation`: verify no other
            // audio is playing and reclaim playback.
            _cancelEndedCheck();
            _endedCheckTimer = Timer(const Duration(milliseconds: 250), () {
              _endedCheckTimer = null;
              if (!isMounted() || !_pausedByInterruption) return;
              if (!_isWithinUnknownResumeWindow) {
                _clearInterruptionState();
                return;
              }
              unawaited(resumeAfterInterruption(requireQuiet: true));
            });
          }
      }
    }
  }

  void handleBecomingNoisy() {
    if (!isMounted()) return;
    _clearInterruptionState();
    final pb = readState();
    if (pb.isPlaying || pb.isBuffering) {
      unawaited(readNotifier().pause());
    }
  }

  Future<void> handleMediaServicesReset() async {
    if (!isMounted()) return;
    final shouldResume = _pausedByInterruption || readState().isPlaying;
    final ok = await activateSession(reconfigure: true);
    if (!isMounted() || !ok) return;
    if (shouldResume) {
      _clearInterruptionState();
      if (isIOS && iosResumeDelay > Duration.zero) {
        await Future<void>.delayed(iosResumeDelay);
        if (!isMounted()) return;
      }
      await readNotifier().resumeFromInterruption();
    }
  }

  void handleAppResumed() {
    if (!isMounted()) return;
    restoreDuckVolume();
    if (_pausedByInterruption) {
      if (isIOS && !_isWithinUnknownResumeWindow) {
        debugPrint(
          '[PrismAura AudioSession] app resumed after long interruption (> ${maxUnknownResumeWindow.inSeconds}s) -> staying paused',
        );
        _clearInterruptionState();
        return;
      }
      unawaited(resumeAfterInterruption());
    } else if (readState().isPlaying) {
      unawaited(activateSession(reconfigure: isIOS));
    } else {
      unawaited(readNotifier().retryPendingNetworkRecovery());
    }
  }
}

class MobileShell extends ConsumerStatefulWidget {
  const MobileShell({super.key});

  @override
  ConsumerState<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends ConsumerState<MobileShell>
    with WidgetsBindingObserver {
  int _navIndex = 0;
  bool _showQueue = false;
  double _chrome = 128;
  AudioSession? _audioSession;
  late final MobileAudioInterruptionCoordinator _audioCoordinator;
  StreamSubscription<AudioInterruptionEvent>? _interruptions;
  StreamSubscription<void>? _noisySub;
  StreamSubscription<void>? _mediaServicesResetSub;
  PlaybackNotifier? _playbackNotifier;
  Timer? _errorDismissTimer;

  final _navKeys = List.generate(5, (_) => GlobalKey<NavigatorState>());

  static const _pages = [
    DiscoverPage(),
    SearchPage(),
    LibraryPage(),
    CloudPage(),
    SettingsPage(),
  ];

  @override
  void initState() {
    super.initState();
    final isIOS = !kIsWeb && Platform.isIOS;
    _audioCoordinator = MobileAudioInterruptionCoordinator(
      isIOS: isIOS,
      readState: () => ref.read(playbackProvider),
      readNotifier: () => ref.read(playbackProvider.notifier),
      activateSession: _activateAudioSession,
      isOtherAudioPlaying: _checkOtherAudioPlaying,
      isMounted: () => mounted,
    );
    WidgetsBinding.instance.addObserver(this);
    unawaited(_bindAudioSession());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final notifier = ref.read(playbackProvider.notifier);
      _playbackNotifier = notifier;
      unawaited(
        PrismMediaSessionHandler.ensureInitialized().then((handler) {
          if (!mounted || handler == null) return;
          handler.attach(notifier, ref.read(playbackProvider));
        }),
      );
    });
  }

  Future<bool> _checkOtherAudioPlaying() async {
    if (kIsWeb || !Platform.isIOS) return false;
    try {
      return await AVAudioSession().isOtherAudioPlaying;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _activateAudioSession({bool reconfigure = false}) async {
    try {
      final session = _audioSession ?? await AudioSession.instance;
      _audioSession = session;
      if (reconfigure) {
        await session.configure(const AudioSessionConfiguration.music());
      }
      return await session.setActive(true);
    } catch (_) {
      return false;
    }
  }

  Future<void> _bindAudioSession() async {
    try {
      final session = await AudioSession.instance;
      _audioSession = session;
      await session.configure(const AudioSessionConfiguration.music());
      if (mounted && ref.read(playbackProvider).isPlaying) {
        await session.setActive(true);
      }
      _interruptions = session.interruptionEventStream.listen(
        _audioCoordinator.handleInterruption,
      );
      _noisySub = session.becomingNoisyEventStream.listen((_) {
        _audioCoordinator.handleBecomingNoisy();
      });
      if (!kIsWeb && Platform.isIOS) {
        _mediaServicesResetSub =
            AVAudioSession().mediaServicesWereResetStream.listen((_) {
          unawaited(_audioCoordinator.handleMediaServicesReset());
        });
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _audioCoordinator.handleAppResumed();
    }
  }

  @override
  void dispose() {
    _errorDismissTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _audioCoordinator.dispose();
    final notifier = _playbackNotifier;
    if (notifier != null) {
      PrismMediaSessionHandler.instance?.detach(notifier);
    }
    unawaited(_interruptions?.cancel());
    unawaited(_noisySub?.cancel());
    unawaited(_mediaServicesResetSub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(playbackProvider.select((s) => s.isPlaying), (prev, next) {
      if (next && prev != true) {
        ArtworkDiskCache.instance.setAudioPriorityBusy(false);
        _audioCoordinator.onPlaybackStarted();
      }
    });
    ref.listen<bool>(playbackProvider.select((s) => s.isBuffering), (_, next) {
      ArtworkDiskCache.instance.setAudioPriorityBusy(next);
    });
    ref.listen<PlaybackState>(playbackProvider, (_, next) {
      PrismMediaSessionHandler.instance?.syncFromPlayback(next);
    });
    ref.listen<String?>(
      playbackProvider.select((s) => s.errorMessage),
      (_, next) {
        _errorDismissTimer?.cancel();
        if (next != null) {
          _errorDismissTimer = Timer(const Duration(seconds: 5), () {
            if (!mounted) return;
            ref.read(playbackProvider.notifier).clearError();
          });
        }
      },
    );
    final p = PrismPalette.of(context);
    final error = ref.watch(playbackProvider.select((s) => s.errorMessage));

    return PrismBackdrop(
      child: PrismChrome(
        bottom: _chrome,
        child: Stack(
          children: [
            Positioned.fill(
              child: SafeArea(
                bottom: false,
                child: IndexedStack(
                  index: _navIndex,
                  children: [
                    for (var i = 0; i < _pages.length; i++)
                      Navigator(
                        key: _navKeys[i],
                        onGenerateRoute: (_) => CupertinoPageRoute<void>(
                          // Opaque routes do not show the shell behind them.
                          // Paint the theme background inside the route.
                          builder: (_) => PrismBackdrop(child: _pages[i]),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (error != null)
              Positioned(
                top: 0,
                left: 16,
                right: 16,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xEB2B121C),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0x66FB7185)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                prismErrorText(error),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: Color(0xFFFFFFFF),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            PrismButton(
                              label: '重试',
                              primary: true,
                              compact: true,
                              onPressed: () {
                                final idx = ref.read(playbackProvider).currentIndex;
                                ref
                                    .read(playbackProvider.notifier)
                                    .selectQueueIndex(idx);
                              },
                            ),
                            const SizedBox(width: 6),
                            PrismButton(
                              label: '下一首',
                              compact: true,
                              onPressed: () =>
                                  ref.read(playbackProvider.notifier).next(),
                            ),
                            const SizedBox(width: 4),
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => ref
                                  .read(playbackProvider.notifier)
                                  .clearError(),
                              child: const Padding(
                                padding: EdgeInsets.all(4),
                                child: Icon(
                                  CupertinoIcons.xmark,
                                  size: 16,
                                  color: Color(0xCCFFFFFF),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !_showQueue,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _showQueue = false),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: _showQueue ? 1 : 0),
                    duration: kQueueScrimDuration,
                    curve: Curves.easeOutCubic,
                    builder: (context, t, _) {
                      if (t <= 0.01) return const SizedBox.shrink();
                      final sigma = 12.0 * t;
                      return ClipRect(
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                          child: ColoredBox(
                            color: const Color(0xFF000000).withValues(
                              alpha: (p.isDark ? 0.36 : 0.16) * t,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            AnimatedPositioned(
              duration: kQueueSlideDuration,
              curve: Curves.easeOutCubic,
              left: 0,
              right: 0,
              bottom: _showQueue ? _chrome : -420,
              height: 420,
              child: IgnorePointer(
                ignoring: !_showQueue,
                child: MobileQueueSheet(open: _showQueue),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _MeasureSize(
                onChange: (size) {
                  if ((size.height - _chrome).abs() < 0.5) return;
                  setState(() => _chrome = size.height);
                },
                child: PrismFrostGlass(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _MiniPlayer(
                        queueOpen: _showQueue,
                        onToggleQueue: () {
                          FocusManager.instance.primaryFocus?.unfocus();
                          setState(() => _showQueue = !_showQueue);
                        },
                      ),
                      PrismTabBar(
                        index: _navIndex,
                        onChanged: (i) {
                          FocusManager.instance.primaryFocus?.unfocus();
                          setState(() => _navIndex = i);
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MeasureSize extends StatefulWidget {
  const _MeasureSize({required this.child, required this.onChange});

  final Widget child;
  final ValueChanged<Size> onChange;

  @override
  State<_MeasureSize> createState() => _MeasureSizeState();
}

class _MeasureSizeState extends State<_MeasureSize> {
  Size? _last;

  void _measure() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      if (_last == box.size) return;
      _last = box.size;
      widget.onChange(box.size);
    });
  }

  @override
  Widget build(BuildContext context) {
    _measure();
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _measure();
        return false;
      },
      child: SizeChangedLayoutNotifier(child: widget.child),
    );
  }
}

class _MiniPlayer extends ConsumerWidget {
  const _MiniPlayer({required this.queueOpen, required this.onToggleQueue});

  final bool queueOpen;
  final VoidCallback onToggleQueue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = PrismPalette.of(context);
    final track = ref.watch(playbackProvider.select((s) => s.currentTrack));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final order = ref.watch(playbackProvider.select((s) => s.order));

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
          SizedBox(
            height: 10,
            child: Consumer(
              builder: (context, seekRef, _) {
                final pos = seekRef.watch(playbackProvider.select((s) => s.position));
                final buf = seekRef.watch(playbackProvider.select((s) => s.buffered));
                final dur = seekRef.watch(playbackProvider.select((s) => s.duration));
                final loading =
                    seekRef.watch(playbackProvider.select((s) => s.isBuffering));
                final effective = dur > Duration.zero
                    ? dur
                    : (track?.duration ?? Duration.zero);
                return PrismSeekSlider(
                  position: pos,
                  buffered: buf,
                  duration: effective,
                  isLoading: loading,
                  enabled: track != null,
                  onSeek: (d) => seekRef.read(playbackProvider.notifier).seek(d),
                );
              },
            ),
          ),
          SizedBox(
            height: 64,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  const Expanded(child: _MiniTrackPager()),
                  const SizedBox(width: 2),
                  PrismIconButton(
                    icon: switch (order) {
                      PlaybackOrder.sequential => CupertinoIcons.repeat,
                      PlaybackOrder.repeatOne => CupertinoIcons.repeat_1,
                      PlaybackOrder.shuffle => CupertinoIcons.shuffle,
                    },
                    size: 18,
                    color: order == PlaybackOrder.sequential
                        ? p.textSecondary
                        : p.accent,
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      ref.read(playbackProvider.notifier).cycleOrder();
                    },
                  ),
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: () => ref.read(playbackProvider.notifier).togglePlayPause(),
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: p.playBtnBg,
                        border: Border.all(color: p.border),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        isPlaying
                            ? CupertinoIcons.pause_fill
                            : CupertinoIcons.play_fill,
                        color: p.playBtnFg,
                        size: 17,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  PrismIconButton(
                    icon: CupertinoIcons.list_bullet,
                    size: 19,
                    color: queueOpen ? p.accent : p.textSecondary,
                    onPressed: onToggleQueue,
                  ),
                ],
              ),
            ),
          ),
        ],
    );
  }
}

/// NetEase-style swipeable track strip: uses a continuous virtual PageView
/// so dragging follows the finger 1:1 with zero mid-drag jumps, and only
/// switches playback once the page settles on [ScrollEndNotification].
class _MiniTrackPager extends ConsumerStatefulWidget {
  const _MiniTrackPager();

  @override
  ConsumerState<_MiniTrackPager> createState() => _MiniTrackPagerState();
}

class _MiniTrackPagerState extends ConsumerState<_MiniTrackPager> {
  static const int _kBase = 10000;

  PageController? _ctrl;
  int _settledPage = _kBase;
  int _syncedIndex = -1;
  String _syncedQueueSig = '';
  bool _programmatic = false;
  bool _userDragging = false;
  int _animGen = 0;

  int _indexForPage(int page, int queueLen) =>
      ((page - _kBase) % queueLen + queueLen) % queueLen;

  String _queueSignature(List<MusicItem> queue) {
    if (queue.isEmpty) return '';
    return '${queue.length}|${queue.first.key}|${queue.last.key}';
  }

  void _syncController(int currentIndex, List<MusicItem> queue) {
    final queueLen = queue.length;
    if (queueLen <= 1 || currentIndex < 0 || currentIndex >= queueLen) return;
    final sig = _queueSignature(queue);

    if (_ctrl == null) {
      _settledPage = _kBase + currentIndex;
      _syncedIndex = currentIndex;
      _syncedQueueSig = sig;
      _ctrl = PageController(initialPage: _settledPage);
      return;
    }

    final queueChanged = _syncedQueueSig != sig;
    final indexChanged = _syncedIndex != currentIndex;

    if (queueChanged) {
      _syncedQueueSig = sig;
      _syncedIndex = currentIndex;
      final targetPage = _kBase + currentIndex;
      _settledPage = targetPage;
      _schedulePageMove(targetPage, animate: false);
      return;
    }

    if (indexChanged) {
      final oldIdx = _syncedIndex;
      _syncedIndex = currentIndex;
      var diff = currentIndex - oldIdx;
      if (diff > queueLen ~/ 2) diff -= queueLen;
      if (diff < -(queueLen ~/ 2)) diff += queueLen;
      final targetPage = _settledPage + diff;
      _settledPage = targetPage;
      _schedulePageMove(targetPage, animate: diff.abs() == 1);
      return;
    }

    // Drift guard: if PageView ever gets out of sync with currentIndex
    // (e.g. offstage / background ticker suspension), snap back immediately.
    if (!_userDragging && !_programmatic && _ctrl!.hasClients) {
      final curPage = _ctrl!.page?.round();
      if (curPage != null && _indexForPage(curPage, queueLen) != currentIndex) {
        final targetPage = _kBase + currentIndex;
        _settledPage = targetPage;
        _schedulePageMove(targetPage, animate: false);
      }
    }
  }

  void _schedulePageMove(int targetPage, {required bool animate}) {
    final gen = ++_animGen;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || gen != _animGen || _ctrl == null || !_ctrl!.hasClients) {
        return;
      }
      final curPage = _ctrl!.page?.round() ?? _settledPage;
      if (curPage == targetPage) {
        _programmatic = false;
        return;
      }
      _programmatic = true;
      if (animate && (targetPage - curPage).abs() == 1) {
        _ctrl!
            .animateToPage(
              targetPage,
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
          if (_animGen == gen) _programmatic = false;
        });
      } else {
        _ctrl!.jumpToPage(targetPage);
        if (_animGen == gen) _programmatic = false;
      }
    });
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  void _onScrollEnd(int queueLen, int currentIndex) {
    _userDragging = false;
    if (_programmatic || _ctrl == null || !_ctrl!.hasClients || queueLen <= 1) {
      return;
    }
    final page = _ctrl!.page?.round();
    if (page == null || page == _settledPage) return;

    final targetIdx = _indexForPage(page, queueLen);
    if (targetIdx == currentIndex) {
      _settledPage = page;
      _syncedIndex = currentIndex;
      return;
    }

    final pb = ref.read(playbackProvider);
    final notifier = ref.read(playbackProvider.notifier);
    HapticFeedback.selectionClick();

    // In repeatOne mode, swiping restarts the single track and snaps the pager back
    // so the mini player never gets stuck showing an adjacent track's cover/title.
    if (pb.order == PlaybackOrder.repeatOne) {
      _schedulePageMove(_settledPage, animate: true);
      unawaited(notifier.seekAndPlay(Duration.zero));
      return;
    }

    // What the user swipes into view is always the exact track that plays.
    _settledPage = page;
    _syncedIndex = targetIdx;
    unawaited(notifier.selectQueueIndex(targetIdx));
  }

  Widget _buildTrackRow(
    BuildContext context,
    PrismPalette p,
    MusicItem? item, {
    required bool isCurrent,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: item == null
          ? null
          : () => pushFullScreen(context, const NowPlayingPage()),
      child: Row(
        children: [
          ArtworkImage(url: item?.artwork, size: 46, radius: 10),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item?.title ?? 'PrismAura',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                if (isCurrent)
                  _MiniTime(track: item)
                else
                  Text(
                    item?.artist ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: p.textMuted),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final queue = ref.watch(playbackProvider.select((s) => s.queue));
    final currentIndex =
        ref.watch(playbackProvider.select((s) => s.currentIndex));
    final track = ref.watch(playbackProvider.select((s) => s.currentTrack));

    if (track == null || queue.length <= 1 || currentIndex < 0) {
      return _buildTrackRow(context, p, track, isCurrent: true);
    }

    _syncController(currentIndex, queue);

    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.axis == Axis.horizontal) {
          if (n is ScrollStartNotification && n.dragDetails != null) {
            _userDragging = true;
          } else if (n is ScrollEndNotification) {
            _onScrollEnd(queue.length, currentIndex);
          }
        }
        return false;
      },
      child: PageView.builder(
        controller: _ctrl,
        physics: const BouncingScrollPhysics(
          parent: PageScrollPhysics(),
        ),
        itemCount: _kBase * 2,
        itemBuilder: (context, page) {
          final idx = _indexForPage(page, queue.length);
          final item = queue[idx];
          return _buildTrackRow(
            context,
            p,
            item,
            isCurrent: idx == currentIndex,
          );
        },
      ),
    );
  }
}

class _MiniTime extends ConsumerWidget {
  const _MiniTime({required this.track});

  final MusicItem? track;

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = PrismPalette.of(context);
    if (track == null) {
      return Text(
        '选择一首歌曲开始聆听',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 11.5, color: p.textMuted),
      );
    }
    final pos = ref.watch(playbackProvider.select((s) => s.position));
    final dur = ref.watch(playbackProvider.select((s) => s.duration));
    final activeQuality =
        ref.watch(playbackProvider.select((s) => s.activeQuality));
    final effective = dur > Duration.zero ? dur : (track!.duration ?? Duration.zero);
    final display = effective > Duration.zero && pos > effective ? effective : pos;
    final hasQuality =
        activeQuality != null && activeQuality.trim().isNotEmpty;
    final metaText = Text(
      '${track!.artist}  ·  ${_fmt(display)} / ${_fmt(effective)}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11.5, color: p.textMuted),
    );
    if (!hasQuality) return metaText;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _MiniQualityBadge(quality: activeQuality),
        const SizedBox(width: 6),
        Expanded(child: metaText),
      ],
    );
  }
}

class _MiniQualityBadge extends StatelessWidget {
  const _MiniQualityBadge({required this.quality});

  final String quality;

  static String _shortLabel(String raw) {
    final clean = raw.trim();
    final kbps = QualityRanks.numericKbps(clean);
    if (kbps != null) return '${kbps}k';
    return switch (clean.toLowerCase()) {
      'low' => 'LQ',
      'standard' => '标准',
      'high' => 'HQ',
      'super' => 'SQ',
      'flac' => 'FLAC',
      'flac24bit' => '24-bit',
      'hires' => 'Hi-Res',
      'dolby' => 'Dolby',
      'atmos' => 'Atmos',
      'atmos_plus' => 'Atmos+',
      'master' => 'Master',
      _ => clean.length > 8 ? clean.substring(0, 8).toUpperCase() : clean.toUpperCase(),
    };
  }

  static bool _isHiResOrLossless(String raw) {
    final clean = raw.trim().toLowerCase();
    final kbps = QualityRanks.numericKbps(clean);
    if (kbps != null) return kbps >= 900;
    return switch (clean) {
      'super' ||
      'flac' ||
      'flac24bit' ||
      'hires' ||
      'dolby' ||
      'atmos' ||
      'atmos_plus' ||
      'master' =>
        true,
      _ => false,
    };
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final label = _shortLabel(quality);
    final lossless = _isHiResOrLossless(quality);
    final fg = lossless ? p.accent : p.textSecondary;
    final bg = lossless
        ? p.accent.withValues(alpha: p.isDark ? 0.18 : 0.11)
        : p.textMuted.withValues(alpha: p.isDark ? 0.15 : 0.09);
    final border = lossless
        ? p.accent.withValues(alpha: p.isDark ? 0.42 : 0.30)
        : p.textMuted.withValues(alpha: p.isDark ? 0.28 : 0.22);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: border, width: 0.7),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          height: 1.15,
          letterSpacing: 0.2,
          color: fg,
        ),
      ),
    );
  }
}

Future<void> showMobileQueueModal(BuildContext context) {
  final height = MediaQuery.of(context).size.height * 0.62;
  return showCupertinoModalPopup<void>(
    context: context,
    builder: (ctx) => SizedBox(
      height: height.clamp(360.0, 560.0),
      child: const MobileQueueSheet(open: true),
    ),
  );
}

class MobileQueueSheet extends ConsumerStatefulWidget {
  const MobileQueueSheet({super.key, required this.open});

  final bool open;

  @override
  ConsumerState<MobileQueueSheet> createState() => _MobileQueueSheetState();
}

class _MobileQueueSheetState extends ConsumerState<MobileQueueSheet> {
  static const double _itemExtent = 56.0;
  final _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.open) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToCurrent());
    }
  }

  @override
  void didUpdateWidget(covariant MobileQueueSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open && !oldWidget.open) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToCurrent());
    }
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollToCurrent() {
    if (!mounted || !_scrollCtrl.hasClients) return;
    final pb = ref.read(playbackProvider);
    final idx = pb.currentIndex;
    if (idx < 0 || idx >= pb.queue.length) return;
    final pos = _scrollCtrl.position;
    final viewport = pos.viewportDimension;
    final target = (idx * _itemExtent - (viewport - _itemExtent) / 2)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent);
    _scrollCtrl.jumpTo(target);
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final queue = ref.watch(playbackProvider.select((s) => s.queue));
    final current = ref.watch(playbackProvider.select((s) => s.currentIndex));
    final radar = ref.watch(playbackProvider.select((s) => s.isPersonalRadar));
    final radio = ref.watch(playbackProvider.select((s) => s.isAuroraRadio));
    final prefetched =
        ref.watch(playbackProvider.select((s) => s.prefetchedTrackKeys));

    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      child: PrismFrostGlass(
        showTopHairline: true,
        child: Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: p.textMuted.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 12, 10),
              child: Row(
                children: [
                  Text(
                    radio
                        ? '极光电台 (${queue.length})'
                        : radar
                            ? '私人雷达 (${queue.length})'
                            : '播放队列 (${queue.length})',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  if (queue.isNotEmpty && current >= 0)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _scrollToCurrent,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(CupertinoIcons.location,
                                size: 13.5, color: p.accent),
                            const SizedBox(width: 4),
                            Text(
                              '定位当前',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: p.accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Container(height: 0.5, color: p.border),
            Expanded(
              child: queue.isEmpty
                  ? Center(
                      child: Text('播放队列为空',
                          style: TextStyle(fontSize: 13.5, color: p.textMuted)),
                    )
                  : ListView.builder(
                      controller: _scrollCtrl,
                      itemExtent: _itemExtent,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      itemCount: queue.length,
                      itemBuilder: (context, i) {
                        final item = queue[i];
                        final active = i == current;
                        final isWarm = !active && prefetched.contains(item.key);
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => ref
                              .read(playbackProvider.notifier)
                              .selectQueueIndex(i),
                          child: Container(
                            alignment: Alignment.centerLeft,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                            ),
                            decoration: BoxDecoration(
                              color: active
                                  ? p.accent.withValues(alpha: p.isDark ? 0.16 : 0.10)
                                  : const Color(0x00000000),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                if (active) ...[
                                  Icon(CupertinoIcons.waveform,
                                      size: 14, color: p.accent),
                                  const SizedBox(width: 8),
                                ],
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: active
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                          color: active ? p.accent : p.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        item.artist,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: p.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (isWarm) ...[
                                  const SizedBox(width: 6),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 5,
                                        height: 5,
                                        decoration: const BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: Color(0xFF22C55E),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        '已预载',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          color: p.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                                PrismIconButton(
                                  icon: CupertinoIcons.xmark,
                                  size: 14,
                                  onPressed: () => ref
                                      .read(playbackProvider.notifier)
                                      .removeFromQueue(i),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
