import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:window_manager/window_manager.dart';

import '../pages/cloud_page.dart';
import '../pages/discover_page.dart';
import '../pages/library_page.dart';
import '../pages/mv_player_page.dart';
import '../pages/now_playing_page.dart';
import '../pages/search_page.dart';
import '../pages/settings_page.dart';
import '../services/desktop_lyrics_service.dart';
import '../services/desktop_media_controls_service.dart';
import '../services/desktop_tray_service.dart';
import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import 'artwork_image.dart';
import 'prism_ui.dart';

class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key});

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  int _navIndex = 0;
  bool _showQueueDrawer = false;
  bool _desktopLyricsVisible = false;
  bool _desktopLyricsLocked = false;
  DesktopTrayService? _trayService;
  DesktopMediaControlsService? _mediaControls;
  DesktopLyricsService? _desktopLyrics;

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
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);

    final mediaControls = DesktopMediaControlsService(
      onPlay: () {
        if (!ref.read(playbackProvider).isPlaying) {
          ref.read(playbackProvider.notifier).togglePlayPause();
        }
      },
      onPause: () {
        if (ref.read(playbackProvider).isPlaying) {
          ref.read(playbackProvider.notifier).togglePlayPause();
        }
      },
      onTogglePlayPause: () =>
          ref.read(playbackProvider.notifier).togglePlayPause(),
      onNext: () => ref.read(playbackProvider.notifier).next(),
      onPrev: () => ref.read(playbackProvider.notifier).previous(),
    );
    _mediaControls = mediaControls;
    unawaited(mediaControls.init().then((_) {
      if (!mounted) return;
      final pb = ref.read(playbackProvider);
      final t = pb.currentTrack;
      mediaControls.updatePlayback(
        title: t?.title,
        artist: t?.artist,
        album: t?.album,
        artwork: t?.artwork,
        isPlaying: pb.isPlaying,
      );
    }));

    final lyricsService = DesktopLyricsService(
      storage: ref.read(storageProvider),
      onPrev: () => ref.read(playbackProvider.notifier).previous(),
      onTogglePlayPause: () =>
          ref.read(playbackProvider.notifier).togglePlayPause(),
      onNext: () => ref.read(playbackProvider.notifier).next(),
      onStateChanged: () {
        final svc = _desktopLyrics;
        if (svc == null) return;
        _trayService?.updateDesktopLyrics(
          visible: svc.visible,
          locked: svc.locked,
        );
        if (mounted) {
          setState(() {
            _desktopLyricsVisible = svc.visible;
            _desktopLyricsLocked = svc.locked;
          });
        }
      },
    );
    _desktopLyrics = lyricsService;
    unawaited(lyricsService.init().then((_) {
      if (!mounted) return;
      final pb = ref.read(playbackProvider);
      lyricsService.syncFromPlayback(
        lyrics: pb.lyrics,
        position: pb.position,
        lyricOffsetMs: pb.lyricOffsetMs,
        isPlaying: pb.isPlaying,
        currentTrack: pb.currentTrack,
      );
      _trayService?.updateDesktopLyrics(
        visible: lyricsService.visible,
        locked: lyricsService.locked,
      );
      setState(() {
        _desktopLyricsVisible = lyricsService.visible;
        _desktopLyricsLocked = lyricsService.locked;
      });
    }));

    final tray = DesktopTrayService(
      shouldCloseToTray: () => ref.read(settingsProvider).closeToTray,
      onTogglePlayPause: () =>
          ref.read(playbackProvider.notifier).togglePlayPause(),
      onPrev: () => ref.read(playbackProvider.notifier).previous(),
      onNext: () => ref.read(playbackProvider.notifier).next(),
      onToggleDesktopLyrics: () =>
          unawaited(_desktopLyrics?.toggleVisible()),
      onToggleDesktopLyricsLock: () =>
          unawaited(_desktopLyrics?.toggleLocked()),
      onBeforeQuit: () async {
        await _desktopLyrics?.dispose();
        await _mediaControls?.dispose();
        await ref.read(playerEngineProvider).dispose();
        await ref.read(jsEngineProvider).dispose();
      },
    );
    _trayService = tray;
    unawaited(tray.init().then((_) {
      if (!mounted) return;
      final pb = ref.read(playbackProvider);
      tray.updatePlayback(
        trackTitle: pb.currentTrack?.title,
        artist: pb.currentTrack?.artist,
        isPlaying: pb.isPlaying,
      );
      tray.updateDesktopLyrics(
        visible: _desktopLyrics?.visible ?? false,
        locked: _desktopLyrics?.locked ?? false,
      );
    }));

    // Safeguard on Windows/macOS/Linux: ensure the main window is shown & focused
    // after the first Flutter frame even if `waitUntilReadyToShow` raced.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
        unawaited(() async {
          try {
            final visBefore = await windowManager.isVisible();
            final minBefore = await windowManager.isMinimized();
            final boundsBefore = await windowManager.getBounds();
            if (minBefore) {
              await windowManager.restore();
            }
            await windowManager.show();
            await windowManager.focus();
            final visAfter = await windowManager.isVisible();
            final boundsAfter = await windowManager.getBounds();
            final msg =
                '[PrismAura Window] before(vis=$visBefore min=$minBefore bounds=$boundsBefore) after(vis=$visAfter bounds=$boundsAfter)';
            debugPrint(msg);
          } catch (e) {
            debugPrint('[PrismAura Window] show safeguard failed: $e');
          }
        }());
      }
    });
  }

  Timer? _errorDismissTimer;

  @override
  void dispose() {
    _errorDismissTimer?.cancel();
    unawaited(_desktopLyrics?.dispose());
    unawaited(_mediaControls?.dispose());
    _trayService?.disposeTray();
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    super.dispose();
  }

  /// Desktop media shortcuts: Space (play/pause), Ctrl+Left/Right (prev/next),
  /// Ctrl+Up/Down (volume +/-5%). Automatically yields when typing in a TextField.
  bool _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final focusedWidget = FocusManager.instance.primaryFocus?.context?.widget;
    if (focusedWidget is EditableText) return false;

    final isCtrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final key = event.logicalKey;

    // Hardware media keys when window is focused (on Windows, SMTC handles them globally
    // so skip here to avoid double-triggering Next/Prev/PlayPause).
    if (!Platform.isWindows) {
      if (key == LogicalKeyboardKey.mediaPlayPause) {
        ref.read(playbackProvider.notifier).togglePlayPause();
        return true;
      }
      if (key == LogicalKeyboardKey.mediaPlay) {
        if (!ref.read(playbackProvider).isPlaying) {
          ref.read(playbackProvider.notifier).togglePlayPause();
        }
        return true;
      }
      if (key == LogicalKeyboardKey.mediaPause ||
          key == LogicalKeyboardKey.mediaStop) {
        if (ref.read(playbackProvider).isPlaying) {
          ref.read(playbackProvider.notifier).togglePlayPause();
        }
        return true;
      }
      if (key == LogicalKeyboardKey.mediaTrackNext) {
        ref.read(playbackProvider.notifier).next();
        return true;
      }
      if (key == LogicalKeyboardKey.mediaTrackPrevious) {
        ref.read(playbackProvider.notifier).previous();
        return true;
      }
    }

    if (key == LogicalKeyboardKey.escape && _showQueueDrawer) {
      setState(() => _showQueueDrawer = false);
      return true;
    }
    if (!isCtrl && key == LogicalKeyboardKey.space) {
      ref.read(playbackProvider.notifier).togglePlayPause();
      return true;
    }
    if (isCtrl && key == LogicalKeyboardKey.arrowRight) {
      ref.read(playbackProvider.notifier).next();
      return true;
    }
    if (isCtrl && key == LogicalKeyboardKey.arrowLeft) {
      ref.read(playbackProvider.notifier).previous();
      return true;
    }
    if (isCtrl && key == LogicalKeyboardKey.arrowUp) {
      final vol = ref.read(playbackProvider).volume;
      ref.read(playbackProvider.notifier).setVolume(vol + 5);
      return true;
    }
    if (isCtrl && key == LogicalKeyboardKey.arrowDown) {
      final vol = ref.read(playbackProvider).volume;
      ref.read(playbackProvider.notifier).setVolume(vol - 5);
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    // Sync tray & Windows SMTC only when track metadata or playing state changes (0 overhead at 4Hz).
    ref.listen<(String?, String?, String?, String?, bool)>(
      playbackProvider.select(
        (s) => (
          s.currentTrack?.title,
          s.currentTrack?.artist,
          s.currentTrack?.album,
          s.currentTrack?.artwork,
          s.isPlaying,
        ),
      ),
      (_, next) {
        _trayService?.updatePlayback(
          trackTitle: next.$1,
          artist: next.$2,
          isPlaying: next.$5,
        );
        _mediaControls?.updatePlayback(
          title: next.$1,
          artist: next.$2,
          album: next.$3,
          artwork: next.$4,
          isPlaying: next.$5,
        );
      },
    );

    // Push active lyric line to native floating desktop lyrics window (deduped in service).
    ref.listen<(List<LyricLine>, Duration, int, bool, MusicItem?)>(
      playbackProvider.select(
        (s) => (
          s.lyrics,
          s.position,
          s.lyricOffsetMs,
          s.isPlaying,
          s.currentTrack,
        ),
      ),
      (_, next) {
        _desktopLyrics?.syncFromPlayback(
          lyrics: next.$1,
          position: next.$2,
          lyricOffsetMs: next.$3,
          isPlaying: next.$4,
          currentTrack: next.$5,
        );
      },
    );

    // Auto-dismiss playback error toast after 5s so it never blocks the UI.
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

    // Only watch errorMessage here — ZERO 10Hz rebuilds of sidebar or pages!
    final errorMessage =
        ref.watch(playbackProvider.select((s) => s.errorMessage));
    final p = PrismPalette.of(context);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: PrismBackdrop(
        child: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  Row(
                    children: [
                      // Full-height Left Sidebar (seamless brand header + nav, zero seam in frosted mode)
                  PrismFrostLayer(
                    sigma: 24,
                    child: Container(
                      width: 216,
                      decoration: BoxDecoration(
                        color: p.sidebarBg,
                        border: Border(right: BorderSide(color: p.border)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (Platform.isMacOS)
                            const DragToMoveArea(
                              child: SizedBox(height: 28, width: double.infinity),
                            ),
                          DragToMoveArea(
                            child: SizedBox(
                              height: Platform.isMacOS ? 40 : 46,
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 18),
                                child: Row(
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(6),
                                      child: Image.asset(
                                        'assets/tray/app_icon.png',
                                        width: 22,
                                        height: 22,
                                        filterQuality: FilterQuality.medium,
                                      ),
                                    ),
                                    const SizedBox(width: 9),
                                    Text(
                                      'PrismAura',
                                      style: TextStyle(
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.3,
                                        color: p.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          _sectionLabel('探索', p),
                          _SidebarItem(
                            icon: Icons.explore_rounded,
                            label: '发现音乐',
                            selected: _navIndex == 0,
                            onTap: () => setState(() => _navIndex = 0),
                          ),
                          _SidebarItem(
                            icon: Icons.search_rounded,
                            label: '聚合搜索',
                            selected: _navIndex == 1,
                            onTap: () => setState(() => _navIndex = 1),
                          ),
                          const SizedBox(height: 14),
                          _sectionLabel('音乐库', p),
                          _SidebarItem(
                            icon: Icons.library_music_rounded,
                            label: '我的曲库',
                            selected: _navIndex == 2,
                            onTap: () => setState(() => _navIndex = 2),
                          ),
                          _SidebarItem(
                            icon: Icons.cloud_queue_rounded,
                            label: '云端同步',
                            selected: _navIndex == 3,
                            onTap: () => setState(() => _navIndex = 3),
                          ),
                          const Spacer(),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Divider(color: p.border),
                          ),
                          const SizedBox(height: 8),
                          _SidebarItem(
                            icon: Icons.extension_rounded,
                            label: '音源与设置',
                            selected: _navIndex == 4,
                            onTap: () => setState(() => _navIndex = 4),
                          ),
                          const SizedBox(height: 14),
                        ],
                      ),
                    ),
                  ),
                  // Right side: on Windows/Linux show window controls bar; on macOS
                  // traffic lights live in the left sidebar so only keep a slim drag strip
                  // (except Discover page, which places its title in the top bar).
                  Expanded(
                    child: Column(
                      children: [
                        if (Platform.isMacOS && _navIndex != 0)
                          const DragToMoveArea(
                            child: SizedBox(height: 10, width: double.infinity),
                          )
                        else
                          PrismWindowTitleBar(
                            reserveMacTrafficLights: false,
                            leading: _navIndex == 0
                                ? Padding(
                                    padding: const EdgeInsets.only(left: 28),
                                    child: Text(
                                      '发现音乐',
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w700,
                                        color: p.textPrimary,
                                      ),
                                    ),
                                  )
                                : null,
                          ),
                        Expanded(
                          child: Stack(
                            children: [
                              IndexedStack(index: _navIndex, children: _pages),
                              if (errorMessage != null)
                                Positioned(
                                  top: 12,
                                  right: 20,
                                  child: Container(
                                    constraints:
                                        const BoxConstraints(maxWidth: 420),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: const Color(0xEB2B121C),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: const Color(0x66FB7185),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.error_outline_rounded,
                                            color: Color(0xFFFB7185), size: 17),
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Text(
                                            errorMessage,
                                            style: const TextStyle(
                                                fontSize: 12.5,
                                                color: Colors.white),
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        PrismButton(
                                          label: '下一首',
                                          compact: true,
                                          onPressed: () => ref
                                              .read(playbackProvider.notifier)
                                              .next(),
                                        ),
                                        const SizedBox(width: 4),
                                        InkWell(
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          onTap: () => ref
                                              .read(playbackProvider.notifier)
                                              .clearError(),
                                          child: const Padding(
                                            padding: EdgeInsets.all(4),
                                            child: Icon(
                                              Icons.close_rounded,
                                              size: 16,
                                              color: Color(0xCCFFFFFF),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                    ],
                  ),
                  // Click-outside barrier to dismiss queue drawer
                  Positioned.fill(
                    top: Platform.isMacOS ? 0 : 46,
                    child: IgnorePointer(
                      ignoring: !_showQueueDrawer,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => _showQueueDrawer = false),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 200),
                          opacity: _showQueueDrawer ? 1.0 : 0.0,
                          child: ColoredBox(
                            color: Colors.black.withValues(
                              alpha: p.isDark ? 0.34 : 0.12,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Slide-over floating queue drawer (never squeezes main content)
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    top: Platform.isMacOS ? 10 : 46,
                    bottom: 0,
                    right: _showQueueDrawer ? 0 : -340,
                    width: 320,
                    child: IgnorePointer(
                      ignoring: !_showQueueDrawer,
                      child: _QueuePanel(
                        isOpen: _showQueueDrawer,
                        onClose: () =>
                            setState(() => _showQueueDrawer = false),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            _BottomDock(
              showQueueDrawer: _showQueueDrawer,
              onToggleQueue: () =>
                  setState(() => _showQueueDrawer = !_showQueueDrawer),
              desktopLyricsVisible: _desktopLyricsVisible,
              desktopLyricsLocked: _desktopLyricsLocked,
              onToggleDesktopLyrics: () =>
                  unawaited(_desktopLyrics?.toggleVisible()),
              onToggleDesktopLyricsLock: () =>
                  unawaited(_desktopLyrics?.toggleLocked()),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(String text, PrismPalette p) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 16, 6),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.8,
            color: p.textMuted,
          ),
        ),
      );
}

class _QueuePanel extends ConsumerStatefulWidget {
  const _QueuePanel({
    required this.isOpen,
    required this.onClose,
  });

  final bool isOpen;
  final VoidCallback onClose;

  @override
  ConsumerState<_QueuePanel> createState() => _QueuePanelState();
}

class _QueuePanelState extends ConsumerState<_QueuePanel> {
  static const double _rowExtent = 58.0;
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _QueuePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isOpen && widget.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _anchorToCurrent(animate: false);
      });
    }
  }

  void _anchorToCurrent({bool animate = true}) {
    if (!mounted || !_scrollController.hasClients) return;
    final pb = ref.read(playbackProvider);
    final idx = pb.currentIndex;
    if (idx < 0 || idx >= pb.queue.length) return;
    final pos = _scrollController.position;
    final target = (idx * _rowExtent - pos.viewportDimension * 0.35)
        .clamp(0.0, pos.maxScrollExtent);
    if (animate) {
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scrollController.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(
      playbackProvider.select((s) => s.currentIndex),
      (_, __) {
        if (widget.isOpen) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _anchorToCurrent(animate: true);
          });
        }
      },
    );

    final p = PrismPalette.of(context);
    final queue = ref.watch(playbackProvider.select((s) => s.queue));
    final currentIndex =
        ref.watch(playbackProvider.select((s) => s.currentIndex));
    final isRadar =
        ref.watch(playbackProvider.select((s) => s.isPersonalRadar));
    final prefetchedKeys =
        ref.watch(playbackProvider.select((s) => s.prefetchedTrackKeys));

    return PrismFrostLayer(
      sigma: 24,
      child: Container(
        width: 320,
        decoration: BoxDecoration(
          color: p.isFrosted ? p.dialogBg : p.sidebarBg,
          borderRadius: const BorderRadius.only(topLeft: Radius.circular(14)),
          border: Border(
            left: BorderSide(color: p.border),
            top: BorderSide(color: p.border),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: p.isDark ? 0.42 : 0.12),
              blurRadius: 24,
              offset: const Offset(-6, 0),
            ),
          ],
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 10, 10),
              child: Row(
                children: [
                  Text(
                    isRadar
                        ? '私人雷达 (${queue.length})'
                        : '播放队列 (${queue.length})',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  if (currentIndex >= 0 && currentIndex < queue.length)
                    IconButton(
                      tooltip: '定位当前播放',
                      icon: Icon(Icons.my_location_rounded,
                          size: 15, color: p.textMuted),
                      onPressed: () => _anchorToCurrent(animate: true),
                    ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
                    onPressed: widget.onClose,
                  ),
                ],
              ),
            ),
            Divider(color: p.border),
            Expanded(
              child: queue.isEmpty
                  ? Center(
                      child: Text('播放队列为空',
                          style: TextStyle(fontSize: 13, color: p.textMuted)),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      itemExtent: _rowExtent,
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      itemCount: queue.length,
                      itemBuilder: (context, i) => _QueueRow(
                        item: queue[i],
                        isCurrent: i == currentIndex,
                        isPrefetched: prefetchedKeys.contains(queue[i].key),
                        onTap: () => ref
                            .read(playbackProvider.notifier)
                            .selectQueueIndex(i),
                        onRemove: () => ref
                            .read(playbackProvider.notifier)
                            .removeFromQueue(i),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BottomDock extends ConsumerWidget {
  const _BottomDock({
    required this.showQueueDrawer,
    required this.onToggleQueue,
    required this.desktopLyricsVisible,
    required this.desktopLyricsLocked,
    required this.onToggleDesktopLyrics,
    required this.onToggleDesktopLyricsLock,
  });

  final bool showQueueDrawer;
  final VoidCallback onToggleQueue;
  final bool desktopLyricsVisible;
  final bool desktopLyricsLocked;
  final VoidCallback onToggleDesktopLyrics;
  final VoidCallback onToggleDesktopLyricsLock;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = PrismPalette.of(context);
    // Watch ONLY non-ticking state; seek bar & time text are isolated Consumers!
    final track = ref.watch(playbackProvider.select((s) => s.currentTrack));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final order = ref.watch(playbackProvider.select((s) => s.order));
    final volume = ref.watch(playbackProvider.select((s) => s.volume));
    final activeQuality =
        ref.watch(playbackProvider.select((s) => s.activeQuality));
    final preferredQuality =
        ref.watch(settingsProvider.select((s) => s.preferredQuality));
    final isFav = track != null &&
        ref.watch(libraryProvider.select((s) => s.isFavorite(track.key)));
    final plugin = track != null
        ? ref.watch(pluginsProvider.select((s) => s.byId(track.pluginId)))
        : null;
    final availableQualities = track != null && track.qualities.isNotEmpty
        ? QualityRanks.sortQualities(track.qualities)
        : QualityRanks.sortQualities(
            plugin?.meta.supportedQualities ?? QualityRanks.defaultQualities,
          );

    return PrismFrostLayer(
      sigma: 28,
      child: Container(
        decoration: BoxDecoration(
          color: p.dockBg,
          border: Border(top: BorderSide(color: p.border)),
        ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Isolated Consumer: ONLY thin top seek bar rebuilds at 10Hz
          SizedBox(
            height: 10,
            child: Consumer(
              builder: (context, seekRef, _) {
                final pos =
                    seekRef.watch(playbackProvider.select((s) => s.position));
                final buf =
                    seekRef.watch(playbackProvider.select((s) => s.buffered));
                final dur =
                    seekRef.watch(playbackProvider.select((s) => s.duration));
                final loading =
                    seekRef.watch(playbackProvider.select((s) => s.isBuffering));
                final effectiveDur = dur > Duration.zero
                    ? dur
                    : (track?.duration ?? Duration.zero);
                return RepaintBoundary(
                  child: PrismSeekSlider(
                    position: pos,
                    buffered: buf,
                    duration: effectiveDur,
                    isLoading: loading,
                    enabled: track != null,
                    onSeek: (d) =>
                        seekRef.read(playbackProvider.notifier).seek(d),
                  ),
                );
              },
            ),
          ),
          SizedBox(
            height: 68,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  // Left: Cover + Meta
                  Expanded(
                    flex: 4,
                    child: MouseRegion(
                      cursor: track == null
                          ? SystemMouseCursors.basic
                          : SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: track == null
                            ? null
                            : () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                      builder: (_) => const NowPlayingPage()),
                                ),
                        child: Row(
                          children: [
                            ArtworkImage(
                                url: track?.artwork, size: 46, radius: 9),
                            const SizedBox(width: 12),
                            Expanded(
                              child: SizedBox(
                                height: 46,
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      track?.title ?? 'PrismAura',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textHeightBehavior:
                                          const TextHeightBehavior(
                                        applyHeightToFirstAscent: false,
                                        applyHeightToLastDescent: false,
                                      ),
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        height: 1.2,
                                        fontWeight: FontWeight.w600,
                                        color: p.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 5),
                                    _DockTimeLine(track: track),
                                  ],
                                ),
                              ),
                            ),
                            if (track != null)
                              IconButton(
                                icon: Icon(
                                  isFav
                                      ? Icons.favorite_rounded
                                      : Icons.favorite_border_rounded,
                                  size: 18,
                                  color: isFav
                                      ? const Color(0xFFFB7185)
                                      : p.textSecondary,
                                ),
                                onPressed: () => ref
                                    .read(libraryProvider.notifier)
                                    .toggleFavorite(track),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  // Center: Transport Controls
                  Expanded(
                    flex: 4,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: '切换循环模式',
                          icon: Icon(
                            switch (order) {
                              PlaybackOrder.sequential => Icons.repeat_rounded,
                              PlaybackOrder.repeatOne =>
                                Icons.repeat_one_rounded,
                              PlaybackOrder.shuffle => Icons.shuffle_rounded,
                            },
                            size: 18,
                            color: p.textSecondary,
                          ),
                          onPressed: () =>
                              ref.read(playbackProvider.notifier).cycleOrder(),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: '上一首 (Ctrl+←)',
                          icon: Icon(Icons.skip_previous_rounded,
                              size: 24, color: p.textPrimary),
                          onPressed: () =>
                              ref.read(playbackProvider.notifier).previous(),
                        ),
                        const SizedBox(width: 6),
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => ref
                                .read(playbackProvider.notifier)
                                .togglePlayPause(),
                            child: Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: p.playBtnBg,
                                border: Border.all(color: p.border),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                color: p.playBtnFg,
                                size: 22,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton(
                          tooltip: '下一首 (Ctrl+→)',
                          icon: Icon(Icons.skip_next_rounded,
                              size: 24, color: p.textPrimary),
                          onPressed: () =>
                              ref.read(playbackProvider.notifier).next(),
                        ),
                        const SizedBox(width: 4),
                        SizedBox(
                          width: 40,
                          height: 40,
                          child: (track != null &&
                                  track.hasMv &&
                                  plugin?.meta.capabilities.mvSource == true)
                              ? IconButton(
                                  tooltip: '播放 MV',
                                  icon: Icon(Icons.ondemand_video_rounded,
                                      size: 18, color: p.accent),
                                  onPressed: () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                        builder: (_) =>
                                            MvPlayerPage(track: track)),
                                  ),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),

                  // Right: Volume + Lyrics + Queue
                  Expanded(
                    flex: 4,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Icon(Icons.volume_up_rounded,
                            size: 16, color: p.textSecondary),
                        SizedBox(
                          width: 90,
                          child: SliderTheme(
                            data: SliderThemeData(
                              trackHeight: 2.5,
                              activeTrackColor: p.textSecondary,
                              inactiveTrackColor: p.border,
                              thumbColor: p.textPrimary,
                              overlayShape: SliderComponentShape.noOverlay,
                              thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 4.5),
                            ),
                            child: Slider(
                              value: volume.clamp(0, 100),
                              max: 100,
                              onChanged: (v) => ref
                                  .read(playbackProvider.notifier)
                                  .setVolume(v),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Consumer(
                          builder: (context, radioRef, _) {
                            final radio = radioRef.watch(
                              playbackProvider.select(
                                (s) => (s.isAuroraRadio, s.radioLoading),
                              ),
                            );
                            final isRadio = radio.$1;
                            final loading = radio.$2;
                            return Tooltip(
                              message: isRadio
                                  ? '极光电台已开启（点击关闭，右键换一批）'
                                  : '开启极光电台（不打断当前曲目）',
                              child: GestureDetector(
                                onSecondaryTap: loading
                                    ? null
                                    : () => radioRef
                                        .read(playbackProvider.notifier)
                                        .refreshAuroraRadioUpcoming(),
                                child: IconButton(
                                  icon: loading
                                      ? SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: p.accent,
                                          ),
                                        )
                                      : Icon(
                                          Icons.radio_rounded,
                                          size: 18,
                                          color: isRadio
                                              ? p.accent
                                              : p.textSecondary,
                                        ),
                                  onPressed: loading
                                      ? null
                                      : () => radioRef
                                          .read(playbackProvider.notifier)
                                          .toggleAuroraRadio(),
                                ),
                              ),
                            );
                          },
                        ),
                        if (Platform.isWindows || Platform.isMacOS)
                          Tooltip(
                            message: desktopLyricsVisible
                                ? (desktopLyricsLocked
                                    ? '桌面歌词已锁定（左键关闭，右键解锁穿透）'
                                    : '关闭桌面歌词（右键锁定点击穿透）')
                                : '开启桌面歌词（支持拖动与点击穿透）',
                            child: GestureDetector(
                              onSecondaryTap: onToggleDesktopLyricsLock,
                              child: IconButton(
                                icon: Stack(
                                  clipBehavior: Clip.none,
                                  alignment: Alignment.center,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 4, vertical: 1),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: desktopLyricsVisible
                                              ? p.accent
                                              : p.textSecondary
                                                  .withValues(alpha: 0.65),
                                          width: 1.2,
                                        ),
                                      ),
                                      child: Text(
                                        '词',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          height: 1.1,
                                          color: desktopLyricsVisible
                                              ? p.accent
                                              : p.textSecondary,
                                        ),
                                      ),
                                    ),
                                    if (desktopLyricsVisible &&
                                        desktopLyricsLocked)
                                      Positioned(
                                        right: -5,
                                        top: -5,
                                        child: Icon(
                                          Icons.lock_rounded,
                                          size: 10,
                                          color: p.accent,
                                        ),
                                      ),
                                  ],
                                ),
                                onPressed: onToggleDesktopLyrics,
                              ),
                            ),
                          ),
                        IconButton(
                          tooltip: '全屏极光词页',
                          icon: Icon(Icons.lyrics_outlined,
                              size: 18, color: p.textSecondary),
                          onPressed: track == null
                              ? null
                              : () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                        builder: (_) => const NowPlayingPage()),
                                  ),
                        ),
                        IconButton(
                          tooltip: '播放队列',
                          icon: Icon(
                            Icons.queue_music_rounded,
                            size: 19,
                            color: showQueueDrawer ? p.accent : p.textSecondary,
                          ),
                          onPressed: onToggleQueue,
                        ),
                        if (track != null) ...[
                          const SizedBox(width: 6),
                          PrismMenuButton<String>(
                            tooltip: '当前播放音质（点击切换）',
                            menuWidth: 168,
                            preferAbove: true,
                            onSelected: (q) => ref
                                .read(playbackProvider.notifier)
                                .switchQuality(q),
                            entriesBuilder: () {
                              final current =
                                  activeQuality ?? preferredQuality;
                              return [
                                for (final q in availableQualities)
                                  PrismMenuEntry.item(
                                    value: q,
                                    label: QualityRanks.formatLabel(q),
                                    selected: q == current,
                                  ),
                              ];
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(6),
                                color: p.chipActiveBg,
                              ),
                              child: Text(
                                _shortQualityLabel(
                                  activeQuality ?? preferredQuality,
                                ),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: p.chipActiveFg,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }

  String _shortQualityLabel(String q) {
    final kbps = QualityRanks.numericKbps(q);
    if (kbps != null) return '${kbps}k';
    return switch (q.toLowerCase()) {
      'low' => '流畅',
      'standard' => '标准',
      'high' => '高品质',
      'super' => '无损',
      'flac' => 'FLAC',
      'flac24bit' => 'Hi-Res 24bit',
      'hires' => 'Hi-Res',
      'dolby' => '杜比',
      'atmos' => 'Atmos',
      'atmos_plus' => 'Atmos+',
      'master' => '母带',
      _ => q.toUpperCase(),
    };
  }
}

/// Tiny isolated widget that ONLY updates the `artist · mm:ss / mm:ss` text.
class _DockTimeLine extends ConsumerWidget {
  const _DockTimeLine({required this.track});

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
    final effectiveDur =
        dur > Duration.zero ? dur : (track!.duration ?? Duration.zero);
    final displayPos =
        effectiveDur > Duration.zero && pos > effectiveDur ? effectiveDur : pos;

    return ExcludeSemantics(
      child: Text(
        '${track!.artist}  ·  ${_fmt(displayPos)} / ${_fmt(effectiveDur)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textHeightBehavior: const TextHeightBehavior(
          applyHeightToFirstAscent: false,
          applyHeightToLastDescent: false,
        ),
        style: TextStyle(fontSize: 11.5, height: 1.2, color: p.textMuted),
      ),
    );
  }
}

class _QueueRow extends StatefulWidget {
  const _QueueRow({
    required this.item,
    required this.isCurrent,
    required this.isPrefetched,
    required this.onTap,
    required this.onRemove,
  });

  final MusicItem item;
  final bool isCurrent;
  final bool isPrefetched;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  State<_QueueRow> createState() => _QueueRowState();
}

class _QueueRowState extends State<_QueueRow> {
  bool _hover = false;

  @override
  void didUpdateWidget(covariant _QueueRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.key != widget.item.key && _hover) _hover = false;
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final bg = widget.isCurrent
        ? p.accent.withValues(alpha: _hover ? 0.21 : 0.14)
        : (_hover
            ? (p.isDark
                ? Colors.white.withValues(alpha: 0.06)
                : Colors.black.withValues(alpha: 0.05))
            : Colors.transparent);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: bg,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: widget.isCurrent
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: widget.isCurrent ? p.accent : p.textPrimary,
                        ),
                      ),
                      Text(
                        widget.item.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: p.textMuted),
                      ),
                    ],
                  ),
                ),
                if (widget.isPrefetched && !widget.isCurrent)
                  Padding(
                    padding: const EdgeInsets.only(left: 6, right: 2),
                    child: Tooltip(
                      message: '已预解析播放地址',
                      child: Row(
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
                    ),
                  ),
                IconButton(
                  icon: Icon(Icons.close_rounded,
                      size: 14, color: _hover ? p.textPrimary : p.textMuted),
                  onPressed: widget.onRemove,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarItem extends StatefulWidget {
  const _SidebarItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SidebarItem> createState() => _SidebarItemState();
}

class _SidebarItemState extends State<_SidebarItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final bgColor = widget.selected
        ? p.accent.withValues(
            alpha: _hover
                ? (p.isDark ? 0.22 : 0.16)
                : (p.isDark ? 0.15 : 0.11),
          )
        : (_hover
            ? (p.isDark
                ? Colors.white.withValues(alpha: 0.06)
                : Colors.black.withValues(alpha: 0.05))
            : Colors.transparent);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              color: bgColor,
            ),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 3,
                  height: widget.selected ? 16 : 0,
                  margin: const EdgeInsets.only(right: 9),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(2),
                    color: p.accent,
                  ),
                ),
                Icon(
                  widget.icon,
                  size: 18,
                  color: widget.selected
                      ? p.accent
                      : (_hover ? p.textPrimary : p.textSecondary),
                ),
                const SizedBox(width: 10),
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight:
                        widget.selected ? FontWeight.w600 : FontWeight.w500,
                    color: (widget.selected || _hover)
                        ? p.textPrimary
                        : p.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
