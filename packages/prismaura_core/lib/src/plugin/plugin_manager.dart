import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../models/entities.dart';
import '../models/plugin_meta.dart';
import 'js_engine.dart';
import 'media_source_cache.dart';
import 'plugin_bridge.dart';
import 'semver.dart';

class _CloudCacheEntry {
  _CloudCacheEntry(this.value, this.expiresAtMs);
  final dynamic value;
  final int expiresAtMs;
}

class SubscriptionEntry {
  const SubscriptionEntry({
    required this.name,
    required this.url,
    this.version,
  });

  final String name;
  final String url;
  final String? version;
}

/// High-level host coordinator implementing MusicFree 1.0 + PrismAura Extension v1.
class PluginManager {
  PluginManager({
    required this.jsEngine,
    PluginHostBridge? bridge,
    Dio? httpClient,
    MediaSourceCache? mediaCache,
  })  : bridge = bridge ?? DioPluginHostBridge(),
        _http = httpClient ?? Dio(),
        mediaCache = mediaCache ?? MediaSourceCache();

  static const int maxPluginBytes = 1024 * 1024; // 1 MiB
  static const int maxSubscriptionBytes = 384 * 1024; // 384 KiB
  static const int maxSubscriptionEntries = 200;
  static const int maxEmptyPageContinues = 5;
  static const int maxCloudCacheEntries = 24;
  static const Duration cloudCacheTtl = Duration(minutes: 5);

  final JsEngine jsEngine;
  final PluginHostBridge bridge;
  final Dio _http;
  final MediaSourceCache mediaCache;

  final LinkedHashMap<String, _CloudCacheEntry> _cloudCache = LinkedHashMap();

  String computeSourceHash(String sourceCode) =>
      sha256.convert(utf8.encode(sourceCode)).toString();

  /// Validates and extracts [PluginMeta] in a stateless `describe` sandbox.
  Future<PluginMeta> describeSource(String sourceCode) async {
    final bytes = utf8.encode(sourceCode);
    if (bytes.isEmpty) throw ArgumentError('插件脚本不能为空');
    if (bytes.length > maxPluginBytes) {
      throw ArgumentError('插件脚本超过 1 MiB 上限');
    }
    return jsEngine.describe(sourceCode);
  }

