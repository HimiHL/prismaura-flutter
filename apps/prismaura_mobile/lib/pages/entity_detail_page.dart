import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../theme/aurora_themes.dart';
import '../state/app_providers.dart';
import '../widgets/artwork_image.dart';
import '../widgets/media_card.dart';
import '../widgets/prism_ui.dart';
import '../widgets/track_tile.dart';
import 'mv_player_page.dart';

enum EntityDetailKind { playlist, album, topList, artist }

class EntityDetailPage extends ConsumerStatefulWidget {
  const EntityDetailPage({
    super.key,
    required this.plugin,
    required this.entity,
    required this.kind,
  });

  final InstalledPlugin plugin;
  final RemoteEntity entity;
  final EntityDetailKind kind;

  @override
  ConsumerState<EntityDetailPage> createState() => _EntityDetailPageState();
}

class _EntityDetailPageState extends ConsumerState<EntityDetailPage> {
  late RemoteEntity _entity;
  final List<MusicItem> _tracks = [];
  final List<RemoteEntity> _artistAlbums = [];
  int _page = 1;
  bool _isEnd = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _entity = widget.entity;
    _loadNextPage();
    if (widget.kind == EntityDetailKind.artist) _loadArtistAlbums();
  }

  Future<void> _loadNextPage() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final manager = ref.read(pluginManagerProvider);
      if (widget.kind == EntityDetailKind.artist) {
        final res = await manager.getArtistWorks(
          widget.plugin,
          _entity,
          type: 'music',
          page: _page,
        );
        if (!mounted) return;
        setState(() {
          _tracks.addAll(res.data.whereType<MusicItem>());
          _isEnd = res.isEnd;
          _page = res.nextPage ?? (_page + 1);
          _loading = false;
        });
      } else {
        final DetailPageResult res = switch (widget.kind) {
          EntityDetailKind.playlist =>
            await manager.getPlaylistInfo(widget.plugin, _entity, page: _page),
          EntityDetailKind.album =>
            await manager.getAlbumInfo(widget.plugin, _entity, page: _page),
          EntityDetailKind.topList =>
            await manager.getTopListDetail(widget.plugin, _entity, page: _page),
          EntityDetailKind.artist =>
            const DetailPageResult(tracks: [], isEnd: true),
        };
        if (!mounted) return;
        setState(() {
          if (res.entity != null) _entity = res.entity!;
          _tracks.addAll(res.tracks);
          _isEnd = res.isEnd;
          _page = res.nextPage ?? (_page + 1);
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _loadArtistAlbums() async {
    try {
      final res = await ref.read(pluginManagerProvider).getArtistWorks(
            widget.plugin,
            _entity,
            type: 'album',
            page: 1,
          );
      if (!mounted) return;
      setState(() {
        _artistAlbums
          ..clear()
          ..addAll(res.data.whereType<RemoteEntity>());
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final bottom = PrismChrome.bottomOf(context);
    final radius = widget.kind == EntityDetailKind.artist ? 94.0 : 18.0;
    return ColoredBox(
      color: p.isFrosted ? const Color(0x00000000) : p.bg,
      child: Column(
        children: [
          SafeArea(
            bottom: false,
            child: SizedBox(
              height: 44,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    PrismIconButton(
                      icon: CupertinoIcons.back,
                      size: 20,
                      color: p.textPrimary,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    Expanded(
                      child: Text(
                        _entity.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 32),
                  ],
                ),
              ),
            ),
          ),
          Container(height: 0.5, color: p.border),
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 40 + bottom),
              children: [
                Center(
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(radius),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF000000)
                              .withValues(alpha: p.isDark ? 0.36 : 0.12),
                          blurRadius: 24,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                    child: ArtworkImage(
                        url: _entity.artwork, size: 188, radius: radius),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  _entity.title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  [
                    widget.plugin.platform,
                    if (_entity.artist != null) _entity.artist!,
                    if (_entity.date != null) _entity.date!,
                  ].join(' · '),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: p.textSecondary),
                ),
                if (_entity.description != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _entity.description!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 13, height: 1.45, color: p.textMuted),
                  ),
                ],
                const SizedBox(height: 18),
                Center(
                  child: PrismButton(
                    icon: CupertinoIcons.play_fill,
                    label: '播放全部 (${_tracks.length})',
                    primary: true,
                    onPressed: _tracks.isEmpty
                        ? null
                        : () => ref
                            .read(playbackProvider.notifier)
                            .playQueue(_tracks, startIndex: 0),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 14),
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: p.border),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            CupertinoIcons.exclamationmark_circle,
                            size: 20,
                            color: p.accent,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              prismErrorText(_error),
                              style: TextStyle(
                                  fontSize: 13.5, color: p.textSecondary),
                            ),
                          ),
                          const SizedBox(width: 10),
                          PrismButton(
                            label: '重新加载',
                            primary: true,
                            compact: true,
                            onPressed: _loading ? null : _loadNextPage,
                          ),
                        ],
                      ),
                    ),
                  ),
                if (_artistAlbums.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Text('专辑',
                      style: TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w700, color: p.textPrimary)),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 190,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _artistAlbums.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 12),
                      itemBuilder: (context, i) => SizedBox(
                        width: 130,
                        child: PrismMediaCard(
                          title: _artistAlbums[i].title,
                          artwork: _artistAlbums[i].artwork,
                          onTap: () => pushInTab(
                            context,
                            EntityDetailPage(
                              plugin: widget.plugin,
                              entity: _artistAlbums[i],
                              kind: EntityDetailKind.album,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                for (var i = 0; i < _tracks.length; i++)
                  TrackTile(
                    track: _tracks[i],
                    index: i,
                    onTap: () => ref
                        .read(playbackProvider.notifier)
                        .playQueue(_tracks, startIndex: i),
                    onPlayMv: () =>
                        pushFullScreen(context, MvPlayerPage(track: _tracks[i])),
                  ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: PrismTrackListSkeleton(count: 6, shrinkWrap: true),
                  )
                else if (!_isEnd)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: PrismButton(label: '加载更多', onPressed: _loadNextPage),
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
