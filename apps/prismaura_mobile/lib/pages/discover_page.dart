import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/media_card.dart';
import '../widgets/prism_tabs.dart';
import '../widgets/prism_ui.dart';
import 'entity_detail_page.dart';

class _DiscoverPluginCache {
  RecommendTagsResult? tags;
  TagItem? selectedTag;
  final Map<String, List<RemoteEntity>> playlistsByTag = {};
  final Map<String, int> nextPageByTag = {};
  final Map<String, bool> isEndByTag = {};
  List<TopListGroup> topLists = const [];
  int updatedAtMs = 0;
  bool loaded = false;
}

class DiscoverPage extends ConsumerStatefulWidget {
  const DiscoverPage({super.key});

  @override
  ConsumerState<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends ConsumerState<DiscoverPage> {
  String? _selectedPluginId;
  String _lastOrderSig = '';
  final Map<String, _DiscoverPluginCache> _cache = {};
  final PageController _pageCtrl = PageController();
  bool _loading = false;
  bool _loadingTag = false;
  bool _loadingMorePlaylists = false;
  String? _error;

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  String _tagKey(TagItem tag) => '${tag.id}|${tag.title}';
  String _diskKey(String pluginId) => 'discover_cache_v1_$pluginId';

  bool _hydrateFromDisk(String pluginId, _DiscoverPluginCache target) {
    final raw = ref.read(storageProvider).getKv(_diskKey(pluginId));
    if (raw == null || raw.isEmpty) return false;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final pinned = (map['pinned'] as List?)
              ?.whereType<Map>()
              .map((e) => TagItem(
                    id: e['id']?.toString() ?? '',
                    title: decodeHtmlEntities(e['title']?.toString() ?? ''),
                  ))
              .toList() ??
          const <TagItem>[];
      final groups = (map['groups'] as List?)
              ?.whereType<Map>()
              .map((g) => TagGroup(
                    title: decodeHtmlEntities(g['title']?.toString() ?? ''),
                    data: (g['data'] as List?)
                            ?.whereType<Map>()
                            .map((t) => TagItem(
                                  id: t['id']?.toString() ?? '',
                                  title: decodeHtmlEntities(
                                      t['title']?.toString() ?? ''),
                                ))
                            .toList() ??
                        const [],
                  ))
              .toList() ??
          const <TagGroup>[];
      if (pinned.isNotEmpty || groups.isNotEmpty) {
        target.tags = RecommendTagsResult(pinned: pinned, groups: groups);
      }
      if (map['selectedTag'] is Map) {
        final st = map['selectedTag'] as Map;
        target.selectedTag = TagItem(
          id: st['id']?.toString() ?? '',
          title: st['title']?.toString() ?? '默认',
        );
      }
      final pls = (map['playlists'] as List?)
              ?.whereType<Map>()
              .map((e) => RemoteEntity.fromPluginJson(
                  pluginId, Map<String, dynamic>.from(e)))
              .toList() ??
          const <RemoteEntity>[];
      if (target.selectedTag != null && pls.isNotEmpty) {
        target.playlistsByTag[_tagKey(target.selectedTag!)] = pls;
      }
      target.topLists = (map['topLists'] as List?)
              ?.whereType<Map>()
              .map((g) => TopListGroup(
                    title: g['title']?.toString() ?? '榜单',
                    items: (g['items'] as List?)
                            ?.whereType<Map>()
                            .map((e) => RemoteEntity.fromPluginJson(
                                pluginId, Map<String, dynamic>.from(e)))
                            .toList() ??
                        const [],
                  ))
              .where((g) => g.items.isNotEmpty)
              .toList() ??
          const [];
      target.updatedAtMs = (map['updatedAtMs'] as num?)?.toInt() ?? 0;
      target.loaded = pls.isNotEmpty || target.topLists.isNotEmpty;
      return target.loaded;
    } catch (_) {
      return false;
    }
  }