  /// Downloads a plugin `.js` script from [url] (enforcing 1 MiB cap) and describes it.
  Future<({String sourceCode, String sourceHash, PluginMeta meta})>
      fetchAndDescribe(String url) async {
    final resp = await _http.get<List<int>>(
      url,
      options: Options(
        responseType: ResponseType.bytes,
        sendTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 20),
      ),
    );
    final bytes = resp.data ?? const <int>[];
    if (bytes.isEmpty) throw StateError('插件脚本为空');
    if (bytes.length > maxPluginBytes) {
      throw StateError('插件脚本超过 1 MiB 上限');
    }
    final sourceCode = utf8.decode(bytes, allowMalformed: true);
    final meta = await describeSource(sourceCode);
    return (
      sourceCode: sourceCode,
      sourceHash: computeSourceHash(sourceCode),
      meta: meta,
    );
  }

  /// Parses a MusicFree / PrismAura JSON subscription manifest (<= 384 KiB, 1..200 items).
  Future<List<SubscriptionEntry>> fetchSubscription(String url) async {
    final resp = await _http.get<List<int>>(
      url,
      options: Options(
        responseType: ResponseType.bytes,
        sendTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 20),
      ),
    );
    final bytes = resp.data ?? const <int>[];
    if (bytes.length > maxSubscriptionBytes) {
      throw StateError('订阅清单超过 384 KiB 上限');
    }
    final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    final list = decoded is Map ? decoded['plugins'] : decoded;
    if (list is! List || list.isEmpty) {
      throw StateError('订阅清单不包含任何插件条目');
    }
    final baseUri = Uri.tryParse(url);
    final entries = <SubscriptionEntry>[];
    for (final raw in list.take(maxSubscriptionEntries)) {
      if (raw is! Map) continue;
      final rawUrl = raw['url']?.toString().trim() ?? '';
      if (rawUrl.isEmpty) continue;
      final resolvedUrl = baseUri != null
          ? baseUri.resolve(rawUrl).toString()
          : rawUrl;
      entries.add(SubscriptionEntry(
        name: raw['name']?.toString().trim() ?? '',
        url: resolvedUrl,
        version: raw['version']?.toString().trim(),
      ));
    }
    if (entries.isEmpty) {
      throw StateError('订阅清单中没有有效的插件地址');
    }
    return entries;
  }

  /// Checks if an update from [existing] to [nextMeta] is permitted (SemVer guard).
  bool canUpgrade(InstalledPlugin existing, PluginMeta nextMeta) =>
      PluginVersion.isUpdateAllowed(existing.meta.version, nextMeta.version);

  void invalidatePluginCaches(String pluginId) {
    mediaCache.invalidatePlugin(pluginId);
    _cloudCache.removeWhere((k, _) => k.startsWith('$pluginId|'));
  }

  void clearCloudCache() => _cloudCache.clear();

  Future<dynamic> _invoke(
    InstalledPlugin plugin,
    String method,
    List<dynamic> args, {
    Duration timeout = const Duration(seconds: 35),
    bool background = false,
  }) {
    return jsEngine.invoke(
      pluginId: plugin.id,
      sourceCode: plugin.sourceCode,
      userVariables: plugin.userVariables,
      method: method,
      args: args,
      bridge: bridge,
      timeout: timeout,
      background: background,
    );
  }

  /// Searches a single plugin with empty-page auto-continue (max 5 pages / 35s).
  Future<PagedResult<dynamic>> search(
    InstalledPlugin plugin, {
    required String query,
    required String type, // music | artist | album | playlist
    int page = 1,
  }) async {
    final stopwatch = Stopwatch()..start();
    var currentPage = page;
    for (var attempt = 0; attempt < maxEmptyPageContinues; attempt++) {
      final remainingMs = 35000 - stopwatch.elapsedMilliseconds;
      if (remainingMs <= 1000) break;
      final raw = await _invoke(
        plugin,
        'search',
        [query, currentPage, type],
        timeout: Duration(milliseconds: remainingMs),
      );
      if (raw is! Map) {
        return const PagedResult(data: [], isEnd: true);
      }
      final isEnd = raw['isEnd'] is bool ? raw['isEnd'] as bool : true;
      final rawList = raw['data'] is List ? raw['data'] as List : const [];
      final items = <dynamic>[];
      for (final entry in rawList.take(100)) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        if (type == 'music') {
          items.add(MusicItem.fromPluginJson(plugin.id, map));
        } else {
          items.add(RemoteEntity.fromPluginJson(plugin.id, map));
        }
      }
      if (items.isNotEmpty || isEnd) {
        return PagedResult(
          data: items,
          isEnd: isEnd,
          nextPage: isEnd ? null : currentPage + 1,
        );
      }
      currentPage++;
    }
    return PagedResult(data: const [], isEnd: false, nextPage: currentPage);
  }

  /// Resolves audio stream with `MediaSource.maxAge` caching & quality fallback.
  Future<MediaSource?> getMediaSource(
    InstalledPlugin plugin,
    MusicItem song, {
    String preferredQuality = 'high',
    bool forceRefresh = false,
    bool background = false,
    bool Function()? isCancelled,
  }) async {
    final available = song.qualities.isNotEmpty
        ? song.qualities
        : (plugin.meta.supportedQualities.isNotEmpty
            ? plugin.meta.supportedQualities
            : QualityRanks.defaultQualities);
    final candidates = QualityRanks.fallbackChain(available, preferredQuality);

    final preferredKey = mediaCache.buildKey(
      pluginId: plugin.id,
      sourceHash: plugin.sourceHash,
      userVariables: plugin.userVariables,
      songKey: song.key,
      quality: preferredQuality,
    );
    if (!forceRefresh) {
      final directHit = mediaCache.get(preferredKey);
      if (directHit != null) return directHit;
    } else {
      mediaCache.invalidate(preferredKey);
    }

    Object? lastError;
    for (final quality in candidates) {
      if (isCancelled?.call() == true) return null;
      final cacheKey = mediaCache.buildKey(
        pluginId: plugin.id,
        sourceHash: plugin.sourceHash,
        userVariables: plugin.userVariables,
        songKey: song.key,
        quality: quality,
      );
      if (!forceRefresh) {
        final cached = mediaCache.get(cacheKey);
        if (cached != null) return cached;
      } else {
        mediaCache.invalidate(cacheKey);
      }

      try {
        final raw = await _invoke(
          plugin,
          'getMediaSource',
          [song.toPluginPayload(), quality],
          timeout: const Duration(seconds: 8),
          background: background,
        );
        if (isCancelled?.call() == true) return null;
        if (raw is Map) {
          final source = MediaSource.fromJson(
            Map<String, dynamic>.from(raw),
            quality: quality,
          );
          if (source.url.isNotEmpty) {
            mediaCache.put(cacheKey, source);
            // Also alias under preferredQuality so fallback hits cache on first check (0ms).
            if (cacheKey != preferredKey) {
              mediaCache.put(preferredKey, source);
            }
            return source;
          }
        }
      } catch (e) {
        if (isCancelled?.call() == true) return null;
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return null;
  }

  /// Fetches raw lyrics payload (`rawLrc`, `translation`, `romanization`, or structured `lines`).
  Future<Map<String, dynamic>?> getLyric(
    InstalledPlugin plugin,
    MusicItem song,
  ) async {
    final raw = await _invoke(
      plugin,
      'getLyric',
      [song.toPluginPayload()],
      background: true,
    );
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (song.rawLrc != null && song.rawLrc!.isNotEmpty) {
      return {'rawLrc': song.rawLrc};
    }
    return null;
  }

  Future<RecommendTagsResult> getRecommendTags(InstalledPlugin plugin) async {
    final raw = await _invoke(plugin, 'getRecommendPlaylistTags', const []);
    if (raw is! Map) return const RecommendTagsResult();
    final pinned = <TagItem>[];
    if (raw['pinned'] is List) {
      for (final item in raw['pinned'] as List) {
        if (item is Map) {
          final id = item['id']?.toString() ?? '';
          final title = decodeHtmlEntities(item['title']?.toString() ?? id);
          if (title.isNotEmpty) pinned.add(TagItem(id: id, title: title));
        }
      }
    }
    final groups = <TagGroup>[];
    if (raw['data'] is List) {
      for (final g in raw['data'] as List) {
        if (g is! Map) continue;
        final title = decodeHtmlEntities(g['title']?.toString() ?? '');
        final items = <TagItem>[];
        if (g['data'] is List) {
          for (final t in g['data'] as List) {
            if (t is Map) {
              final id = t['id']?.toString() ?? '';
              final tTitle = decodeHtmlEntities(t['title']?.toString() ?? id);
              if (tTitle.isNotEmpty) items.add(TagItem(id: id, title: tTitle));
            }
          }
        }
        if (items.isNotEmpty) groups.add(TagGroup(title: title, data: items));
      }
    }
    return RecommendTagsResult(pinned: pinned, groups: groups);
  }

  Future<PagedResult<RemoteEntity>> getRecommendPlaylists(
    InstalledPlugin plugin,
    TagItem tag, {
    int page = 1,
  }) async {
    final raw = await _invoke(
      plugin,
      'getRecommendPlaylistsByTag',
      [tag.toJson(), page],
    );
    if (raw is! Map) return const PagedResult(data: [], isEnd: true);
    final isEnd = raw['isEnd'] is bool ? raw['isEnd'] as bool : true;
    final items = (raw['data'] as List?)
            ?.whereType<Map>()
            .map((e) => RemoteEntity.fromPluginJson(
                plugin.id, Map<String, dynamic>.from(e)))
            .toList() ??
        const <RemoteEntity>[];
    return PagedResult(
      data: items,
      isEnd: isEnd,
      nextPage: isEnd ? null : page + 1,
    );
  }

  Future<List<TopListGroup>> getTopLists(InstalledPlugin plugin) async {
    final raw = await _invoke(plugin, 'getTopLists', const []);
    if (raw is! List) return const [];
    final groups = <TopListGroup>[];
    for (final g in raw) {
      if (g is! Map) continue;
      final title = g['title']?.toString() ?? '榜单';
      final items = (g['data'] as List?)
              ?.whereType<Map>()
              .map((e) => RemoteEntity.fromPluginJson(
                  plugin.id, Map<String, dynamic>.from(e)))
              .toList() ??
          const <RemoteEntity>[];
      if (items.isNotEmpty) groups.add(TopListGroup(title: title, items: items));
    }
    return groups;
  }

  Future<DetailPageResult> getTopListDetail(
    InstalledPlugin plugin,
    RemoteEntity topList, {
    int page = 1,
  }) async {
    final raw = await _invoke(
      plugin,
      'getTopListDetail',
      [topList.toPluginPayload(), page],
    );
    return _parseDetailResult(plugin.id, topList, raw, 'topListItem', page);
  }

  Future<DetailPageResult> getPlaylistInfo(
    InstalledPlugin plugin,
    RemoteEntity playlist, {
    int page = 1,
  }) async {
    final raw = await _invoke(
      plugin,
      'getPlaylistInfo',
      [playlist.toPluginPayload(), page],
    );
    if (raw is! Map) return const DetailPageResult(tracks: [], isEnd: true);
    final primary = raw['playlistItem'] is Map
        ? Map<String, dynamic>.from(raw['playlistItem'] as Map)
        : (raw['sheetItem'] is Map
            ? Map<String, dynamic>.from(raw['sheetItem'] as Map)
            : null);
    final entity = primary != null ? playlist.mergeSupplement(primary) : playlist;
    final tracks = (raw['musicList'] as List?)
            ?.take(200)
            .whereType<Map>()
            .map((e) =>
                MusicItem.fromPluginJson(plugin.id, Map<String, dynamic>.from(e)))
            .toList() ??
        const <MusicItem>[];
    final isEnd = raw['isEnd'] is bool ? raw['isEnd'] as bool : true;
    return DetailPageResult(
      tracks: tracks,
      isEnd: isEnd,
      entity: entity,
      nextPage: isEnd ? null : page + 1,
    );
  }

  Future<DetailPageResult> getAlbumInfo(
    InstalledPlugin plugin,
    RemoteEntity album, {
    int page = 1,
  }) async {
    final raw = await _invoke(
      plugin,
      'getAlbumInfo',
      [album.toPluginPayload(), page],
    );
    if (raw is! Map) return const DetailPageResult(tracks: [], isEnd: true);
    final primary = raw['albumItem'] is Map
        ? Map<String, dynamic>.from(raw['albumItem'] as Map)
        : null;
    final supplement = raw['albumInfo'] is Map
        ? Map<String, dynamic>.from(raw['albumInfo'] as Map)
        : null;
    final entity = (primary != null || supplement != null)
        ? album.mergeSupplement(primary, supplement: supplement)
        : album;
    final tracks = (raw['musicList'] as List?)
            ?.take(200)
            .whereType<Map>()
            .map((e) =>
                MusicItem.fromPluginJson(plugin.id, Map<String, dynamic>.from(e)))
            .toList() ??
        const <MusicItem>[];
    final isEnd = raw['isEnd'] is bool ? raw['isEnd'] as bool : true;
    return DetailPageResult(
      tracks: tracks,
      isEnd: isEnd,
      entity: entity,
      nextPage: isEnd ? null : page + 1,
    );
  }

  Future<PagedResult<dynamic>> getArtistWorks(
    InstalledPlugin plugin,
    RemoteEntity artist, {
    required String type, // music | album
    int page = 1,
  }) async {
    final raw = await _invoke(
      plugin,
      'getArtistWorks',
      [artist.toPluginPayload(), page, type],
    );
    if (raw is! Map) return const PagedResult(data: [], isEnd: true);
    final isEnd = raw['isEnd'] is bool ? raw['isEnd'] as bool : true;
    final limit = type == 'album' ? 60 : 200;
    final rawList = raw['data'] is List ? raw['data'] as List : const [];
    final items = rawList
        .take(limit)
        .whereType<Map>()
        .map((e) => type == 'music'
            ? MusicItem.fromPluginJson(plugin.id, Map<String, dynamic>.from(e))
            : RemoteEntity.fromPluginJson(
                plugin.id, Map<String, dynamic>.from(e)))
        .toList();
    return PagedResult(
      data: items,
      isEnd: isEnd,
      nextPage: isEnd ? null : page + 1,
    );
  }

  /// Imports a playlist or single track URL across candidate plugins (180s budget).
  Future<ImportPlaylistResult?> importByUrl(
    List<InstalledPlugin> plugins,
    String urlLike,
  ) async {
    for (final plugin in plugins) {
      if (!plugin.enabled) continue;
      if (plugin.meta.capabilities.importSheet) {
        try {
          final raw = await _invoke(
            plugin,
            'importPlaylist',
            [urlLike],
            timeout: const Duration(seconds: 180),
          );
          if (raw is List && raw.isNotEmpty) {
            final tracks = raw
                .take(5000)
                .whereType<Map>()
                .map((e) => MusicItem.fromPluginJson(
                    plugin.id, Map<String, dynamic>.from(e)))
                .toList();
            if (tracks.isNotEmpty) {
              return ImportPlaylistResult(tracks: tracks);
            }
          } else if (raw is Map && raw['musicList'] is List) {
            final tracks = (raw['musicList'] as List)
                .take(5000)
                .whereType<Map>()
                .map((e) => MusicItem.fromPluginJson(
                    plugin.id, Map<String, dynamic>.from(e)))
                .toList();
            if (tracks.isNotEmpty) {
              return ImportPlaylistResult(
                tracks: tracks,
                title: raw['title']?.toString(),
                artwork: raw['artwork']?.toString(),
                worksNum: (raw['worksNum'] as num?)?.toInt(),
              );
            }
          }
        } catch (_) {}
      }
      if (plugin.meta.capabilities.importItem) {
        try {
          final raw = await _invoke(plugin, 'importMusicItem', [urlLike]);
          if (raw is Map) {
            final track = MusicItem.fromPluginJson(
              plugin.id,
              Map<String, dynamic>.from(raw),
            );
            return ImportPlaylistResult(
              tracks: [track],
              title: track.title,
              artwork: track.artwork,
              worksNum: 1,
            );
          }
        } catch (_) {}
      }
    }
    return null;
  }

  /// Prism §4.3: MV source resolution.
  Future<MvSource?> getMvSource(
    InstalledPlugin plugin,
    MusicItem song, {
    String? quality,
  }) async {
    if (!plugin.meta.capabilities.mvSource || !song.hasMv) return null;
    final args = quality != null
        ? [song.toPluginPayload(), quality]
        : [song.toPluginPayload()];
    final raw = await _invoke(plugin, 'getMvSource', args);
    if (raw is! Map) return null;
    final mv = MvSource.fromJson(Map<String, dynamic>.from(raw));
    return mv.url.isEmpty ? null : mv;
  }

  /// Prism §4.5: Parallel hot search across plugins (8s budget each, interleaved, max 12).
  Future<List<HotSearchItem>> getHotSearch(
    List<InstalledPlugin> plugins,
    String type,
  ) async {
    final eligible = plugins
        .where((p) => p.enabled && p.meta.capabilities.hotSearch)
        .toList();
    if (eligible.isEmpty) return const [];

    final perPlugin = await Future.wait(eligible.map((p) async {
      try {
        final raw = await _invoke(
          p,
          'getHotSearch',
          [type],
          timeout: const Duration(seconds: 8),
        );
        if (raw is! List) return const <HotSearchItem>[];
        final list = <HotSearchItem>[];
        for (final item in raw) {
          if (item is String && item.trim().isNotEmpty) {
            list.add(HotSearchItem(pluginId: p.id, title: item.trim()));
          } else if (item is Map && item['title'] != null) {
            final title = item['title'].toString().trim();
            if (title.isEmpty) continue;
            list.add(HotSearchItem(
              pluginId: p.id,
              title: title,
              keyword: item['keyword']?.toString().trim(),
              artwork: item['artwork']?.toString().trim(),
              subtitle: item['subtitle']?.toString().trim(),
            ));
          }
        }
        return list;
      } catch (_) {
        return const <HotSearchItem>[];
      }
    }));

    // Interleave & deduplicate up to 12 items.
    final out = <HotSearchItem>[];
    final seen = <String>{};
    var idx = 0;
    while (out.length < 12) {
      var anyAdded = false;
      for (final bucket in perPlugin) {
        if (idx < bucket.length) {
          final candidate = bucket[idx];
          final key = candidate.keyword.toLowerCase();
          if (seen.add(key)) {
            out.add(candidate);
            if (out.length >= 12) break;
          }
          anyAdded = true;
        }
      }
      if (!anyAdded) break;
      idx++;
    }
    return out;
  }

  /// Prism §4.6: QR login session & polling.
  Future<ScanSession> getLoginSession(
    InstalledPlugin plugin, {
    String method = '',
  }) async {
    final raw = await _invoke(plugin, 'getLoginSession', [method]);
    if (raw is! Map) throw StateError('插件未返回有效的扫码会话');
    final session = ScanSession.fromJson(Map<String, dynamic>.from(raw));
    if (session.session.isEmpty) throw StateError('扫码会话标识为空');
    return session;
  }

  Future<ScanStatus> pollLoginStatus(
    InstalledPlugin plugin,
    String session,
  ) async {
    final raw = await _invoke(plugin, 'pollLoginStatus', [session]);
    if (raw is! Map) {
      return const ScanStatus(state: ScanPollState.failed, message: '轮询返回无效');
    }
    return ScanStatus.fromJson(Map<String, dynamic>.from(raw));
  }

  /// Prism §4.7: Display-only account info (never gates playback).
  Future<AccountInfo> getAccountInfo(InstalledPlugin plugin) async {
    try {
      final raw = await _invoke(plugin, 'getAccountInfo', const []);
      if (raw is! Map) return AccountInfo.unknown();
      return AccountInfo.fromJson(Map<String, dynamic>.from(raw));
    } catch (e) {
      return AccountInfo.unknown(e.toString());
    }
  }

  /// Prism §4.8: Cloud playlists / daily recommendations / personal radar
  /// with 5-minute in-memory LRU cache (max 24 groups, never persisted).
  Future<PagedResult<RemoteEntity>> getUserPlaylists(
    InstalledPlugin plugin, {
    int page = 1,
    bool forceRefresh = false,
  }) async {
    final key = '${plugin.id}|userPlaylists|$page';
    if (!forceRefresh) {
      final cached = _getCloudCache<PagedResult<RemoteEntity>>(key);
      if (cached != null) return cached;
    }
    final raw = await _invoke(plugin, 'getUserPlaylists', [page]);
    if (raw is! Map) return const PagedResult(data: [], isEnd: true);
    final isEnd = raw['isEnd'] is bool ? raw['isEnd'] as bool : true;
    final items = (raw['data'] as List?)
            ?.take(200)
            .whereType<Map>()
            .map((e) => RemoteEntity.fromPluginJson(
                plugin.id, Map<String, dynamic>.from(e)))
            .toList() ??
        const <RemoteEntity>[];
    final result = PagedResult(
      data: items,
      isEnd: isEnd,
      nextPage: isEnd ? null : page + 1,
    );
    _putCloudCache(key, result);
    return result;
  }

  Future<PagedResult<MusicItem>> getDailyRecommendations(
    InstalledPlugin plugin, {
    int page = 1,
    bool forceRefresh = false,
  }) async {
    final key = '${plugin.id}|dailyRecommend|$page';
    if (!forceRefresh) {
      final cached = _getCloudCache<PagedResult<MusicItem>>(key);
      if (cached != null) return cached;
    }
    final raw = await _invoke(plugin, 'getDailyRecommendations', [page]);
    if (raw is! Map) return const PagedResult(data: [], isEnd: true);
    final isEnd = raw['isEnd'] is bool ? raw['isEnd'] as bool : true;
    final items = (raw['data'] as List?)
            ?.take(200)
            .whereType<Map>()
            .map((e) =>
                MusicItem.fromPluginJson(plugin.id, Map<String, dynamic>.from(e)))
            .toList() ??
        const <MusicItem>[];
    final result = PagedResult(
      data: items,
      isEnd: isEnd,
      nextPage: isEnd ? null : page + 1,
    );
    _putCloudCache(key, result);
    return result;
  }

  /// Prism §4.8: Personal radar with first-screen preheat (>= 9 tracks, up to 3 pages).
  Future<PagedResult<MusicItem>> getPersonalRadar(
    InstalledPlugin plugin, {
    int page = 1,
    bool preheat = false,
    bool forceRefresh = false,
  }) async {
    final key = '${plugin.id}|personalRadar|$page|$preheat';
    if (!forceRefresh) {
      final cached = _getCloudCache<PagedResult<MusicItem>>(key);
      if (cached != null) return cached;
    }
    final collected = <MusicItem>[];
    final seen = <String>{};
    var currentPage = page;
    var isEnd = true;
    final maxLoops = preheat ? 3 : 1;

    for (var i = 0; i < maxLoops; i++) {
      final raw = await _invoke(plugin, 'getPersonalRadar', [currentPage]);
      if (raw is! Map) {
        isEnd = true;
        break;
      }
      isEnd = raw['isEnd'] is bool ? raw['isEnd'] as bool : true;
      final batch = (raw['data'] as List?)
              ?.take(200)
              .whereType<Map>()
              .map((e) => MusicItem.fromPluginJson(
                  plugin.id, Map<String, dynamic>.from(e)))
              .toList() ??
          const <MusicItem>[];
      for (final item in batch) {
        if (seen.add(item.key)) collected.add(item);
      }
      currentPage++;
      if (isEnd || !preheat || collected.length >= 9) break;
    }

    final result = PagedResult(
      data: collected,
      isEnd: isEnd,
      nextPage: isEnd ? null : currentPage,
    );
    _putCloudCache(key, result);
    return result;
  }

  DetailPageResult _parseDetailResult(
    String pluginId,
    RemoteEntity base,
    dynamic raw,
    String itemField,
    int page,
  ) {
    if (raw is! Map) return const DetailPageResult(tracks: [], isEnd: true);
    final primary = raw[itemField] is Map
        ? Map<String, dynamic>.from(raw[itemField] as Map)
        : null;
    final entity = primary != null ? base.mergeSupplement(primary) : base;
    final tracks = (raw['musicList'] as List?)
            ?.take(200)
            .whereType<Map>()
            .map((e) =>
                MusicItem.fromPluginJson(pluginId, Map<String, dynamic>.from(e)))
            .toList() ??
        const <MusicItem>[];
    final isEnd = raw['isEnd'] is bool ? raw['isEnd'] as bool : true;
    return DetailPageResult(
      tracks: tracks,
      isEnd: isEnd,
      entity: entity,
      nextPage: isEnd ? null : page + 1,
    );
  }

  T? _getCloudCache<T>(String key) {
    final entry = _cloudCache.remove(key);
    if (entry == null) return null;
    if (DateTime.now().millisecondsSinceEpoch >= entry.expiresAtMs) return null;
    _cloudCache[key] = entry;
    return entry.value is T ? entry.value as T : null;
  }

  void _putCloudCache(String key, dynamic value) {
    _cloudCache.remove(key);
    _cloudCache[key] = _CloudCacheEntry(
      value,
      DateTime.now().add(cloudCacheTtl).millisecondsSinceEpoch,
    );
    while (_cloudCache.length > maxCloudCacheEntries) {
      _cloudCache.remove(_cloudCache.keys.first);
    }
  }
}
