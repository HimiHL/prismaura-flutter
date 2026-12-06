import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/media_card.dart';
import '../widgets/prism_tabs.dart';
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
  final PageController _typePageCtrl = PageController();
  final PageController _sourcePageCtrl = PageController();
  static const _types = ['music', 'artist', 'album', 'playlist'];
  static const _typeLabels = ['歌曲', '歌手', '专辑', '歌单'];

  int _typeIndex = 0;
  String? _activePluginId;
  String _lastOrderSig = '';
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
    _typePageCtrl.dispose();
    _sourcePageCtrl.dispose();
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
        isFresh = DateTime.now().millisecondsSinceEpoch - ts < kHotSearchFreshTtlMs;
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
        if (cached.isNotEmpty && mounted) setState(() => _hotItems = cached);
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
    FocusManager.instance.primaryFocus?.unfocus();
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
        _errors.remove(plugin.id);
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

  void _selectSourcePlugin(InstalledPlugin plugin, {int? animateToPage}) {
    setState(() => _activePluginId = plugin.id);
    if (animateToPage != null && _sourcePageCtrl.hasClients) {
      final curPage = _sourcePageCtrl.page?.round() ?? 0;
      if ((animateToPage - curPage).abs() > 1) {
        // Jump directly when skipping across multiple tabs so intermediate pages
        // do not fire onPageChanged and trigger unnecessary searches.
        _sourcePageCtrl.jumpToPage(animateToPage);
      } else {
        _sourcePageCtrl.animateToPage(
          animateToPage,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
      }
    }
    if (_searchedQuery.isNotEmpty &&
        !_results.containsKey(plugin.id) &&
        !_errors.containsKey(plugin.id) &&
        !_searchingIds.contains(plugin.id)) {
      _searchPlugin(plugin, _searchedQuery, _searchGen);
    }
  }

  Future<void> _retryPlugin(InstalledPlugin plugin) async {
    final query = _searchedQuery.isNotEmpty ? _searchedQuery : _controller.text.trim();
    if (query.isEmpty) return;
    await _searchPlugin(plugin, query, _searchGen);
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
    final active = plugins.where((pl) => pl.id == _activePluginId).firstOrNull ??
        plugins.firstOrNull;
    final activeSourceIndex = plugins.isEmpty
        ? 0
        : plugins
            .indexWhere((pl) => pl.id == active?.id)
            .clamp(0, plugins.length - 1);
    final orderSig = plugins.map((e) => e.id).join(',');
    final orderChanged = _lastOrderSig.isNotEmpty && _lastOrderSig != orderSig;
    _lastOrderSig = orderSig;
    if (orderChanged &&
        _searchedQuery.isNotEmpty &&
        plugins.isNotEmpty &&
        _sourcePageCtrl.hasClients &&
        (_sourcePageCtrl.page?.round() ?? 0) != activeSourceIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _sourcePageCtrl.hasClients &&
            (_sourcePageCtrl.page?.round() ?? 0) != activeSourceIndex &&
            activeSourceIndex < plugins.length) {
          _sourcePageCtrl.jumpToPage(activeSourceIndex);
        }
      });
    }
    final bottom = PrismChrome.bottomOf(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('搜索',
              style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.5,
                  color: p.textPrimary)),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: PrismTextField(
                  controller: _controller,
                  prefixIcon: CupertinoIcons.search,
                  hintText: '搜索歌曲、歌手、专辑、歌单…',
                  onSubmitted: _runSearch,
                  onClear: () {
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
              const SizedBox(width: 8),
              PrismButton(
                label: '搜索',
                primary: true,
                onPressed: () => _runSearch(_controller.text),
              ),
            ],
          ),
          const SizedBox(height: 8),
          PrismTabs(
            tabs: _typeLabels,
            selectedIndex: _typeIndex,
            onChanged: (idx) {
              setState(() => _typeIndex = idx);
              if (_controller.text.trim().isNotEmpty) {
                _runSearch(_controller.text);
              } else {
                if (_typePageCtrl.hasClients) {
                  _typePageCtrl.animateToPage(
                    idx,
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                  );
                }
                _loadHotSearch();
              }
            },
          ),
          if (plugins.isNotEmpty && _searchedQuery.isNotEmpty) ...[
            const SizedBox(height: 4),
            PrismSourceSwitcher(
              labels: [
                for (final pl in plugins)
                  _results.containsKey(pl.id)
                      ? '${friendlySourceLabel(pl.platform)} (${_results[pl.id]!.length})'
                      : friendlySourceLabel(pl.platform),
              ],
              selectedIndex: plugins
                  .indexWhere((pl) => pl.id == active?.id)
                  .clamp(0, plugins.length - 1),
              onChanged: (i) => _selectSourcePlugin(plugins[i], animateToPage: i),
            ),
          ],
          const SizedBox(height: 8),
          Expanded(
            child: _searchedQuery.isEmpty
                ? PageView.builder(
                    controller: _typePageCtrl,
                    itemCount: _types.length,
                    onPageChanged: (idx) {
                      if (idx == _typeIndex) return;
                      setState(() => _typeIndex = idx);
                      _loadHotSearch();
                    },
                    itemBuilder: (_, __) => _suggestions(history, p, bottom),
                  )
                : plugins.isEmpty
                    ? _resultsView(null, p, bottom)
                    : PageView.builder(
                        controller: _sourcePageCtrl,
                        itemCount: plugins.length,
                        onPageChanged: (i) => _selectSourcePlugin(plugins[i]),
                        itemBuilder: (_, i) =>
                            _resultsView(plugins[i], p, bottom),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _suggestions(List<String> history, PrismPalette p, double bottom) {
    return ListView(
      padding: EdgeInsets.only(top: 6, bottom: bottom + 24),
      children: [
        if (_hotItems.isNotEmpty) ...[
          Text('热门搜索',
              style: TextStyle(
                  fontSize: 15.5, fontWeight: FontWeight.w700, color: p.textPrimary)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 9,
            children: [
              for (final item in _hotItems)
                PrismTagPill(
                  label: item.title,
                  selected: false,
                  onTap: () => _runSearch(item.keyword),
                ),
            ],
          ),
          const SizedBox(height: 26),
        ],
        if (history.isNotEmpty) ...[
          Row(
            children: [
              Text('搜索历史',
                  style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary)),
              const Spacer(),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => ref.read(libraryProvider.notifier).clearSearchHistory(),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text('清空',
                      style: TextStyle(fontSize: 13, color: p.textMuted)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 9,
            children: [
              for (final h in history)
                PrismTagPill(label: h, selected: false, onTap: () => _runSearch(h)),
            ],
          ),
        ],
      ],
    );
  }

  Widget _resultsView(InstalledPlugin? plugin, PrismPalette p, double bottom) {
    if (plugin == null) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Center(
            child: Text('暂无支持该搜索类型的已启用音源',
                style: TextStyle(color: p.textSecondary))),
      );
    }
    final isLoading = _searchingIds.contains(plugin.id);
    final items = _results[plugin.id] ?? const [];
    final hasResult = _results.containsKey(plugin.id);
    final err = _errors[plugin.id];
    if ((isLoading || (!hasResult && err == null && _searchedQuery.isNotEmpty)) &&
        items.isEmpty) {
      return _searchType == 'music'
          ? const PrismTrackListSkeleton()
          : PrismMediaGridSkeleton(count: 8, circular: _searchType == 'artist');
    }
    if (err != null && items.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  CupertinoIcons.exclamationmark_circle,
                  size: 36,
                  color: p.textMuted.withValues(alpha: 0.6),
                ),
                const SizedBox(height: 12),
                Text(
                  '搜索失败：${prismErrorText(err)}',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, color: p.textSecondary),
                ),
                const SizedBox(height: 16),
                PrismButton(
                  icon: CupertinoIcons.refresh,
                  label: '重新加载',
                  primary: true,
                  compact: true,
                  onPressed: () => _retryPlugin(plugin),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (items.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Center(child: Text('未找到匹配结果', style: TextStyle(color: p.textMuted))),
      );
    }
    if (_searchType == 'music') {
      final tracks = items.whereType<MusicItem>().toList();
      return ListView.builder(
        padding: EdgeInsets.only(bottom: bottom + 24),
        itemCount: tracks.length + (_isEnds[plugin.id] == false ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == tracks.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: PrismButton(
                  label: isLoading ? '加载中…' : '加载更多',
                  compact: true,
                  onPressed: isLoading ? null : () => _loadMore(plugin),
                ),
              ),
            );
          }
          return TrackTile(
            track: tracks[i],
            index: i,
            onTap: () => ref.read(playbackProvider.notifier).playQueue(tracks, startIndex: i),
            onPlayMv: () => pushFullScreen(context, MvPlayerPage(track: tracks[i])),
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
      padding: EdgeInsets.only(top: 4, bottom: bottom + 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 180,
        childAspectRatio: 0.76,
        crossAxisSpacing: 14,
        mainAxisSpacing: 16,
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
        onTap: () => pushInTab(
          context,
          EntityDetailPage(plugin: plugin, entity: entities[i], kind: kind),
        ),
      ),
    );
  }
}
