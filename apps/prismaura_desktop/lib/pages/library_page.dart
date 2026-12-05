import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/artwork_image.dart';
import '../widgets/prism_ui.dart';
import '../widgets/track_tile.dart';
import 'mv_player_page.dart';

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  int _tab = 0;
  String? _selectedPlaylistId;

  Future<void> _showCreatePlaylistDialog() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建本机歌单'),
        content: SizedBox(
          width: 360,
          child: PrismTextField(controller: ctrl, hintText: '输入歌单名称'),
        ),
        actions: [
          PrismButton(
              label: '取消', compact: true, onPressed: () => Navigator.pop(ctx)),
          PrismButton(
              label: '创建',
              primary: true,
              compact: true,
              onPressed: () => Navigator.pop(ctx, ctrl.text)),
        ],
      ),
    );
    if (name != null && name.trim().isNotEmpty) {
      ref.read(libraryProvider.notifier).createPlaylist(name.trim());
    }
  }

  Future<void> _showImportUrlDialog() async {
    final urlCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('链接导入歌单 / 单曲'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PrismTextField(
                  controller: urlCtrl, hintText: '粘贴分享链接或歌单 ID'),
              const SizedBox(height: 10),
              PrismTextField(
                  controller: nameCtrl, hintText: '自定义歌单名称（可选）'),
            ],
          ),
        ),
        actions: [
          PrismButton(
              label: '取消',
              compact: true,
              onPressed: () => Navigator.pop(ctx, false)),
          PrismButton(
              label: '开始导入',
              primary: true,
              compact: true,
              onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (confirmed != true || urlCtrl.text.trim().isEmpty) return;

    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('正在后台解析导入，请稍候…')));
    try {
      final pl = await ref.read(libraryProvider.notifier).importPlaylistFromUrl(
            ref.read(pluginsProvider).enabledPlugins,
            urlCtrl.text,
            customTitle: nameCtrl.text,
          );
      if (!mounted) return;
      if (pl == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('没有音源能解析该链接')));
      } else {
        setState(() {
          _tab = 1;
          _selectedPlaylistId = pl.id;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已导入「${pl.title}」（${pl.tracks.length} 首）')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('导入失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final library = ref.watch(libraryProvider);

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('我的曲库',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary)),
              const SizedBox(width: 20),
              PrismPillTabs(
                tabs: [
                  '我喜欢 (${library.favorites.length})',
                  '本机歌单 (${library.playlists.length})',
                  '最近播放 (${library.history.length})',
                ],
                selectedIndex: _tab,
                onChanged: (idx) => setState(() => _tab = idx),
              ),
              const Spacer(),
              PrismButton(
                icon: Icons.link_rounded,
                label: '链接导入',
                compact: true,
                onPressed: _showImportUrlDialog,
              ),
              const SizedBox(width: 8),
              PrismButton(
                icon: Icons.add_rounded,
                label: '新建歌单',
                primary: true,
                compact: true,
                onPressed: _showCreatePlaylistDialog,
              ),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: switch (_tab) {
              0 => _buildTrackList(library.favorites,
                  emptyText: '还没有收藏喜欢的歌曲', p: p),
              1 => _buildPlaylistsView(library.playlists, p),
              _ => _buildTrackList(library.history,
                  emptyText: '暂无播放历史', p: p),
            },
          ),
        ],
      ),
    );
  }

  Widget _buildTrackList(
    List<MusicItem> tracks, {
    required String emptyText,
    required PrismPalette p,
  }) {
    if (tracks.isEmpty) {
      return Center(
          child: Text(emptyText, style: TextStyle(color: p.textMuted)));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: PrismButton(
            icon: Icons.play_arrow_rounded,
            label: '播放全部 (${tracks.length})',
            primary: true,
            onPressed: () => ref
                .read(playbackProvider.notifier)
                .playQueue(tracks, startIndex: 0),
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: tracks.length,
            itemBuilder: (context, i) => TrackTile(
              track: tracks[i],
              index: i,
              onTap: () => ref
                  .read(playbackProvider.notifier)
                  .playQueue(tracks, startIndex: i),
              onPlayMv: () => Navigator.of(context).push(
                MaterialPageRoute(
                    builder: (_) => MvPlayerPage(track: tracks[i])),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPlaylistsView(List<LocalPlaylist> playlists, PrismPalette p) {
    if (playlists.isEmpty) {
      return Center(
        child: Text('还没有本机歌单，点击右上角创建或链接导入',
            style: TextStyle(color: p.textMuted)),
      );
    }
    final active = playlists
            .where((pl) => pl.id == _selectedPlaylistId)
            .firstOrNull ??
        playlists.first;

    return Row(
      children: [
        SizedBox(
          width: 240,
          child: ListView.builder(
            itemCount: playlists.length,
            itemBuilder: (context, i) => _LocalPlaylistRow(
              playlist: playlists[i],
              selected: playlists[i].id == active.id,
              onTap: () => setState(() => _selectedPlaylistId = playlists[i].id),
              onDelete: () => ref
                  .read(libraryProvider.notifier)
                  .deletePlaylist(playlists[i].id),
            ),
          ),
        ),
        const SizedBox(width: 20),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(active.title,
                      style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary)),
                  const SizedBox(width: 16),
                  PrismButton(
                    icon: Icons.play_arrow_rounded,
                    label: '播放全部 (${active.tracks.length})',
                    primary: true,
                    compact: true,
                    onPressed: active.tracks.isEmpty
                        ? null
                        : () => ref
                            .read(playbackProvider.notifier)
                            .playQueue(active.tracks, startIndex: 0),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: active.tracks.isEmpty
                    ? Center(
                        child: Text('歌单为空',
                            style: TextStyle(color: p.textMuted)))
                    : ListView.builder(
                        itemCount: active.tracks.length,
                        itemBuilder: (context, i) => TrackTile(
                          track: active.tracks[i],
                          index: i,
                          onTap: () => ref
                              .read(playbackProvider.notifier)
                              .playQueue(active.tracks, startIndex: i),
                          trailingExtra: IconButton(
                            icon: Icon(Icons.remove_circle_outline,
                                size: 17, color: p.textMuted),
                            tooltip: '从歌单移除',
                            onPressed: () => ref
                                .read(libraryProvider.notifier)
                                .removeTrackFromPlaylist(
                                  active.id,
                                  active.tracks[i].key,
                                ),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _LocalPlaylistRow extends StatefulWidget {
  const _LocalPlaylistRow({
    required this.playlist,
    required this.selected,
    required this.onTap,
    required this.onDelete,
  });

  final LocalPlaylist playlist;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  State<_LocalPlaylistRow> createState() => _LocalPlaylistRowState();
}

class _LocalPlaylistRowState extends State<_LocalPlaylistRow> {
  bool _hover = false;

  @override
  void didUpdateWidget(covariant _LocalPlaylistRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playlist.id != widget.playlist.id && _hover) _hover = false;
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final bg = widget.selected
        ? p.accent.withValues(alpha: _hover ? 0.20 : 0.14)
        : (_hover
            ? (p.isDark
                ? Colors.white.withValues(alpha: 0.06)
                : Colors.black.withValues(alpha: 0.05))
            : p.surface);

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: bg,
              border: Border.all(
                color: widget.selected
                    ? p.accent.withValues(alpha: 0.5)
                    : (_hover ? p.borderHover : p.border),
              ),
            ),
            child: Row(
              children: [
                ArtworkImage(url: widget.playlist.artwork, size: 38, radius: 6),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.playlist.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                      Text(
                        '${widget.playlist.tracks.length} 首',
                        style: TextStyle(fontSize: 11.5, color: p.textMuted),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.delete_outline_rounded,
                      size: 16, color: _hover ? p.textPrimary : p.textMuted),
                  onPressed: widget.onDelete,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
