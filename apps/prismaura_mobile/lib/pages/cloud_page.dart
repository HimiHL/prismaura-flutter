import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../state/app_providers.dart';
import '../theme/aurora_themes.dart';
import '../widgets/media_card.dart';
import '../widgets/prism_tabs.dart';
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
  final PageController _sectionCtrl = PageController();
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

  @override
  void dispose() {
    _sectionCtrl.dispose();
    super.dispose();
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
        final res = await manager.getDailyRecommendations(current, forceRefresh: force);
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
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '当前没有支持云端歌单 / 每日推荐 / 私人雷达的已启用音源',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.textSecondary),
          ),
        ),
      );
    }
    final active =
        plugins.where((pl) => pl.id == _selectedPluginId).firstOrNull ?? plugins.first;
    if (_selectedPluginId != active.id && !_loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load(active);
      });
    }
    final bottom = PrismChrome.bottomOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('云端',
                  style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                      color: p.textPrimary)),
              const Spacer(),
              if (active.meta.capabilities.loginQr) ...[
                PrismButton(
                  icon: CupertinoIcons.qrcode,
                  label: '扫码登录',
                  compact: true,
                  onPressed: () async {
                    final ok = await showQrLogin(context, active);
                    if (ok == true && mounted) {
                      _cache.remove(active.id);
                      _load(active, force: true);
                    }
                  },
                ),
                const SizedBox(width: 6),
              ],
              PrismIconButton(
                icon: CupertinoIcons.refresh,
                size: 19,
                onPressed: () => _load(active, force: true),
              ),
            ],
          ),
          const SizedBox(height: 6),
          PrismSourceSwitcher(
            labels: [for (final pl in plugins) friendlySourceLabel(pl.platform)],
            selectedIndex:
                plugins.indexWhere((pl) => pl.id == active.id).clamp(0, plugins.length - 1),
            onChanged: (i) => _load(plugins[i]),
          ),
          const SizedBox(height: 4),
          PrismTabs(
            tabs: const ['账号歌单', '每日推荐', '私人雷达'],
            selectedIndex: _section,
            onChanged: (idx) {
              setState(() => _section = idx);
              if (_sectionCtrl.hasClients) {
                _sectionCtrl.animateToPage(
                  idx,
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                );
              }
              _load(active);
            },
          ),
          const SizedBox(height: 12),
          Expanded(
            child: PageView.builder(
              controller: _sectionCtrl,
              itemCount: 3,
              onPageChanged: (idx) {
                setState(() => _section = idx);
                _load(active);
              },
              itemBuilder: (context, idx) => _body(active, idx, p, bottom),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(
      InstalledPlugin plugin, int section, PrismPalette p, double bottom) {
    if (_loading && section == _section) {
      return section == 0
          ? const PrismMediaGridSkeleton()
          : const PrismTrackListSkeleton();
    }
    if (_error != null && section == _section) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(CupertinoIcons.cloud,
                    size: 40, color: p.textMuted.withValues(alpha: 0.45)),
                const SizedBox(height: 12),
                Text(prismErrorText(_error),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, color: p.textSecondary)),
                const SizedBox(height: 16),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (plugin.meta.capabilities.loginQr) ...[
                      PrismButton(
                        icon: CupertinoIcons.qrcode,
                        label: '扫码登录',
                        primary: true,
                        compact: true,
                        onPressed: () async {
                          final ok = await showQrLogin(context, plugin);
                          if (ok == true && mounted) {
                            _cache.remove(plugin.id);
                            _load(plugin, force: true);
                          }
                        },
                      ),
                      const SizedBox(width: 10),
                    ],
                    PrismButton(
                      label: '重试',
                      primary: !plugin.meta.capabilities.loginQr,
                      compact: true,
                      onPressed: () => _load(plugin, force: true),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }
    final entry = _cache[plugin.id];
    if (section == 0) {
      final list = entry?.userPlaylists ?? const <RemoteEntity>[];
      if (list.isEmpty) {
        return Padding(
          padding: EdgeInsets.only(bottom: bottom),
          child: Center(child: Text('暂无账号歌单', style: TextStyle(color: p.textMuted))),
        );
      }
      return GridView.builder(
        padding: EdgeInsets.only(bottom: bottom + 28),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 180,
          childAspectRatio: 0.76,
          crossAxisSpacing: 14,
          mainAxisSpacing: 16,
        ),
        itemCount: list.length,
        itemBuilder: (context, i) => PrismMediaCard(
          title: list[i].title,
          artwork: list[i].artwork,
          onPlayTap: () => ref
              .read(playbackProvider.notifier)
              .playRemoteEntity(plugin, list[i], kind: 'playlist'),
          onTap: () => pushInTab(
            context,
            EntityDetailPage(
              plugin: plugin,
              entity: list[i],
              kind: EntityDetailKind.playlist,
            ),
          ),
        ),
      );
    }
    final tracks = section == 1
        ? (entry?.dailyTracks ?? const <MusicItem>[])
        : (entry?.radarTracks ?? const <MusicItem>[]);
    final isRadar = section == 2;
    if (tracks.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Center(child: Text('暂无推荐曲目', style: TextStyle(color: p.textMuted))),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PrismButton(
          icon: CupertinoIcons.play_fill,
          label: isRadar ? '开启私人雷达 (${tracks.length}+)' : '播放每日推荐 (${tracks.length})',
          primary: true,
          compact: true,
          onPressed: () => ref.read(playbackProvider.notifier).playQueue(
                tracks,
                startIndex: 0,
                isPersonalRadar: isRadar,
                radarPluginId: isRadar ? plugin.id : null,
                radarNextPage: entry?.radarNextPage ?? 2,
                radarEnded: entry?.radarEnded ?? true,
              ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.only(bottom: bottom + 32),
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
              onPlayMv: () => pushFullScreen(context, MvPlayerPage(track: tracks[i])),
            ),
          ),
        ),
      ],
    );
  }
}
