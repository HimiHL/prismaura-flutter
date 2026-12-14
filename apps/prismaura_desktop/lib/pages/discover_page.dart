import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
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
  static const int _freshTtlMs = 30 * 60 * 1000; // 30 minutes

  String? _selectedPluginId;
  final Map<String, _DiscoverPluginCache> _cache = {};
  bool _loading = false;
  bool _loadingTag = false;
  bool _loadingMorePlaylists = false;
  String? _error;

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
                  'items':
                      g.items.take(20).map((e) => e.toPluginPayload()).toList(),
                })
            .toList(),
      };
      ref.read(storageProvider).setKv(_diskKey(pluginId), jsonEncode(payload));
    } catch (_) {}
  }

  Future<void> _loadForPlugin(
    InstalledPlugin plugin, {
    bool force = false,
  }) async {
    final cached = _cache.putIfAbsent(plugin.id, () => _DiscoverPluginCache());
    if (!cached.loaded) {
      _hydrateFromDisk(plugin.id, cached);
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final isFresh = cached.loaded && (now - cached.updatedAtMs) < _freshTtlMs;

    if (!force && cached.loaded) {
      setState(() {
        _selectedPluginId = plugin.id;
        _error = null;
        _loading = false;
        _loadingTag = false;
      });
      // Stale-while-revalidate: render cached immediately, silently refresh if >30 min old.
      if (!isFresh) {
        unawaited(_fetchRemote(plugin, cached, silent: true));
      }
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
      while (cached.playlistsByTag.length > 8) {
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

  Future<void> _openAllCategoriesDialog(
    InstalledPlugin plugin,
    RecommendTagsResult tags,
    TagItem? selectedTag,
  ) async {
    final p = PrismPalette.of(context);
    final chosen = await showDialog<TagItem>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Text(
              '全部分类',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: p.textPrimary,
              ),
            ),
            const Spacer(),
            IconButton(
              icon: Icon(Icons.close_rounded, size: 18, color: p.textMuted),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ],
        ),
        content: SizedBox(
          width: 600,
          height: 440,
          child: ListView.separated(
            itemCount: tags.groups.length,
            separatorBuilder: (_, __) => Divider(color: p.border, height: 24),
            itemBuilder: (_, i) {
              final g = tags.groups[i];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (g.title.isNotEmpty) ...[
                    Text(
                      g.title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: p.textMuted,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final tag in g.data)
                        PrismTagPill(
                          label: decodeHtmlEntities(tag.title),
                          selected: selectedTag?.id == tag.id &&
                              selectedTag?.title == tag.title,
                          onTap: () => Navigator.of(ctx).pop(tag),
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    if (chosen != null && mounted) {
      await _selectTag(plugin, chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final pluginsState = ref.watch(pluginsProvider);
    final candidates = pluginsState.enabledPlugins
        .where((pl) =>
            pl.meta.capabilities.canShowRecommendSheets ||
            pl.meta.capabilities.canShowTopLists)
        .toList();

    if (candidates.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.explore_outlined, size: 48, color: p.textMuted),
            const SizedBox(height: 12),
            Text(
              '请先在「音源与设置」中导入支持推荐或榜单的插件',
              style: TextStyle(fontSize: 13.5, color: p.textSecondary),
            ),
          ],
        ),
      );
    }

    final active = candidates
            .where((pl) => pl.id == _selectedPluginId)
            .firstOrNull ??
        candidates.first;
    final entry = _cache.putIfAbsent(active.id, () {
      final c = _DiscoverPluginCache();
      _hydrateFromDisk(active.id, c);
      return c;
    });

    if (_selectedPluginId != active.id && !_loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadForPlugin(active);
      });
    }

    final tags = entry.tags;
    final selectedTag = entry.selectedTag;
    final playlists = selectedTag != null
        ? (entry.playlistsByTag[_tagKey(selectedTag)] ?? const <RemoteEntity>[])
        : const <RemoteEntity>[];
    final topLists = entry.topLists;

    final tagChips = <TagItem>[
      ...?tags?.pinned,
      if (tags != null && tags.pinned.isEmpty)
        ...tags.groups.expand((g) => g.data).take(10),
    ];
    if (selectedTag != null &&
        !tagChips.any(
          (t) => t.id == selectedTag.id && t.title == selectedTag.title,
        )) {
      tagChips.add(selectedTag);
    }
    final hasAllGroups = tags != null && tags.groups.isNotEmpty;
    final canLoadMore = selectedTag != null &&
        entry.isEndByTag[_tagKey(selectedTag)] == false;

    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 32),
      children: [
        // Dedicated full-width source switcher row + refresh button
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: PrismSourceSwitcher(
                  labels: [
                    for (final pl in candidates)
                      friendlySourceLabel(pl.platform),
                  ],
                  selectedIndex: candidates
                      .indexWhere((pl) => pl.id == active.id)
                      .clamp(0, candidates.length - 1),
                  maxVisible: 7,
                  onChanged: (i) => _loadForPlugin(candidates[i]),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: '刷新推荐',
              child: SizedBox(
                width: 32,
                height: 32,
                child: IconButton(
                  padding: EdgeInsets.zero,
                  iconSize: 17,
                  style: IconButton.styleFrom(
                    minimumSize: const Size(32, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(Icons.refresh_rounded, color: p.textSecondary),
                  onPressed: () => _loadForPlugin(active, force: true),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        const _DesktopAuroraRadioBanner(),
        if (tagChips.isNotEmpty || hasAllGroups) ...[
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final tag in tagChips)
                PrismTagPill(
                  label: decodeHtmlEntities(tag.title),
                  selected: selectedTag?.id == tag.id &&
                      selectedTag?.title == tag.title,
                  onTap: () => _selectTag(active, tag),
                ),
              if (hasAllGroups)
                PrismTagPill(
                  label: '全部分类 ▾',
                  selected: false,
                  onTap: () =>
                      _openAllCategoriesDialog(active, tags, selectedTag),
                ),
            ],
          ),
        ],
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(_error!, style: const TextStyle(color: Color(0xFFFB7185))),
          ),
        if (_loading) ...[
          const SizedBox(height: 24),
          const PrismMediaGridSkeleton(count: 10, shrinkWrap: true),
        ] else ...[
          if (_loadingTag) ...[
            const SizedBox(height: 24),
            const PrismMediaGridSkeleton(count: 8, shrinkWrap: true),
          ] else if (playlists.isNotEmpty) ...[
            const SizedBox(height: 24),
            Text('推荐歌单',
                style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary)),
            const SizedBox(height: 14),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 180,
                childAspectRatio: 0.77,
                crossAxisSpacing: 18,
                mainAxisSpacing: 18,
              ),
              itemCount: playlists.length,
              itemBuilder: (context, i) => PrismMediaCard(
                title: playlists[i].title,
                artwork: playlists[i].artwork,
                onPlayTap: () => ref
                    .read(playbackProvider.notifier)
                    .playRemoteEntity(active, playlists[i], kind: 'playlist'),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => EntityDetailPage(
                      plugin: active,
                      entity: playlists[i],
                      kind: EntityDetailKind.playlist,
                    ),
                  ),
                ),
              ),
            ),
            if (canLoadMore) ...[
              const SizedBox(height: 18),
              Center(
                child: PrismButton(
                  label: _loadingMorePlaylists ? '加载中…' : '加载更多歌单',
                  compact: true,
                  onPressed: _loadingMorePlaylists
                      ? null
                      : () => _loadMorePlaylists(active, selectedTag),
                ),
              ),
            ],
          ],
          for (final group in topLists) ...[
            const SizedBox(height: 28),
            Text(group.title,
                style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary)),
            const SizedBox(height: 14),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 180,
                childAspectRatio: 0.77,
                crossAxisSpacing: 18,
                mainAxisSpacing: 18,
              ),
              itemCount: group.items.length,
              itemBuilder: (context, i) => PrismMediaCard(
                title: group.items[i].title,
                artwork: group.items[i].artwork,
                onPlayTap: () => ref
                    .read(playbackProvider.notifier)
                    .playRemoteEntity(active, group.items[i], kind: 'topList'),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => EntityDetailPage(
                      plugin: active,
                      entity: group.items[i],
                      kind: EntityDetailKind.topList,
                    ),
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

class _DesktopAuroraRadioBanner extends ConsumerWidget {
  const _DesktopAuroraRadioBanner();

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

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
          color: isActive ? p.accent.withValues(alpha: 0.5) : p.border,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: p.accent.withValues(alpha: p.isDark ? 0.22 : 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: isLoading
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: p.accent,
                    ),
                  )
                : Icon(Icons.radio_rounded, size: 20, color: p.accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '极光电台',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                    if (isActive) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: p.accent.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          isPlaying ? '漫游中' : '已暂停',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: p.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '基于收藏、历史与在线推荐智能 2:1 混播，临近队尾自动续曲',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: p.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (isActive) ...[
            PrismButton(
              label: '换一批',
              compact: true,
              onPressed: isLoading
                  ? null
                  : () => ref
                      .read(playbackProvider.notifier)
                      .refreshAuroraRadioUpcoming(),
            ),
            const SizedBox(width: 8),
          ],
          PrismButton(
            label: isActive ? (isPlaying ? '关闭电台' : '继续电台') : '开启电台',
            primary: !isActive || !isPlaying,
            compact: true,
            onPressed: isLoading
                ? null
                : () {
                    final notifier = ref.read(playbackProvider.notifier);
                    if (isActive && isPlaying) {
                      notifier.toggleAuroraRadio();
                    } else {
                      notifier.startAuroraRadio();
                    }
                  },
          ),
        ],
      ),
    );
  }
}