  void _persistToDisk(String pluginId, _DiscoverPluginCache entry) {
    try {
      final st = entry.selectedTag;
      final pls = st != null
          ? (entry.playlistsByTag[_tagKey(st)] ?? const <RemoteEntity>[])
          : const <RemoteEntity>[];
      final payload = {
        'updatedAtMs': entry.updatedAtMs,
        'pinned': entry.tags?.pinned.map((e) => e.toJson()).toList() ?? const [],
        'groups': entry.tags?.groups
                .map((g) => {
                      'title': g.title,
                      'data': g.data.map((t) => t.toJson()).toList(),
                    })
                .toList() ??
            const [],
        if (st != null) 'selectedTag': st.toJson(),
        'playlists': pls.take(30).map((e) => e.toPluginPayload()).toList(),
        'topLists': entry.topLists
            .map((g) => {
                  'title': g.title,
                  'items': g.items.take(20).map((e) => e.toPluginPayload()).toList(),
                })
            .toList(),
      };
      ref.read(storageProvider).setKv(_diskKey(pluginId), jsonEncode(payload));
    } catch (_) {}
  }

  Future<void> _loadForPlugin(InstalledPlugin plugin, {bool force = false}) async {
    final cached = _cache.putIfAbsent(plugin.id, () => _DiscoverPluginCache());
    if (!cached.loaded) _hydrateFromDisk(plugin.id, cached);
    final now = DateTime.now().millisecondsSinceEpoch;
    final isFresh = cached.loaded && (now - cached.updatedAtMs) < kDiscoverFreshTtlMs;
    if (!force && cached.loaded) {
      setState(() {
        _selectedPluginId = plugin.id;
        _error = null;
        _loading = false;
        _loadingTag = false;
      });
      if (!isFresh) unawaited(_fetchRemote(plugin, cached, silent: true));
      return;
    }
    setState(() {
      _selectedPluginId = plugin.id;
      _loading = true;
      _error = null;
    });
    await _fetchRemote(plugin, cached, silent: false);
  }

  Future<void> _fetchRemote(
    InstalledPlugin plugin,
    _DiscoverPluginCache cached, {
    required bool silent,
  }) async {
    final manager = ref.read(pluginManagerProvider);
    try {
      if (plugin.meta.capabilities.recommendTags) {
        final tags = await manager.getRecommendTags(plugin);
        if (!mounted) return;
        final initialTag = tags.pinned.firstOrNull ??
            tags.groups.firstOrNull?.data.firstOrNull ??
            const TagItem(id: '', title: '默认');
        cached.tags = tags;
        cached.selectedTag = initialTag;
        if (plugin.meta.capabilities.canShowRecommendSheets) {
          final pls = await manager.getRecommendPlaylists(plugin, initialTag, page: 1);
          final k = _tagKey(initialTag);
          cached.playlistsByTag[k] = List.of(pls.data);
          cached.isEndByTag[k] = pls.isEnd;
          cached.nextPageByTag[k] = pls.nextPage ?? 2;
        }
      } else if (plugin.meta.capabilities.canShowRecommendSheets) {
        const defaultTag = TagItem(id: '', title: '默认');
        cached.selectedTag = defaultTag;
        final pls = await manager.getRecommendPlaylists(plugin, defaultTag, page: 1);
        final k = _tagKey(defaultTag);
        cached.playlistsByTag[k] = List.of(pls.data);
        cached.isEndByTag[k] = pls.isEnd;
        cached.nextPageByTag[k] = pls.nextPage ?? 2;
      }
      if (plugin.meta.capabilities.canShowTopLists) {
        cached.topLists = await manager.getTopLists(plugin);
      }
      cached.updatedAtMs = DateTime.now().millisecondsSinceEpoch;
      cached.loaded = true;
      _persistToDisk(plugin.id, cached);
      if (mounted) setState(() {});
    } catch (e) {
      if (!silent && mounted) setState(() => _error = '$e');
    } finally {
      if (!silent && mounted) setState(() => _loading = false);
    }
  }

