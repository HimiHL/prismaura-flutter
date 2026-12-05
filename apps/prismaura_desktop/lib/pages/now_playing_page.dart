import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/artwork_image.dart';
import '../widgets/prism_ui.dart';
import '../widgets/word_lyric_view.dart';
import 'mv_player_page.dart';

class NowPlayingPage extends ConsumerWidget {
  const NowPlayingPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Watch ONLY non-ticking fields so backdrop, cover, and chrome NEVER rebuild at 10Hz!
    final track = ref.watch(playbackProvider.select((s) => s.currentTrack));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final order = ref.watch(playbackProvider.select((s) => s.order));
    final activeQuality =
        ref.watch(playbackProvider.select((s) => s.activeQuality));
    final lyricOffsetMs =
        ref.watch(playbackProvider.select((s) => s.lyricOffsetMs));
    final preferredQuality =
        ref.watch(settingsProvider.select((s) => s.preferredQuality));
    final p = PrismPalette.of(context);

    if (track == null) {
      return Scaffold(
        backgroundColor: p.bg,
        body: Column(
          children: [
            PrismWindowTitleBar(
              leading: IconButton(
                icon: Icon(Icons.keyboard_arrow_down_rounded,
                    color: p.textPrimary),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
            const Expanded(child: Center(child: Text('当前没有正在播放的曲目'))),
          ],
        ),
      );
    }

    final isFav =
        ref.watch(libraryProvider.select((s) => s.isFavorite(track.key)));
    final plugin =
        ref.watch(pluginsProvider.select((s) => s.byId(track.pluginId)));
    final availableQualities = track.qualities.isNotEmpty
        ? QualityRanks.sortQualities(track.qualities)
        : QualityRanks.sortQualities(
            plugin?.meta.supportedQualities ?? QualityRanks.defaultQualities,
          );

    return Scaffold(
      backgroundColor: p.bg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Blurred album artwork backdrop (downsampled & static: ZERO 10Hz rebuilds!)
          if (track.artwork != null && track.artwork!.startsWith('http'))
            RepaintBoundary(
              child: Opacity(
                opacity: p.isDark ? 0.24 : 0.14,
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                  child: Image.network(
                    track.artwork!,
                    cacheWidth: 160,
                    gaplessPlayback: true,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          Container(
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
          Column(
            children: [
              PrismWindowTitleBar(
                leading: Padding(
                  padding: const EdgeInsets.only(left: 12),
                  child: IconButton(
                    icon: Icon(Icons.keyboard_arrow_down_rounded,
                        size: 26, color: p.textPrimary),
                    tooltip: '收起',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      flex: 5,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(36),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(20),
                                  boxShadow: [
                                    BoxShadow(
                                      color:
                                          Colors.black.withValues(alpha: 0.45),
                                      blurRadius: 48,
                                      offset: const Offset(0, 20),
                                    ),
                                  ],
                                ),
                                child: ArtworkImage(
                                  url: track.artwork,
                                  size: 320,
                                  radius: 20,
                                ),
                              ),
                              const SizedBox(height: 24),
                              Text(
                                track.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: p.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                [track.artist, track.album]
                                    .where((e) => e.isNotEmpty)
                                    .join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13.5, color: p.textSecondary),
                              ),
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                alignment: WrapAlignment.center,
                                children: [
                                  if (track.hasMv &&
                                      plugin?.meta.capabilities.mvSource ==
                                          true)
                                    PrismButton(
                                      icon: Icons.ondemand_video_rounded,
                                      label: 'MV',
                                      compact: true,
                                      onPressed: () =>
                                          Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) =>
                                              MvPlayerPage(track: track),
                                        ),
                                      ),
                                    ),
                                  PrismMenuButton<String>(
                                    tooltip: '切换音质',
                                    menuWidth: 168,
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
                                          horizontal: 12, vertical: 7),
                                      decoration: BoxDecoration(
                                        color: p.surface,
                                        borderRadius: BorderRadius.circular(9),
                                      ),
                                      child: Text(
                                        QualityRanks.formatLabel(
                                          activeQuality ?? preferredQuality,
                                        ),
                                        style: TextStyle(
                                            fontSize: 12, color: p.textPrimary),
                                      ),
                                    ),
                                  ),
                                  PrismButton(
                                    label: lyricOffsetMs == 0
                                        ? '词轴 0.0s'
                                        : '词轴 ${(lyricOffsetMs / 1000).toStringAsFixed(1)}s',
                                    compact: true,
                                    onPressed: () => ref
                                        .read(playbackProvider.notifier)
                                        .resetLyricOffset(),
                                  ),
                                  PrismButton(
                                    label: '-0.5s',
                                    compact: true,
                                    onPressed: () => ref
                                        .read(playbackProvider.notifier)
                                        .adjustLyricOffset(-500),
                                  ),
                                  PrismButton(
                                    label: '+0.5s',
                                    compact: true,
                                    onPressed: () => ref
                                        .read(playbackProvider.notifier)
                                        .adjustLyricOffset(500),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // Isolated Consumer: ONLY lyrics rebuild on position ticks
                    Expanded(
                      flex: 6,
                      child: Consumer(
                        builder: (context, lyricRef, _) {
                          final posMs = lyricRef.watch(
                            playbackProvider
                                .select((s) => s.position.inMilliseconds),
                          );
                          final lyrics = lyricRef.watch(
                              playbackProvider.select((s) => s.lyrics));
                          final loading = lyricRef.watch(
                              playbackProvider.select((s) => s.lyricsLoading));
                          return WordLyricView(
                            lines: lyrics,
                            positionMs: posMs,
                            offsetMs: lyricOffsetMs,
                            loading: loading,
                            isPlaying: isPlaying,
                            onSeek: (d) => lyricRef
                                .read(playbackProvider.notifier)
                                .seekAndPlay(d),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              // Bottom transport bar
              Padding(
                padding: const EdgeInsets.fromLTRB(48, 4, 48, 28),
                child: Column(
                  children: [
                    // Isolated Consumer: ONLY slider rebuilds on position ticks
                    Consumer(
                      builder: (context, seekRef, _) {
                        final pos = seekRef.watch(
                            playbackProvider.select((s) => s.position));
                        final buf = seekRef.watch(
                            playbackProvider.select((s) => s.buffered));
                        final dur = seekRef.watch(
                            playbackProvider.select((s) => s.duration));
                        final loading = seekRef.watch(
                            playbackProvider.select((s) => s.isBuffering));
                        final effectiveDur = dur > Duration.zero
                            ? dur
                            : (track.duration ?? Duration.zero);
                        return PrismSeekSlider(
                          position: pos,
                          buffered: buf,
                          duration: effectiveDur,
                          isLoading: loading,
                          trackHeight: 3,
                          thumbRadius: 5.5,
                          showTimestamps: true,
                          onSeek: (d) =>
                              seekRef.read(playbackProvider.notifier).seek(d),
                        );
                      },
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          icon: Icon(
                            isFav
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            color: isFav
                                ? const Color(0xFFFB7185)
                                : p.textSecondary,
                          ),
                          onPressed: () => ref
                              .read(libraryProvider.notifier)
                              .toggleFavorite(track),
                        ),
                        const SizedBox(width: 20),
                        IconButton(
                          icon: Icon(Icons.skip_previous_rounded,
                              size: 30, color: p.textPrimary),
                          onPressed: () =>
                              ref.read(playbackProvider.notifier).previous(),
                        ),
                        const SizedBox(width: 14),
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => ref
                                .read(playbackProvider.notifier)
                                .togglePlayPause(),
                            child: Container(
                              width: 54,
                              height: 54,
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
                                size: 30,
                                color: p.playBtnFg,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        IconButton(
                          icon: Icon(Icons.skip_next_rounded,
                              size: 30, color: p.textPrimary),
                          onPressed: () =>
                              ref.read(playbackProvider.notifier).next(),
                        ),
                        const SizedBox(width: 20),
                        IconButton(
                          icon: Icon(
                            switch (order) {
                              PlaybackOrder.sequential => Icons.repeat_rounded,
                              PlaybackOrder.repeatOne =>
                                Icons.repeat_one_rounded,
                              PlaybackOrder.shuffle => Icons.shuffle_rounded,
                            },
                            color: p.textSecondary,
                          ),
                          onPressed: () =>
                              ref.read(playbackProvider.notifier).cycleOrder(),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
