import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/artwork_image.dart';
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
    if (widget.kind == EntityDetailKind.artist) {
      _loadArtistAlbums();
    }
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
          EntityDetailKind.playlist => await manager.getPlaylistInfo(
              widget.plugin,
              _entity,
              page: _page,
            ),
          EntityDetailKind.album => await manager.getAlbumInfo(
              widget.plugin,
              _entity,
              page: _page,
            ),
          EntityDetailKind.topList => await manager.getTopListDetail(
              widget.plugin,
              _entity,
              page: _page,
            ),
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
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: PrismBackdrop(
        child: Column(
          children: [
          PrismWindowTitleBar(
            leading: Padding(
              padding: const EdgeInsets.only(left: 16),
              child: Row(
                children: [
                  SizedBox(
                    width: 32,
                    height: 32,
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: 18,
                      style: IconButton.styleFrom(
                        minimumSize: const Size(32, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: Icon(Icons.arrow_back_rounded,
                          size: 18, color: p.textPrimary),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _entity.title,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: p.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Divider(color: p.border, height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(28),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ArtworkImage(
                      url: _entity.artwork,
                      size: 168,
                      radius: widget.kind == EntityDetailKind.artist ? 84 : 16,
                    ),
                    const SizedBox(width: 24),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _entity.title,
                            style: TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.w700,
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
                            style: TextStyle(
                                fontSize: 13, color: p.textSecondary),
                          ),
                          if (_entity.description != null) ...[
                            const SizedBox(height: 10),
                            Text(
                              _entity.description!,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 13,
                                  height: 1.5,
                                  color: p.textMuted),
                            ),
                          ],
                          const SizedBox(height: 18),
                          PrismButton(
                            icon: Icons.play_arrow_rounded,
                            label: '播放全部 (${_tracks.length})',
                            primary: true,
                            onPressed: _tracks.isEmpty
                                ? null
                                : () => ref
                                    .read(playbackProvider.notifier)
                                    .playQueue(_tracks, startIndex: 0),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(_error!,
                        style: const TextStyle(color: Color(0xFFFB7185))),
                  ),
                if (_artistAlbums.isNotEmpty) ...[
                  Text('专辑',
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: p.textPrimary)),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 175,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _artistAlbums.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 14),
                      itemBuilder: (context, i) => SizedBox(
                        width: 130,
                        child: PrismMediaCard(
                          title: _artistAlbums[i].title,
                          artwork: _artistAlbums[i].artwork,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => EntityDetailPage(
                                plugin: widget.plugin,
                                entity: _artistAlbums[i],
                                kind: EntityDetailKind.album,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
                for (var i = 0; i < _tracks.length; i++)
                  TrackTile(
                    track: _tracks[i],
                    index: i,
                    onTap: () => ref
                        .read(playbackProvider.notifier)
                        .playQueue(_tracks, startIndex: i),
                    onPlayMv: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => MvPlayerPage(track: _tracks[i]),
                      ),
                    ),
                  ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: PrismTrackListSkeleton(count: 8, shrinkWrap: true),
                  )
                else if (!_isEnd)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: PrismButton(
                        label: '加载更多',
                        onPressed: _loadNextPage,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}
