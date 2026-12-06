import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/prism_ui.dart';
import '../widgets/track_tile.dart';
import 'entity_detail_page.dart';
import 'mv_player_page.dart';

class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key});

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  static const _types = ['music', 'artist', 'album', 'playlist'];
  static const _typeLabels = ['歌曲', '歌手', '专辑', '歌单'];

  int _typeIndex = 0;
  String? _activePluginId;
  String _searchedQuery = '';
  int _searchGen = 0;
  List<HotSearchItem> _hotItems = [];
  final Map<String, List<dynamic>> _results = {};
  final Map<String, int> _nextPages = {};
  final Map<String, bool> _isEnds = {};
  final Map<String, String> _errors = {};
  final Set<String> _searchingIds = {};

  String get _searchType => _types[_typeIndex];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadHotSearch());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _loadHotSearch() async {
    final cacheKey = 'hot_search_v1_$_searchType';
    final storage = ref.read(storageProvider);
    final raw = storage.getKv(cacheKey);
    var isFresh = false;
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        final ts = (decoded['ts'] as num?)?.toInt() ?? 0;
        isFresh = DateTime.now().millisecondsSinceEpoch - ts < 30 * 60 * 1000;
        final cached = (decoded['items'] as List?)
                ?.whereType<Map>()
                .map((e) => HotSearchItem(
                      pluginId: e['pluginId']?.toString() ?? '',
                      title: e['title']?.toString() ?? '',
                      keyword: e['keyword']?.toString(),
                    ))
                .where((e) => e.title.isNotEmpty)
                .toList() ??
            const <HotSearchItem>[];
        if (cached.isNotEmpty && mounted) {
          setState(() => _hotItems = cached);
        }
      } catch (_) {}
    }
    if (isFresh) return;

    final plugins = ref.read(pluginsProvider).enabledPlugins;
    if (plugins.isEmpty) return;
    final items =
        await ref.read(pluginManagerProvider).getHotSearch(plugins, _searchType);
    if (items.isNotEmpty) {
      storage.setKv(
        cacheKey,
        jsonEncode({
          'ts': DateTime.now().millisecondsSinceEpoch,
          'items': items
              .map((e) => {
                    'pluginId': e.pluginId,
                    'title': e.title,
                    'keyword': e.keyword,
                  })
              .toList(),
        }),
      );
    }
    if (mounted) setState(() => _hotItems = items);
  }

  Future<void> _runSearch(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return;
    _controller.text = clean;
    ref.read(libraryProvider.notifier).addSearchHistory(clean);

    final plugins = ref
        .read(pluginsProvider)
        .enabledPlugins
        .where((p) => p.meta.supportsSearchType(_searchType))
        .toList();

    final gen = ++_searchGen;
    final target = plugins.where((p) => p.id == _activePluginId).firstOrNull ??
        plugins.firstOrNull;

    setState(() {
      _searchedQuery = clean;
      _results.clear();
      _nextPages.clear();
      _isEnds.clear();
      _errors.clear();
      _searchingIds.clear();
      _activePluginId = target?.id;
    });

    if (target != null) {
      await _searchPlugin(target, clean, gen);
    }
  }

  Future<void> _searchPlugin(
    InstalledPlugin plugin,
    String query,
    int gen,
  ) async {
    if (query.isEmpty || gen != _searchGen) return;
    if (_searchingIds.contains(plugin.id)) return;
    setState(() {
      _errors.remove(plugin.id);
      _searchingIds.add(plugin.id);
    });
    try {
      final res = await ref.read(pluginManagerProvider).search(
            plugin,
            query: query,
            type: _searchType,
            page: 1,
          );
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _results[plugin.id] = List.of(res.data);
        _isEnds[plugin.id] = res.isEnd;
        if (res.nextPage != null) {
          _nextPages[plugin.id] = res.nextPage!;
        } else {
          _nextPages.remove(plugin.id);
        }
      });
    } catch (e) {
      if (!mounted || gen != _searchGen) return;
      setState(() => _errors[plugin.id] = '$e');
    } finally {
      if (mounted && gen == _searchGen) {
        setState(() => _searchingIds.remove(plugin.id));
      }
    }
  }

  void _selectSourcePlugin(InstalledPlugin plugin) {
    setState(() => _activePluginId = plugin.id);
    if (_searchedQuery.isNotEmpty &&
        !_results.containsKey(plugin.id) &&
        !_errors.containsKey(plugin.id) &&
        !_searchingIds.contains(plugin.id)) {
      _searchPlugin(plugin, _searchedQuery, _searchGen);
    }
  }

  Future<void> _loadMore(InstalledPlugin plugin) async {
    if (_searchingIds.contains(plugin.id)) return;
    final gen = _searchGen;
    final query = _searchedQuery.isNotEmpty ? _searchedQuery : _controller.text.trim();
    if (query.isEmpty) return;
    final nextPage = _nextPages[plugin.id] ?? 2;
    setState(() => _searchingIds.add(plugin.id));
    try {
      final res = await ref.read(pluginManagerProvider).search(
            plugin,
            query: query,
            type: _searchType,
            page: nextPage,
          );
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _results.putIfAbsent(plugin.id, () => []).addAll(res.data);
        _isEnds[plugin.id] = res.isEnd;
        if (res.nextPage != null) _nextPages[plugin.id] = res.nextPage!;
      });
    } catch (e) {
      if (mounted && gen == _searchGen) setState(() => _errors[plugin.id] = '$e');
    } finally {
      if (mounted && gen == _searchGen) {
        setState(() => _searchingIds.remove(plugin.id));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final plugins = ref
        .watch(pluginsProvider)
        .enabledPlugins
        .where((pl) => pl.meta.supportsSearchType(_searchType))
        .toList();
    final history = ref.watch(libraryProvider).searchHistory;
    final activePlugin = plugins
            .where((pl) => pl.id == _activePluginId)
            .firstOrNull ??
        plugins.firstOrNull;

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: PrismTextField(
                  controller: _controller,
                  prefixIcon: Icons.search_rounded,
                  hintText: '搜索歌曲、歌手、专辑、歌单…',
                  onSubmitted: _runSearch,
                  onClear: _controller.text.isEmpty && _searchedQuery.isEmpty
                      ? null
                      : () {
                          _controller.clear();
                          setState(() {
                            _searchGen++;
                            _searchedQuery = '';
                            _results.clear();
                            _errors.clear();
                            _searchingIds.clear();
                          });
                        },
                ),
              ),
              const SizedBox(width: 12),
              PrismButton(
                label: '搜索',
                primary: true,
                onPressed: () => _runSearch(_controller.text),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              PrismPillTabs(
                tabs: _typeLabels,
                selectedIndex: _typeIndex,
                onChanged: (idx) {
                  setState(() => _typeIndex = idx);
                  if (_controller.text.trim().isNotEmpty) {
                    _runSearch(_controller.text);
                  } else {
                    _loadHotSearch();
                  }
                },
              ),
              if (plugins.isNotEmpty && _searchedQuery.isNotEmpty) ...[
                const SizedBox(width: 16),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: PrismSourceSwitcher(
                      labels: [
                        for (final pl in plugins)
                          _results.containsKey(pl.id)
                              ? '${friendlySourceLabel(pl.platform)} (${_results[pl.id]!.length})'
                              : friendlySourceLabel(pl.platform),
                      ],
                      selectedIndex: plugins
                          .indexWhere((pl) => pl.id == activePlugin?.id)
                          .clamp(0, plugins.length - 1),
                      onChanged: (i) => _selectSourcePlugin(plugins[i]),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: _searchedQuery.isEmpty
                ? _buildSuggestions(history, p)
                : _buildResults(activePlugin, p),
          ),
        ],
      ),
    );
  }

  Widget _buildSuggestions(List<String> history, PrismPalette p) {
    return ListView(
      children: [
        if (_hotItems.isNotEmpty) ...[
          Text('热门搜索',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: p.textPrimary)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in _hotItems)
                PrismTagPill(
                  label: item.title,
                  selected: false,
                  onTap: () => _runSearch(item.keyword),
                ),
            ],
          ),
          const SizedBox(height: 24),
        ],
        if (history.isNotEmpty) ...[
          Row(
            children: [
              Text('搜索历史',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary)),
              const Spacer(),
              PrismButton(
                label: '清空',
                compact: true,
                onPressed: () =>
                    ref.read(libraryProvider.notifier).clearSearchHistory(),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final h in history)
                PrismTagPill(
                  label: h,
                  selected: false,
                  onTap: () => _runSearch(h),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildResults(InstalledPlugin? plugin, PrismPalette p) {
    if (plugin == null) {
      return Center(
        child: Text('暂无支持该搜索类型的已启用音源',
            style: TextStyle(color: p.textSecondary)),
      );
    }
    final isLoading = _searchingIds.contains(plugin.id);
    final items = _results[plugin.id] ?? const [];
    if (isLoading && items.isEmpty) {
      return _searchType == 'music'
          ? const PrismTrackListSkeleton(count: 10)
          : PrismMediaGridSkeleton(
              count: 10,
              circular: _searchType == 'artist',
            );
    }
    final err = _errors[plugin.id];
    if (err != null && items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('搜索失败：$err', style: TextStyle(color: p.textSecondary)),
            const SizedBox(height: 12),
            PrismButton(
              label: '重试',
              primary: true,
              compact: true,
              onPressed: () => _searchPlugin(plugin, _searchedQuery, _searchGen),
            ),
          ],
        ),
      );
    }
    if (items.isEmpty) {
      return Center(
          child: Text('未找到匹配结果', style: TextStyle(color: p.textMuted)));
    }

    if (_searchType == 'music') {
      final tracks = items.whereType<MusicItem>().toList();
      return ListView.builder(
        itemCount: tracks.length + (_isEnds[plugin.id] == false ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == tracks.length) {
            return Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: PrismButton(
                  label: isLoading ? '加载中…' : '加载更多',
                  onPressed: isLoading ? null : () => _loadMore(plugin),
                ),
              ),
            );
          }
          return TrackTile(
            track: tracks[i],
            index: i,
            onTap: () => ref
                .read(playbackProvider.notifier)
                .playQueue(tracks, startIndex: i),
            onPlayMv: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => MvPlayerPage(track: tracks[i])),
            ),
          );
        },
      );
    }

    final entities = items.whereType<RemoteEntity>().toList();
    final kind = switch (_searchType) {
      'artist' => EntityDetailKind.artist,
      'album' => EntityDetailKind.album,
      _ => EntityDetailKind.playlist,
    };

    return GridView.builder(
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 180,
        childAspectRatio: 0.77,
        crossAxisSpacing: 18,
        mainAxisSpacing: 18,
      ),
      itemCount: entities.length,
      itemBuilder: (context, i) => PrismMediaCard(
        title: entities[i].title,
        subtitle: entities[i].artist,
        artwork: entities[i].artwork,
        circular: kind == EntityDetailKind.artist,
        onPlayTap: kind == EntityDetailKind.artist
            ? null
            : () => ref.read(playbackProvider.notifier).playRemoteEntity(
                  plugin,
                  entities[i],
                  kind: kind == EntityDetailKind.album ? 'album' : 'playlist',
                ),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) =>
                EntityDetailPage(plugin: plugin, entity: entities[i], kind: kind),
          ),
        ),
      ),
    );
  }
}