  Future<void> _selectTag(InstalledPlugin plugin, TagItem tag) async {
    final cached = _cache.putIfAbsent(plugin.id, () => _DiscoverPluginCache());
    cached.selectedTag = tag;
    if (cached.playlistsByTag.containsKey(_tagKey(tag))) {
      setState(() => _error = null);
      return;
    }
    setState(() {
      _loadingTag = true;
      _error = null;
    });
    try {
      final pls = await ref
          .read(pluginManagerProvider)
          .getRecommendPlaylists(plugin, tag, page: 1);
      final k = _tagKey(tag);
      cached.playlistsByTag.remove(k);
      cached.playlistsByTag[k] = List.of(pls.data);
      cached.isEndByTag[k] = pls.isEnd;
      cached.nextPageByTag[k] = pls.nextPage ?? 2;
      while (cached.playlistsByTag.length > kDiscoverTagCacheLimit) {
        final oldest = cached.playlistsByTag.keys.first;
        cached.playlistsByTag.remove(oldest);
        cached.isEndByTag.remove(oldest);
        cached.nextPageByTag.remove(oldest);
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loadingTag = false);
    }
  }

  Future<void> _loadMorePlaylists(InstalledPlugin plugin, TagItem tag) async {
    if (_loadingMorePlaylists) return;
    final cached = _cache.putIfAbsent(plugin.id, () => _DiscoverPluginCache());
    final k = _tagKey(tag);
    if (cached.isEndByTag[k] == true) return;
    final nextPage = cached.nextPageByTag[k] ?? 2;
    setState(() {
      _loadingMorePlaylists = true;
      _error = null;
    });
    try {
      final pls = await ref
          .read(pluginManagerProvider)
          .getRecommendPlaylists(plugin, tag, page: nextPage);
      if (!mounted) return;
      final existing = cached.playlistsByTag.putIfAbsent(k, () => []);
      final seen = existing.map((e) => e.id).toSet();
      for (final item in pls.data) {
        if (seen.add(item.id)) existing.add(item);
      }
      cached.isEndByTag[k] = pls.isEnd || pls.data.isEmpty;
      cached.nextPageByTag[k] = pls.nextPage ?? (nextPage + 1);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loadingMorePlaylists = false);
    }
  }

  Future<void> _openAllCategories(
    InstalledPlugin plugin,
    RecommendTagsResult tags,
    TagItem? selectedTag,
  ) async {
    final p = PrismPalette.of(context);
    final chosen = await showPrismDialog<TagItem>(
      context: context,
      title: '全部分类',
      content: SizedBox(
        height: 360,
        child: ListView.separated(
          padding: EdgeInsets.zero,
          itemCount: tags.groups.length,
          separatorBuilder: (_, __) => const SizedBox(height: 16),
          itemBuilder: (_, i) {
            final g = tags.groups[i];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (g.title.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      g.title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: p.textSecondary,
                      ),
                    ),
                  ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final tag in g.data)
                      PrismTagPill(
                        label: decodeHtmlEntities(tag.title),
                        selected: selectedTag?.id == tag.id &&
                            selectedTag?.title == tag.title,
                        onTap: () => popPrism(context, tag),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
      actions: [
        PrismButton(
          label: '关闭',
          compact: true,
          onPressed: () => popPrism(context),
        ),
      ],
    );
    if (chosen != null && mounted) await _selectTag(plugin, chosen);
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final candidates = ref
        .watch(pluginsProvider)
        .enabledPlugins
        .where((pl) =>
            pl.meta.capabilities.canShowRecommendSheets ||
            pl.meta.capabilities.canShowTopLists)
        .toList();

    if (candidates.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: PrismChrome.bottomOf(context)),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(CupertinoIcons.compass,
                  size: 40, color: p.textMuted.withValues(alpha: 0.45)),
              const SizedBox(height: 12),
              Text(
                '请先在「设置」中导入支持推荐或榜单的插件',
                style: TextStyle(fontSize: 14, color: p.textSecondary),
              ),
            ],
          ),
        ),
      );
    }

    final active = candidates.where((pl) => pl.id == _selectedPluginId).firstOrNull ??
        candidates.first;
    final sourceIndex =
        candidates.indexWhere((pl) => pl.id == active.id).clamp(0, candidates.length - 1);
    if (_selectedPluginId != active.id && !_loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadForPlugin(active);
      });
    }
    // Keep PageView aligned with the active plugin when plugin order changes in Settings.
    final orderSig = candidates.map((e) => e.id).join(',');
    final orderChanged = _lastOrderSig.isNotEmpty && _lastOrderSig != orderSig;
    _lastOrderSig = orderSig;
    if (orderChanged &&
        _pageCtrl.hasClients &&
        (_pageCtrl.page?.round() ?? 0) != sourceIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _pageCtrl.hasClients &&
            (_pageCtrl.page?.round() ?? 0) != sourceIndex &&
            sourceIndex < candidates.length) {
          _pageCtrl.jumpToPage(sourceIndex);
        }
      });
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '发现音乐',
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                      color: p.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  PrismIconButton(
                    icon: CupertinoIcons.refresh,
                    size: 19,
                    onPressed: () => _loadForPlugin(active, force: true),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              PrismSourceSwitcher(
                labels: [for (final pl in candidates) friendlySourceLabel(pl.platform)],
                selectedIndex: sourceIndex,
                onChanged: (i) {
                  if (_pageCtrl.hasClients) {
                    _pageCtrl.jumpToPage(i);
                  }
                  _loadForPlugin(candidates[i]);
                },
              ),
              const SizedBox(height: 10),
              const _MobileAuroraRadioBanner(),
            ],
          ),
        ),
        Expanded(
          child: PageView.builder(
            controller: _pageCtrl,
            itemCount: candidates.length,
            onPageChanged: (i) => _loadForPlugin(candidates[i]),
            itemBuilder: (context, idx) =>
                _buildSourceBody(context, candidates[idx], p),
          ),
        ),
      ],
    );
  }

  Widget _buildSourceBody(
    BuildContext context,
    InstalledPlugin plugin,
    PrismPalette p,
  ) {
    final entry = _cache.putIfAbsent(plugin.id, () {
      final c = _DiscoverPluginCache();
      _hydrateFromDisk(plugin.id, c);
      return c;
    });
    final isCurrentSource = plugin.id == _selectedPluginId;
    final tags = entry.tags;
    final selectedTag = entry.selectedTag;
    final playlists = selectedTag != null
        ? (entry.playlistsByTag[_tagKey(selectedTag)] ?? const <RemoteEntity>[])
        : const <RemoteEntity>[];
    final tagChips = <TagItem>[
      ...?tags?.pinned,
      if (tags != null && tags.pinned.isEmpty)
        ...tags.groups.expand((g) => g.data).take(10),
    ];
    if (selectedTag != null &&
        !tagChips.any((t) => t.id == selectedTag.id && t.title == selectedTag.title)) {
      tagChips.add(selectedTag);
    }
    final hasAllGroups = tags != null && tags.groups.isNotEmpty;
    final canLoadMore =
        selectedTag != null && entry.isEndByTag[_tagKey(selectedTag)] == false;

    return ListView(
      padding: prismPagePadding(context, top: 12),
      children: [
        if (tagChips.isNotEmpty || hasAllGroups)
          SizedBox(
            height: 34,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: tagChips.length + (hasAllGroups ? 1 : 0),
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, i) {
                if (i == tagChips.length) {
                  return PrismTagPill(
                    label: '全部分类',
                    selected: false,
                    onTap: () => _openAllCategories(plugin, tags!, selectedTag),
                  );
                }
                final tag = tagChips[i];
                return PrismTagPill(
                  label: decodeHtmlEntities(tag.title),
                  selected: selectedTag?.id == tag.id &&
                      selectedTag?.title == tag.title,
                  onTap: () => _selectTag(plugin, tag),
                );
              },
            ),
          ),
        if (isCurrentSource && _error != null)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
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
                      style: TextStyle(fontSize: 13.5, color: p.textSecondary),
                    ),
                  ),
                  const SizedBox(width: 10),
                  PrismButton(
                    label: '重新加载',
                    primary: true,
                    compact: true,
                    onPressed: () {
                      if (selectedTag != null && tagChips.isNotEmpty) {
                        entry.playlistsByTag.remove(_tagKey(selectedTag));
                        _selectTag(plugin, selectedTag);
                      } else {
                        _loadForPlugin(plugin, force: true);
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        if ((isCurrentSource && (_loading || _loadingTag)) ||
            (!entry.loaded && playlists.isEmpty && entry.topLists.isEmpty))
          const Padding(
            padding: EdgeInsets.only(top: 20),
            child: PrismMediaGridSkeleton(count: 8, shrinkWrap: true),
          )
        else ...[
          if (playlists.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text('推荐歌单',
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: p.textPrimary)),
            const SizedBox(height: 12),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 180,
                childAspectRatio: 0.76,
                crossAxisSpacing: 14,
                mainAxisSpacing: 16,
              ),
              itemCount: playlists.length,
              itemBuilder: (context, i) => PrismMediaCard(
                title: playlists[i].title,
                artwork: playlists[i].artwork,
                onPlayTap: () => ref
                    .read(playbackProvider.notifier)
                    .playRemoteEntity(plugin, playlists[i], kind: 'playlist'),
                onTap: () => pushInTab(
                  context,
                  EntityDetailPage(
                    plugin: plugin,
                    entity: playlists[i],
                    kind: EntityDetailKind.playlist,
                  ),
                ),
              ),
            ),
            if (canLoadMore)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Center(
                  child: PrismButton(
                    label: _loadingMorePlaylists ? '加载中…' : '加载更多歌单',
                    compact: true,
                    onPressed: _loadingMorePlaylists
                        ? null
                        : () => _loadMorePlaylists(plugin, selectedTag),
                  ),
                ),
              ),
          ],
          for (final group in entry.topLists) ...[
            const SizedBox(height: 24),
            Text(group.title,
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: p.textPrimary)),
            const SizedBox(height: 12),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 180,
                childAspectRatio: 0.76,
                crossAxisSpacing: 14,
                mainAxisSpacing: 16,
              ),
              itemCount: group.items.length,
              itemBuilder: (context, i) => PrismMediaCard(
                title: group.items[i].title,
                artwork: group.items[i].artwork,
                onPlayTap: () => ref
                    .read(playbackProvider.notifier)
                    .playRemoteEntity(plugin, group.items[i], kind: 'topList'),
                onTap: () => pushInTab(
                  context,
                  EntityDetailPage(
                    plugin: plugin,
                    entity: group.items[i],
                    kind: EntityDetailKind.topList,
                  ),
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class _MobileAuroraRadioBanner extends ConsumerWidget {
  const _MobileAuroraRadioBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = PrismPalette.of(context);
    final radio = ref.watch(
      playbackProvider.select(
        (s) => (s.isAuroraRadio, s.isPlaying, s.radioLoading),
      ),
    );
    final isActive = radio.$1;
    final isPlaying = radio.$2;
    final isLoading = radio.$3;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: isLoading
          ? null
          : () => ref.read(playbackProvider.notifier).startAuroraRadio(),
      onLongPress: isLoading
          ? null
          : () => ref
              .read(playbackProvider.notifier)
              .refreshAuroraRadioUpcoming(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              p.accent.withValues(alpha: p.isDark ? 0.16 : 0.10),
              p.surface,
            ],
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
          ),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isActive ? p.accent.withValues(alpha: 0.45) : p.border,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: p.accent.withValues(alpha: p.isDark ? 0.22 : 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              alignment: Alignment.center,
              child: isLoading
                  ? CupertinoActivityIndicator(radius: 8, color: p.accent)
                  : Icon(
                      CupertinoIcons.dot_radiowaves_left_right,
                      size: 18,
                      color: p.accent,
                    ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isActive
                        ? (isPlaying ? '极光电台 · 漫游中' : '极光电台 · 已暂停')
                        : '极光电台',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    '本地喜好 + 在线发现 2:1 混播，自动续曲',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                  ),
                ],
              ),
            ),
            if (isActive) ...[
              const SizedBox(width: 6),
              PrismButton(
                label: '换一批',
                compact: true,
                onPressed: isLoading
                    ? null
                    : () => ref
                        .read(playbackProvider.notifier)
                        .refreshAuroraRadioUpcoming(),
              ),
            ] else ...[
              const SizedBox(width: 6),
              PrismButton(
                label: '开启',
                primary: true,
                compact: true,
                onPressed: isLoading
                    ? null
                    : () =>
                        ref.read(playbackProvider.notifier).startAuroraRadio(),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
