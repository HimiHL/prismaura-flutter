import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import 'artwork_image.dart';
import 'prism_ui.dart';

class TrackTile extends ConsumerStatefulWidget {
  const TrackTile({
    super.key,
    required this.track,
    this.index,
    required this.onTap,
    this.onPlayMv,
    this.trailingExtra,
  });

  final MusicItem track;
  final int? index;
  final VoidCallback onTap;
  final VoidCallback? onPlayMv;
  final Widget? trailingExtra;

  @override
  ConsumerState<TrackTile> createState() => _TrackTileState();
}

class _TrackTileState extends ConsumerState<TrackTile> {
  bool _hover = false;

  @override
  void didUpdateWidget(covariant TrackTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track.key != widget.track.key && _hover) {
      _hover = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Fine-grained Riverpod select: ZERO rebuilds on playback position ticks!
    final isCurrent = ref.watch(
      playbackProvider.select((s) => s.currentTrack?.key == widget.track.key),
    );
    final isFav = ref.watch(
      libraryProvider.select((s) => s.isFavorite(widget.track.key)),
    );
    final p = PrismPalette.of(context);

    final bgColor = isCurrent
        ? p.accent.withValues(
            alpha: _hover
                ? (p.isDark ? 0.21 : 0.16)
                : (p.isDark ? 0.14 : 0.10),
          )
        : (_hover
            ? (p.isDark
                ? Colors.white.withValues(alpha: 0.06)
                : Colors.black.withValues(alpha: 0.05))
            : Colors.transparent);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: bgColor,
            ),
            child: Row(
            children: [
              if (widget.index != null)
                SizedBox(
                  width: 30,
                  child: isCurrent
                      ? Icon(Icons.equalizer_rounded, size: 17, color: p.accent)
                      : (_hover
                          ? Icon(Icons.play_arrow_rounded,
                              size: 17, color: p.textPrimary)
                          : Text(
                              '${widget.index! + 1}',
                              style: TextStyle(
                                color: p.textMuted,
                                fontSize: 12.5,
                              ),
                            )),
                ),
              ArtworkImage(url: widget.track.artwork, size: 42, radius: 7),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            widget.track.title,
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
                        if (widget.track.vip) ...[
                          const SizedBox(width: 6),
                          _badge('VIP', const Color(0xFFF59E0B)),
                        ],
                        if (widget.track.hasMv) ...[
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: widget.onPlayMv,
                            child: _badge('MV', p.accent),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [widget.track.artist, widget.track.album]
                          .where((e) => e.trim().isNotEmpty)
                          .join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: p.textMuted),
                    ),
                  ],
                ),
              ),
              if (widget.track.duration != null) ...[
                const SizedBox(width: 12),
                Text(
                  _formatDuration(widget.track.duration!),
                  style: TextStyle(fontSize: 12, color: p.textMuted),
                ),
              ],
              const SizedBox(width: 6),
              IconButton(
                tooltip: isFav ? '取消喜欢' : '喜欢',
                icon: Icon(
                  isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  size: 17,
                  color: isFav
                      ? const Color(0xFFFB7185)
                      : (_hover ? p.textSecondary : p.textMuted),
                ),
                onPressed: () =>
                    ref.read(libraryProvider.notifier).toggleFavorite(widget.track),
              ),
              PrismMenuButton<String>(
                tooltip: '更多操作',
                menuWidth: 196,
                entriesBuilder: () {
                  final playlists = ref.read(libraryProvider).playlists;
                  return [
                    const PrismMenuEntry.item(
                      value: 'next',
                      label: '下一首播放',
                      icon: Icons.queue_play_next_rounded,
                    ),
                    if (playlists.isNotEmpty) const PrismMenuEntry.divider(),
                    for (final pl in playlists)
                      PrismMenuEntry.item(
                        value: 'pl:${pl.id}',
                        label: '加入「${pl.title}」',
                        icon: Icons.playlist_add_rounded,
                      ),
                  ];
                },
                onSelected: (action) {
                  if (action == 'next') {
                    ref.read(playbackProvider.notifier).addNext(widget.track);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                          content: Text('已添加到下一首播放：${widget.track.title}')),
                    );
                  } else if (action.startsWith('pl:')) {
                    final plId = action.substring(3);
                    ref
                        .read(libraryProvider.notifier)
                        .addTrackToPlaylist(plId, widget.track);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已添加到歌单')),
                    );
                  }
                },
                child: SizedBox(
                  width: 32,
                  height: 32,
                  child: Center(
                    child: Icon(
                      Icons.more_horiz_rounded,
                      size: 17,
                      color: _hover ? p.textPrimary : p.textMuted,
                    ),
                  ),
                ),
              ),
              if (widget.trailingExtra != null) widget.trailingExtra!,
            ],
          ),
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
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      );

  String _formatDuration(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}
