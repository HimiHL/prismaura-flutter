import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/artwork_image.dart';
import '../widgets/prism_tabs.dart';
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
  final _pageCtrl = PageController();
  final _nameCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _titleCtrl = TextEditingController();

  @override
  void dispose() {
    _pageCtrl.dispose();
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _titleCtrl.dispose();
    super.dispose();
  }

  Future<void> _createPlaylist() async {
    _nameCtrl.clear();
    final name = await showPrismDialog<String>(
      context: context,
      title: '新建本机歌单',
      content: PrismTextField(controller: _nameCtrl, hintText: '输入歌单名称'),
      actions: [
        PrismButton(
          label: '取消',
          compact: true,
          onPressed: () => popPrism(context),
        ),
        PrismButton(
          label: '创建',
          primary: true,
          compact: true,
          onPressed: () => popPrism(context, _nameCtrl.text),
        ),
      ],
    );
    if (name != null && name.trim().isNotEmpty) {
      ref.read(libraryProvider.notifier).createPlaylist(name.trim());
    }
  }

  Future<void> _importUrl() async {
    _urlCtrl.clear();
    _titleCtrl.clear();
    final confirmed = await showPrismDialog<bool>(
      context: context,
      title: '链接导入歌单 / 单曲',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          PrismTextField(controller: _urlCtrl, hintText: '粘贴分享链接或歌单 ID'),
          const SizedBox(height: 10),
          PrismTextField(controller: _titleCtrl, hintText: '自定义歌单名称（可选）'),
        ],
      ),
      actions: [
        PrismButton(
          label: '取消',
          compact: true,
          onPressed: () => popPrism(context, false),
        ),
        PrismButton(
          label: '开始导入',
          primary: true,
          compact: true,
          onPressed: () => popPrism(context, true),
        ),
      ],
    );
    if (confirmed != true || _urlCtrl.text.trim().isEmpty || !mounted) return;
    showPrismNotice(context, '正在后台解析导入，请稍候…');
    try {
      final pl = await ref.read(libraryProvider.notifier).importPlaylistFromUrl(
            ref.read(pluginsProvider).enabledPlugins,
            _urlCtrl.text,
            customTitle: _titleCtrl.text,
          );
      if (!mounted) return;
      if (pl == null) {
        showPrismNotice(context, '没有音源能解析该链接');
      } else {
        setState(() {
          _tab = 1;
          _selectedPlaylistId = pl.id;
        });
        showPrismNotice(context, '已导入「${pl.title}」（${pl.tracks.length} 首）');
      }
    } catch (e) {
      if (mounted) showPrismNotice(context, '导入失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final library = ref.watch(libraryProvider);
    final bottom = PrismChrome.bottomOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('我的曲库',
                  style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                      color: p.textPrimary)),
              const Spacer(),
              PrismButton(
                label: '导入',
                icon: CupertinoIcons.link,
                compact: true,
                onPressed: _importUrl,
              ),
              const SizedBox(width: 8),
              PrismButton(
                label: '新建',
                icon: CupertinoIcons.plus,
                primary: true,
                compact: true,
                onPressed: _createPlaylist,
              ),
            ],
          ),
          const SizedBox(height: 8),
          PrismTabs(
            tabs: [
              '我喜欢 (${library.favorites.length})',
              '歌单 (${library.playlists.length})',
              '最近 (${library.history.length})',
            ],
            selectedIndex: _tab,
            onChanged: (idx) {
              setState(() => _tab = idx);
              if (_pageCtrl.hasClients) {
                _pageCtrl.animateToPage(
                  idx,
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                );
              }
            },
          ),
          const SizedBox(height: 12),
          Expanded(
            child: PageView(
              controller: _pageCtrl,
              onPageChanged: (idx) => setState(() => _tab = idx),
              children: [
                _trackList(
                  library.favorites,
                  CupertinoIcons.heart,
                  '还没有收藏喜欢的歌曲',
                  p,
                  bottom,
                ),
                _playlists(library.playlists, p, bottom),
                _trackList(
                  library.history,
                  CupertinoIcons.clock,
                  '暂无播放历史',
                  p,
                  bottom,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _trackList(
    List<MusicItem> tracks,
    IconData emptyIcon,
    String empty,
    PrismPalette p,
    double bottom,
  ) {
    if (tracks.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(emptyIcon,
                  size: 38, color: p.textMuted.withValues(alpha: 0.45)),
              const SizedBox(height: 12),
              Text(empty, style: TextStyle(fontSize: 14.5, color: p.textMuted)),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PrismButton(
          icon: CupertinoIcons.play_fill,
          label: '播放全部 (${tracks.length})',
          primary: true,
          compact: true,
          onPressed: () =>
              ref.read(playbackProvider.notifier).playQueue(tracks, startIndex: 0),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.only(bottom: bottom + 32),
            itemCount: tracks.length,
            itemBuilder: (context, i) => TrackTile(
              track: tracks[i],
              index: i,
              onTap: () => ref
                  .read(playbackProvider.notifier)
                  .playQueue(tracks, startIndex: i),
              onPlayMv: () => pushFullScreen(context, MvPlayerPage(track: tracks[i])),
            ),
          ),
        ),
      ],
    );
  }

  Widget _playlists(List<LocalPlaylist> playlists, PrismPalette p, double bottom) {
    if (playlists.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(CupertinoIcons.music_note_list,
                  size: 38, color: p.textMuted.withValues(alpha: 0.45)),
              const SizedBox(height: 12),
              Text('还没有本机歌单',
                  style: TextStyle(fontSize: 14.5, color: p.textMuted)),
              const SizedBox(height: 14),
              PrismButton(
                icon: CupertinoIcons.plus,
                label: '新建歌单',
                primary: true,
                compact: true,
                onPressed: _createPlaylist,
              ),
            ],
          ),
        ),
      );
    }
    final active =
        playlists.where((pl) => pl.id == _selectedPlaylistId).firstOrNull ??
            playlists.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 72,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: playlists.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, i) {
              final pl = playlists[i];
              final selected = pl.id == active.id;
              return GestureDetector(
                onTap: () => setState(() => _selectedPlaylistId = pl.id),
                child: Container(
                  width: 180,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: selected ? p.accent.withValues(alpha: 0.14) : p.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: selected ? p.accent.withValues(alpha: 0.5) : p.border,
                    ),
                  ),
                  child: Row(
                    children: [
                      ArtworkImage(url: pl.artwork, size: 44, radius: 6),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(pl.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: p.textPrimary)),
                            Text('${pl.tracks.length} 首',
                                style: TextStyle(fontSize: 11.5, color: p.textMuted)),
                          ],
                        ),
                      ),
                      PrismIconButton(
                        icon: CupertinoIcons.trash,
                        size: 15,
                        color: p.textMuted,
                        onPressed: () =>
                            ref.read(libraryProvider.notifier).deletePlaylist(pl.id),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(active.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w700, color: p.textPrimary)),
            ),
            PrismButton(
              icon: CupertinoIcons.play_fill,
              label: '播放',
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
        const SizedBox(height: 8),
        Expanded(
          child: active.tracks.isEmpty
              ? Padding(
                  padding: EdgeInsets.only(bottom: bottom),
                  child: Center(child: Text('歌单为空', style: TextStyle(color: p.textMuted))),
                )
              : ListView.builder(
                  padding: EdgeInsets.only(bottom: bottom + 32),
                  itemCount: active.tracks.length,
                  itemBuilder: (context, i) => TrackTile(
                    track: active.tracks[i],
                    index: i,
                    onTap: () => ref
                        .read(playbackProvider.notifier)
                        .playQueue(active.tracks, startIndex: i),
                    onRemove: () => ref
                        .read(libraryProvider.notifier)
                        .removeTrackFromPlaylist(active.id, active.tracks[i].key),
                  ),
                ),
        ),
      ],
    );
  }
}
