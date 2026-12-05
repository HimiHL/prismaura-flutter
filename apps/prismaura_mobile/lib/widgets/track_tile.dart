import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import 'artwork_image.dart';
import 'prism_ui.dart';

class TrackTile extends ConsumerWidget {
  const TrackTile({
    super.key,
    required this.track,
    this.index,
    required this.onTap,
    this.onPlayMv,
    this.onRemove,
  });

  final MusicItem track;
  final int? index;
  final VoidCallback onTap;
  final VoidCallback? onPlayMv;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isCurrent = ref.watch(
      playbackProvider.select((s) => s.currentTrack?.key == track.key),
    );
    final isFav = ref.watch(
      libraryProvider.select((s) => s.isFavorite(track.key)),
    );
    final p = PrismPalette.of(context);
    final bgColor = isCurrent
        ? p.accent.withValues(alpha: p.isDark ? 0.14 : 0.10)
        : const Color(0x00000000);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: bgColor,
          ),
          child: Row(
            children: [
              if (index != null)
                SizedBox(
                  width: 28,
                  child: isCurrent
                      ? Icon(CupertinoIcons.waveform, size: 16, color: p.accent)
                      : Text(
                          '${index! + 1}',
                          style: TextStyle(color: p.textMuted, fontSize: 12.5),
                        ),
                ),
              ArtworkImage(url: track.artwork, size: 42, radius: 7),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight:
                                  isCurrent ? FontWeight.w600 : FontWeight.w500,
                              color: isCurrent ? p.accent : p.textPrimary,
                            ),
                          ),
                        ),
                        if (track.vip) ...[
                          const SizedBox(width: 6),
                          _badge('VIP', const Color(0xFFF59E0B)),
                        ],
                        if (track.hasMv) ...[
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: onPlayMv,
                            child: _badge('MV', p.accent),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [track.artist, track.album]
                          .where((e) => e.trim().isNotEmpty)
                          .join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: p.textMuted),
                    ),
                  ],
                ),
              ),
              if (track.duration != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8, right: 4),
                  child: Text(
                    _formatDuration(track.duration!),
                    style: TextStyle(fontSize: 12, color: p.textMuted),
                  ),
                ),
              PrismIconButton(
                icon: isFav ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                size: 16,
                color: isFav ? const Color(0xFFFB7185) : p.textMuted,
                onPressed: () =>
                    ref.read(libraryProvider.notifier).toggleFavorite(track),
              ),
              PrismMenuButton<String>(
                menuWidth: 196,
                entriesBuilder: () {
                  final playlists = ref.read(libraryProvider).playlists;
                  return [
                    const PrismMenuEntry.item(value: 'next', label: '下一首播放'),
                    if (playlists.isNotEmpty) const PrismMenuEntry.divider(),
                    for (final pl in playlists)
                      PrismMenuEntry.item(
                        value: 'pl:${pl.id}',
                        label: '加入「${pl.title}」',
                      ),
                  ];
                },
                onSelected: (action) {
                  if (action == 'next') {
                    ref.read(playbackProvider.notifier).addNext(track);
                    showPrismNotice(context, '已添加到下一首播放：${track.title}');
                  } else if (action.startsWith('pl:')) {
                    ref
                        .read(libraryProvider.notifier)
                        .addTrackToPlaylist(action.substring(3), track);
                    showPrismNotice(context, '已添加到歌单');
                  }
                },
                child: SizedBox(
                  width: 32,
                  height: 32,
                  child: Icon(
                    CupertinoIcons.ellipsis,
                    size: 16,
                    color: p.textMuted,
                  ),
                ),
              ),
              if (onRemove != null)
                PrismIconButton(
                  icon: CupertinoIcons.minus_circle,
                  size: 16,
                  color: p.textMuted,
                  onPressed: onRemove,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badge(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          color: color.withValues(alpha: 0.14),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Text(
          text,
          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: color),
        ),
      );

  String _formatDuration(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}
