import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../shell/mobile_shell.dart' show showMobileQueueModal;
import '../state/app_providers.dart';
import '../state/sleep_timer_provider.dart';
import '../theme/aurora_themes.dart';
import '../widgets/artwork_image.dart';
import '../widgets/prism_ui.dart';
import '../widgets/sleep_timer_sheet.dart';
import '../widgets/word_lyric_view.dart';
import 'mv_player_page.dart';

class NowPlayingPage extends ConsumerWidget {
  const NowPlayingPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(playbackProvider.select((s) => s.currentTrack));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final order = ref.watch(playbackProvider.select((s) => s.order));
    final activeQuality = ref.watch(playbackProvider.select((s) => s.activeQuality));
    final lyricOffsetMs = ref.watch(playbackProvider.select((s) => s.lyricOffsetMs));
    final preferredQuality = ref.watch(settingsProvider.select((s) => s.preferredQuality));
    final p = PrismPalette.of(context);

    if (track == null) {
      return ColoredBox(
        color: p.bg,
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: PrismIconButton(
                    icon: CupertinoIcons.chevron_down,
                    size: 22,
                    color: p.textPrimary,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
              Expanded(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(CupertinoIcons.music_note_2,
                          size: 40, color: p.textMuted.withValues(alpha: 0.5)),
                      const SizedBox(height: 12),
                      Text('当前没有正在播放的曲目',
                          style: TextStyle(fontSize: 15, color: p.textMuted)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final isFav = ref.watch(libraryProvider.select((s) => s.isFavorite(track.key)));
    final plugin = ref.watch(pluginsProvider.select((s) => s.byId(track.pluginId)));
    final available = track.qualities.isNotEmpty
        ? QualityRanks.sortQualities(track.qualities)
        : QualityRanks.sortQualities(
            plugin?.meta.supportedQualities ?? QualityRanks.defaultQualities,
          );
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 720;
    final artSize = wide ? 280.0 : (size.height < 760 ? 188.0 : 216.0);

    final art = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF000000)
                      .withValues(alpha: p.isDark ? 0.42 : 0.14),
                  blurRadius: 28,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: ArtworkImage(url: track.artwork, size: artSize, radius: 18),
          ),
          const SizedBox(height: 18),
          Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
              color: p.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            [track.artist, track.album].where((e) => e.isNotEmpty).join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, color: p.textSecondary),
          ),
        ],
      ),
    );

    final lyrics = Expanded(
      child: Consumer(
        builder: (context, lyricRef, _) {
          final posMs =
              lyricRef.watch(playbackProvider.select((s) => s.position.inMilliseconds));
          final lines = lyricRef.watch(playbackProvider.select((s) => s.lyrics));
          final loading = lyricRef.watch(playbackProvider.select((s) => s.lyricsLoading));
          return WordLyricView(
            lines: lines,
            positionMs: posMs,
            offsetMs: lyricOffsetMs,
            loading: loading,
            isPlaying: isPlaying,
            onSeek: (d) => lyricRef.read(playbackProvider.notifier).seekAndPlay(d),
          );
        },
      ),
    );

    final artUrl = cleanArtworkUrl(track.artwork);
    return ColoredBox(
      color: p.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (artUrl.startsWith('http'))
            Opacity(
              opacity: p.isDark ? 0.24 : 0.14,
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                child: CachedArtworkBackdrop(url: artUrl),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.5, -0.3),
                radius: 1.4,
                colors: [
                  p.accent.withValues(alpha: p.isDark ? 0.18 : 0.10),
                  p.bg.withValues(alpha: 0.78),
                  p.bg,
                ],
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                // Top navigation header with centered grabber pill
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: Row(
                    children: [
                      PrismIconButton(
                        icon: CupertinoIcons.chevron_down,
                        size: 22,
                        color: p.textPrimary,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      Expanded(
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 4,
                            decoration: BoxDecoration(
                              color: p.textMuted.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 32),
                    ],
                  ),
                ),
                Expanded(
                  child: wide
                      ? Row(
                          children: [
                            Expanded(child: Center(child: art)),
                            lyrics,
                          ],
                        )
                      : Column(
                          children: [
                            const SizedBox(height: 4),
                            art,
                            const SizedBox(height: 10),
                            lyrics,
                          ],
                        ),
                ),
                // Bottom control cluster: slider -> primary transport -> utility pills
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
                  child: Column(
                    children: [
                      Consumer(
                        builder: (context, seekRef, _) {
                          final pos = seekRef.watch(playbackProvider.select((s) => s.position));
                          final buf = seekRef.watch(playbackProvider.select((s) => s.buffered));
                          final dur = seekRef.watch(playbackProvider.select((s) => s.duration));
                          final loading =
                              seekRef.watch(playbackProvider.select((s) => s.isBuffering));
                          final effective = dur > Duration.zero
                              ? dur
                              : (track.duration ?? Duration.zero);
                          return PrismSeekSlider(
                            position: pos,
                            buffered: buf,
                            duration: effective,
                            isLoading: loading,
                            trackHeight: 3.5,
                            thumbRadius: 6,
                            showTimestamps: true,
                            onSeek: (d) => seekRef.read(playbackProvider.notifier).seek(d),
                          );
                        },
                      ),
                      const SizedBox(height: 16),
                      // Primary transport controls with generous, balanced thumb spacing
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 340),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            PrismIconButton(
                              icon: isFav ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                              size: 22,
                              color: isFav ? const Color(0xFFFB7185) : p.textSecondary,
                              onPressed: () =>
                                  ref.read(libraryProvider.notifier).toggleFavorite(track),
                            ),
                            PrismIconButton(
                              icon: CupertinoIcons.backward_fill,
                              size: 28,
                              color: p.textPrimary,
                              onPressed: () => ref.read(playbackProvider.notifier).previous(),
                            ),
                            GestureDetector(
                              onTap: () =>
                                  ref.read(playbackProvider.notifier).togglePlayPause(),
                              child: Container(
                                width: 62,
                                height: 62,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: p.playBtnBg,
                                  border: Border.all(color: p.border),
                                  boxShadow: [
                                    BoxShadow(
                                      color: p.accent.withValues(alpha: 0.14),
                                      blurRadius: 16,
                                      offset: const Offset(0, 6),
                                    ),
                                  ],
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  isPlaying
                                      ? CupertinoIcons.pause_fill
                                      : CupertinoIcons.play_fill,
                                  size: 28,
                                  color: p.playBtnFg,
                                ),
                              ),
                            ),
                            PrismIconButton(
                              icon: CupertinoIcons.forward_fill,
                              size: 28,
                              color: p.textPrimary,
                              onPressed: () => ref.read(playbackProvider.notifier).next(),
                            ),
                            PrismIconButton(
                              icon: switch (order) {
                                PlaybackOrder.sequential => CupertinoIcons.repeat,
                                PlaybackOrder.repeatOne => CupertinoIcons.repeat_1,
                                PlaybackOrder.shuffle => CupertinoIcons.shuffle,
                              },
                              size: 21,
                              color: order == PlaybackOrder.sequential
                                  ? p.textSecondary
                                  : p.accent,
                              onPressed: () => ref.read(playbackProvider.notifier).cycleOrder(),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),
                      // Secondary utility bar: MV, quality selector, and grouped lyric offset
                      Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          if (track.hasMv && plugin?.meta.capabilities.mvSource == true)
                            _UtilityPill(
                              label: 'MV',
                              onTap: () =>
                                  pushFullScreen(context, MvPlayerPage(track: track)),
                            ),
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => showMobileQueueModal(context),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: p.surface,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: p.border),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    CupertinoIcons.list_bullet,
                                    size: 13,
                                    color: p.textSecondary,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '队列',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: p.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Consumer(
                            builder: (context, radioRef, _) {
                              final radio = radioRef.watch(
                                playbackProvider.select(
                                  (s) => (s.isAuroraRadio, s.radioLoading),
                                ),
                              );
                              final isRadio = radio.$1;
                              final loading = radio.$2;
                              return GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: loading
                                    ? null
                                    : () => radioRef
                                        .read(playbackProvider.notifier)
                                        .toggleAuroraRadio(),
                                onLongPress: loading
                                    ? null
                                    : () => radioRef
                                        .read(playbackProvider.notifier)
                                        .refreshAuroraRadioUpcoming(),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isRadio
                                        ? p.accent.withValues(
                                            alpha: p.isDark ? 0.16 : 0.12,
                                          )
                                        : p.surface,
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: isRadio
                                          ? p.accent.withValues(alpha: 0.45)
                                          : p.border,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (loading)
                                        CupertinoActivityIndicator(
                                          radius: 6,
                                          color: p.accent,
                                        )
                                      else
                                        Icon(
                                          CupertinoIcons.dot_radiowaves_left_right,
                                          size: 13,
                                          color: isRadio
                                              ? p.accent
                                              : p.textSecondary,
                                        ),
                                      const SizedBox(width: 4),
                                      Text(
                                        isRadio ? '电台中' : '极光电台',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: isRadio
                                              ? p.accent
                                              : p.textPrimary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                          Consumer(
                            builder: (context, timerRef, _) {
                              final st = timerRef.watch(sleepTimerProvider);
                              return GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => showSleepTimerSheet(context),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: st.isActive
                                        ? p.accent.withValues(
                                            alpha: p.isDark ? 0.16 : 0.12,
                                          )
                                        : p.surface,
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: st.isActive
                                          ? p.accent.withValues(alpha: 0.45)
                                          : p.border,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        CupertinoIcons.timer,
                                        size: 13,
                                        color: st.isActive
                                            ? p.accent
                                            : p.textSecondary,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        st.isActive ? st.shortLabel : '定时',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: st.isActive
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                          color: st.isActive
                                              ? p.accent
                                              : p.textPrimary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                          PrismMenuButton<String>(
                            menuWidth: 168,
                            onSelected: (q) =>
                                ref.read(playbackProvider.notifier).switchQuality(q),
                            entriesBuilder: () {
                              final current = activeQuality ?? preferredQuality;
                              return [
                                for (final q in available)
                                  PrismMenuEntry.item(
                                    value: q,
                                    label: QualityRanks.formatLabel(q),
                                    selected: q == current,
                                  ),
                              ];
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 6),
                              decoration: BoxDecoration(
                                color: p.surface,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: p.border),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    QualityRanks.formatLabel(
                                        activeQuality ?? preferredQuality),
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: p.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Icon(CupertinoIcons.chevron_up_chevron_down,
                                      size: 11, color: p.textMuted),
                                ],
                              ),
                            ),
                          ),
                          // Grouped lyric offset stepper
                          Container(
                            decoration: BoxDecoration(
                              color: p.surface,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: p.border),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _StepperPart(
                                  label: '-0.5s',
                                  onTap: () => ref
                                      .read(playbackProvider.notifier)
                                      .adjustLyricOffset(-500),
                                ),
                                Container(width: 0.5, height: 14, color: p.border),
                                _StepperPart(
                                  label: lyricOffsetMs == 0
                                      ? '词轴 0.0s'
                                      : '词轴 ${(lyricOffsetMs / 1000).toStringAsFixed(1)}s',
                                  emphasis: lyricOffsetMs != 0,
                                  onTap: () => ref
                                      .read(playbackProvider.notifier)
                                      .resetLyricOffset(),
                                ),
                                Container(width: 0.5, height: 14, color: p.border),
                                _StepperPart(
                                  label: '+0.5s',
                                  onTap: () => ref
                                      .read(playbackProvider.notifier)
                                      .adjustLyricOffset(500),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _UtilityPill extends StatelessWidget {
  const _UtilityPill({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: p.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: p.textPrimary,
          ),
        ),
      ),
    );
  }
}

class _StepperPart extends StatelessWidget {
  const _StepperPart({
    required this.label,
    required this.onTap,
    this.emphasis = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool emphasis;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: emphasis ? FontWeight.w600 : FontWeight.w500,
            color: emphasis ? p.accent : p.textSecondary,
          ),
        ),
      ),
    );
  }
}
