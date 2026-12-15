import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/prism_ui.dart';
import '../widgets/qr_login_dialog.dart';
import '../widgets/track_tile.dart';
import 'entity_detail_page.dart';
import 'mv_player_page.dart';

class _CloudPluginCache {
  List<RemoteEntity>? userPlaylists;
  int userPlaylistsAtMs = 0;
  List<MusicItem>? dailyTracks;
  int dailyTracksAtMs = 0;
  List<MusicItem>? radarTracks;
  int radarTracksAtMs = 0;
  int radarNextPage = 2;
  bool radarEnded = true;
  bool hydrated = false;
}

class CloudPage extends ConsumerStatefulWidget {
  const CloudPage({super.key});

  @override
  ConsumerState<CloudPage> createState() => _CloudPageState();
}

class _CloudPageState extends ConsumerState<CloudPage> {
  static const int _playlistsTtlMs = 6 * 60 * 60 * 1000; // 6 hours
  static const int _dailyTtlMs = 30 * 60 * 1000; // 30 minutes

  String? _selectedPluginId;
  int _section = 0;
  final Map<String, _CloudPluginCache> _cache = {};
  bool _loading = false;
  String? _error;

  String _diskKey(String pluginId) => 'cloud_cache_v1_$pluginId';

  void _hydrateFromDisk(String pluginId, _CloudPluginCache entry) {
    if (entry.hydrated) return;
    entry.hydrated = true;
    final raw = ref.read(storageProvider).getKv(_diskKey(pluginId));
    if (raw == null || raw.isEmpty) return;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      if (map['userPlaylists'] is List) {
        entry.userPlaylists = (map['userPlaylists'] as List)
            .whereType<Map>()
            .map((e) => RemoteEntity.fromPluginJson(
                pluginId, Map<String, dynamic>.from(e)))
            .toList();
        entry.userPlaylistsAtMs =
            (map['userPlaylistsAtMs'] as num?)?.toInt() ?? 0;
      }
      if (map['dailyTracks'] is List) {
        entry.dailyTracks = (map['dailyTracks'] as List)
            .whereType<Map>()
            .map((e) => MusicItem.fromPluginJson(
                pluginId, Map<String, dynamic>.from(e)))
            .toList();
        entry.dailyTracksAtMs = (map['dailyTracksAtMs'] as num?)?.toInt() ?? 0;
      }
      if (map['radarTracks'] is List) {
        entry.radarTracks = (map['radarTracks'] as List)
            .whereType<Map>()
            .map((e) => MusicItem.fromPluginJson(
                pluginId, Map<String, dynamic>.from(e)))
            .toList();
        entry.radarTracksAtMs = (map['radarTracksAtMs'] as num?)?.toInt() ?? 0;
        entry.radarNextPage = (map['radarNextPage'] as num?)?.toInt() ?? 2;
        entry.radarEnded = map['radarEnded'] != false;
      }
    } catch (_) {}
  }

  void _persistToDisk(String pluginId, _CloudPluginCache entry) {
    try {
      final payload = <String, dynamic>{
        if (entry.userPlaylists != null) ...{
          'userPlaylists': entry.userPlaylists!
              .take(200)
              .map((e) => e.toPluginPayload())
              .toList(),
          'userPlaylistsAtMs': entry.userPlaylistsAtMs,
        },
        if (entry.dailyTracks != null) ...{
          'dailyTracks': entry.dailyTracks!
              .take(150)
              .map((e) => e.toPluginPayload())
              .toList(),
          'dailyTracksAtMs': entry.dailyTracksAtMs,
        },
        if (entry.radarTracks != null) ...{
          'radarTracks': entry.radarTracks!
              .take(150)
              .map((e) => e.toPluginPayload())
              .toList(),
          'radarTracksAtMs': entry.radarTracksAtMs,
          'radarNextPage': entry.radarNextPage,
          'radarEnded': entry.radarEnded,
        },
      };
      ref.read(storageProvider).setKv(_diskKey(pluginId), jsonEncode(payload));
    } catch (_) {}
  }

  Future<void> _load(InstalledPlugin plugin, {bool force = false}) async {
    final current = ref.read(pluginsProvider).byId(plugin.id) ?? plugin;
    final entry = _cache.putIfAbsent(current.id, () => _CloudPluginCache());
    _hydrateFromDisk(current.id, entry);
    final now = DateTime.now().millisecondsSinceEpoch;
    final hasFreshCache = switch (_section) {
      0 => entry.userPlaylists != null &&
          (now - entry.userPlaylistsAtMs) < _playlistsTtlMs,
      1 => entry.dailyTracks != null &&
          (now - entry.dailyTracksAtMs) < _dailyTtlMs,
      _ => entry.radarTracks != null &&
          (now - entry.radarTracksAtMs) < _dailyTtlMs,
    };
    if (!force && hasFreshCache) {
      setState(() {
        _selectedPluginId = current.id;
        _error = null;
        _loading = false;
      });
      return;
    }

    setState(() {
      _selectedPluginId = current.id;
      _loading = true;
      _error = null;
    });
    final manager = ref.read(pluginManagerProvider);
    try {
      final ts = DateTime.now().millisecondsSinceEpoch;
      if (_section == 0 && current.meta.capabilities.canShowUserPlaylists) {
        final res = await manager.getUserPlaylists(current, forceRefresh: force);
        entry.userPlaylists = res.data;
        entry.userPlaylistsAtMs = ts;
        _persistToDisk(current.id, entry);
      } else if (_section == 1 && current.meta.capabilities.dailyRecommend) {
        final res =
            await manager.getDailyRecommendations(current, forceRefresh: force);
        entry.dailyTracks = res.data;
        entry.dailyTracksAtMs = ts;
        _persistToDisk(current.id, entry);
      } else if (_section == 2 && current.meta.capabilities.personalRadar) {
        final res = await manager.getPersonalRadar(
          current,
          page: 1,
          preheat: true,
          forceRefresh: force,
        );
        entry.radarTracks = res.data;
        entry.radarTracksAtMs = ts;
        entry.radarNextPage = res.nextPage ?? 2;
        entry.radarEnded = res.isEnd;
        _persistToDisk(current.id, entry);
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    // Auto-reload CloudPage whenever the active plugin's credentials or login
    // account info change (including when logging in from SettingsPage).
    ref.listen<PluginsState>(pluginsProvider, (prev, next) {
      final id = _selectedPluginId;
      if (id == null || prev == null) return;
      final oldPl = prev.byId(id);
      final newPl = next.byId(id);
      if (newPl == null) return;
      final varsChanged =
          jsonEncode(oldPl?.userVariables ?? const {}) !=
              jsonEncode(newPl.userVariables);
      final becameLoggedIn =
          prev.accounts[id]?.status != AccountStatus.authenticated &&
              next.accounts[id]?.status == AccountStatus.authenticated;
      if ((varsChanged || becameLoggedIn) && !_loading) {
        _cache.remove(id);
        _load(newPl, force: true);
      }
    });
    final plugins = ref
        .watch(pluginsProvider)
        .enabledPlugins
        .where((pl) => pl.meta.capabilities.hasCloudFeatures)
        .toList();

    if (plugins.isEmpty) {
      return Center(
        child: Text('当前没有支持云端歌单 / 每日推荐 / 私人雷达的已启用音源',
            style: TextStyle(color: p.textSecondary)),
      );
    }

    final active = plugins
            .where((pl) => pl.id == _selectedPluginId)
            .firstOrNull ??
        plugins.first;
    if (_selectedPluginId != active.id && !_loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load(active);
      });
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('云端同步',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary)),
              const SizedBox(width: 24),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: PrismSourceSwitcher(
                    labels: [
                      for (final pl in plugins)
                        friendlySourceLabel(pl.platform),
                    ],
                    selectedIndex: plugins
                        .indexWhere((pl) => pl.id == active.id)
                        .clamp(0, plugins.length - 1),
                    onChanged: (i) => _load(plugins[i]),
                  ),
                ),
              ),
              if (active.meta.capabilities.loginQr) ...[
                const SizedBox(width: 10),
                PrismButton(
                  icon: Icons.qr_code_scanner_rounded,
                  label: '扫码登录',
                  compact: true,
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (_) => QrLoginDialog(plugin: active),
                    );
                    if (ok == true && mounted) {
                      _cache.remove(active.id);
                      _load(active, force: true);
                    }
                  },
                ),
              ],
              const SizedBox(width: 8),
              Tooltip(
                message: '刷新云端内容',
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
                    onPressed: () => _load(active, force: true),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          PrismPillTabs(
            tabs: const ['账号歌单', '每日推荐', '私人雷达'],
            selectedIndex: _section,
            onChanged: (idx) {
              setState(() => _section = idx);
              _load(active);
            },
          ),
          const SizedBox(height: 16),
          Expanded(
            child: _loading
                ? (_section == 0
                    ? const PrismMediaGridSkeleton(count: 10)
                    : const PrismTrackListSkeleton(count: 10))
                : _error != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Color(0xFFF59E0B))),
                            const SizedBox(height: 12),
                            PrismButton(
                              label: '重试',
                              primary: true,
                              onPressed: () => _load(active, force: true),
                            ),
                          ],
                        ),
                      )
                    : _buildBody(active, p),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(InstalledPlugin plugin, PrismPalette p) {
    final entry = _cache[plugin.id];
    if (_section == 0) {
      final list = entry?.userPlaylists ?? const <RemoteEntity>[];
      if (list.isEmpty) {
        return Center(
            child: Text('暂无账号歌单', style: TextStyle(color: p.textMuted)));
      }
      return GridView.builder(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 180,
          childAspectRatio: 0.77,
          crossAxisSpacing: 18,
          mainAxisSpacing: 18,
        ),
        itemCount: list.length,
        itemBuilder: (context, i) => PrismMediaCard(
          title: list[i].title,
          artwork: list[i].artwork,
          onPlayTap: () => ref
              .read(playbackProvider.notifier)
              .playRemoteEntity(plugin, list[i], kind: 'playlist'),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => EntityDetailPage(
                plugin: plugin,
                entity: list[i],
                kind: EntityDetailKind.playlist,
              ),
            ),
          ),
        ),
      );
    }

    final tracks = _section == 1
        ? (entry?.dailyTracks ?? const <MusicItem>[])
        : (entry?.radarTracks ?? const <MusicItem>[]);
    final isRadar = _section == 2;
    if (tracks.isEmpty) {
      return Center(
          child: Text('暂无推荐曲目', style: TextStyle(color: p.textMuted)));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: PrismButton(
            icon: Icons.play_arrow_rounded,
            label: isRadar
                ? '开启私人雷达无尽续播 (${tracks.length}+)'
                : '播放每日推荐 (${tracks.length})',
            primary: true,
            onPressed: () => ref.read(playbackProvider.notifier).playQueue(
                  tracks,
                  startIndex: 0,
                  isPersonalRadar: isRadar,
                  radarPluginId: isRadar ? plugin.id : null,
                  radarNextPage: entry?.radarNextPage ?? 2,
                  radarEnded: entry?.radarEnded ?? true,
                ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: tracks.length,
            itemBuilder: (context, i) => TrackTile(
              track: tracks[i],
              index: i,
              onTap: () => ref.read(playbackProvider.notifier).playQueue(
                    tracks,
                    startIndex: i,
                    isPersonalRadar: isRadar,
                    radarPluginId: isRadar ? plugin.id : null,
                    radarNextPage: entry?.radarNextPage ?? 2,
                    radarEnded: entry?.radarEnded ?? true,
                  ),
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
}
