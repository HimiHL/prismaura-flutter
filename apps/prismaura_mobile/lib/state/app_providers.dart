import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:prismaura_js_engine/prismaura_js_engine.dart';
import 'package:prismaura_player/prismaura_player.dart';
import 'package:prismaura_storage/prismaura_storage.dart';

import '../theme/aurora_themes.dart';

// --- Core singletons overridden in main() ---

final storageProvider = Provider<PrismauraStorage>((ref) {
  throw UnimplementedError('storageProvider must be overridden in main()');
});

final jsEngineProvider = Provider<JsEngine>((ref) {
  final engine = QuickJsPluginEngine();
  ref.onDispose(engine.dispose);
  return engine;
});

final pluginManagerProvider = Provider<PluginManager>((ref) {
  return PluginManager(jsEngine: ref.watch(jsEngineProvider));
});

final playerEngineProvider = Provider<PrismauraPlayerEngine>((ref) {
  final engine = PrismauraPlayerEngine();
  ref.onDispose(engine.dispose);
  return engine;
});

final audioDiskCacheProvider = Provider<AudioDiskCache>((ref) {
  final storage = ref.watch(storageProvider);
  final savedMb =
      (storage.loadSettings()['audioCacheMaxMb'] as num?)?.toInt() ?? 1024;
  final cache = AudioDiskCache(
    directoryProvider: () async {
      final base = await getApplicationCacheDirectory();
      return Directory('${base.path}${Platform.pathSeparator}audio_cache');
    },
    maxBytes: savedMb * 1024 * 1024,
  );
  unawaited(cache.ensureInitialized());
  ref.onDispose(cache.dispose);
  return cache;
});

// --- Theme & Preferences ---

class SettingsState {
  const SettingsState({
    this.themeId = AuroraThemeId.dark,
    this.preferredQuality = 'high',
    this.closeToTray = true,
    this.audioCacheMaxMb = 1024,
  });

  final AuroraThemeId themeId;
  final String preferredQuality;
  final bool closeToTray;
  final int audioCacheMaxMb;

  SettingsState copyWith({
    AuroraThemeId? themeId,
    String? preferredQuality,
    bool? closeToTray,
    int? audioCacheMaxMb,
  }) =>
      SettingsState(
        themeId: themeId ?? this.themeId,
        preferredQuality: preferredQuality ?? this.preferredQuality,
        closeToTray: closeToTray ?? this.closeToTray,
        audioCacheMaxMb: audioCacheMaxMb ?? this.audioCacheMaxMb,
      );
}

class SettingsNotifier extends StateNotifier<SettingsState> {
  SettingsNotifier(this._storage, this._diskCache) : super(_load(_storage));

  final PrismauraStorage _storage;
  final AudioDiskCache _diskCache;

  static SettingsState _load(PrismauraStorage storage) {
    final map = storage.loadSettings();
    final rawCacheMb = map['audioCacheMaxMb'];
    return SettingsState(
      themeId: AuroraThemeId.fromKey(map['theme']?.toString()),
      preferredQuality: map['quality']?.toString() ?? 'high',
      closeToTray: map['closeToTray'] is bool ? map['closeToTray'] as bool : true,
      audioCacheMaxMb:
          rawCacheMb is num ? rawCacheMb.toInt().clamp(0, 10240) : 1024,
    );
  }

  void _persist() {
    _storage.saveSettings({
      'theme': state.themeId.key,
      'quality': state.preferredQuality,
      'closeToTray': state.closeToTray,
      'audioCacheMaxMb': state.audioCacheMaxMb,
    });
  }

  void setTheme(AuroraThemeId id) {
    state = state.copyWith(themeId: id);
    _persist();
  }

  void setPreferredQuality(String quality) {
    state = state.copyWith(preferredQuality: quality);
    _persist();
  }

  void setCloseToTray(bool value) {
    state = state.copyWith(closeToTray: value);
    _persist();
  }

  Future<void> setAudioCacheMaxMb(int mb) async {
    final clamped = mb.clamp(0, 10240);
    state = state.copyWith(audioCacheMaxMb: clamped);
    _persist();
    await _diskCache.setMaxBytes(clamped * 1024 * 1024);
  }

  void reloadFromStorage() {
    state = _load(_storage);
    unawaited(_diskCache.setMaxBytes(state.audioCacheMaxMb * 1024 * 1024));
  }
}

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, SettingsState>((ref) {
  return SettingsNotifier(
    ref.watch(storageProvider),
    ref.watch(audioDiskCacheProvider),
  );
});

// --- Plugins & Subscriptions ---

class SubscriptionSyncProgress {
  const SubscriptionSyncProgress({
    required this.title,
    this.total = 0,
    this.completed = 0,
    this.succeeded = 0,
    this.failed = 0,
    this.currentName = '',
    this.finished = false,
    this.fatalError,
    this.failures = const [],
  });

  final String title;
  final int total;
  final int completed;
  final int succeeded;
  final int failed;
  final String currentName;
  final bool finished;
  final String? fatalError;
  final List<({String name, String error})> failures;

  double? get fraction => total > 0 ? (completed / total).clamp(0.0, 1.0) : null;

  SubscriptionSyncProgress copyWith({
    String? title,
    int? total,
    int? completed,
    int? succeeded,
    int? failed,
    String? currentName,
    bool? finished,
    String? fatalError,
    List<({String name, String error})>? failures,
  }) =>
      SubscriptionSyncProgress(
        title: title ?? this.title,
        total: total ?? this.total,
        completed: completed ?? this.completed,
        succeeded: succeeded ?? this.succeeded,
        failed: failed ?? this.failed,
        currentName: currentName ?? this.currentName,
        finished: finished ?? this.finished,
        fatalError: fatalError ?? this.fatalError,
        failures: failures ?? this.failures,
      );
}

class PluginsState {
  const PluginsState({
    this.plugins = const [],
    this.subscriptions = const [],
    this.accounts = const {},
    this.busy = false,
    this.syncProgress,
  });

  final List<InstalledPlugin> plugins;
  final List<PluginSubscription> subscriptions;
  final Map<String, AccountInfo> accounts;
  final bool busy;
  final SubscriptionSyncProgress? syncProgress;

  List<InstalledPlugin> get enabledPlugins =>
      plugins.where((p) => p.enabled).toList();

  InstalledPlugin? byId(String id) {
    for (final p in plugins) {
      if (p.id == id) return p;
    }
    return null;
  }

  PluginsState copyWith({
    List<InstalledPlugin>? plugins,
    List<PluginSubscription>? subscriptions,
    Map<String, AccountInfo>? accounts,
    bool? busy,
    SubscriptionSyncProgress? syncProgress,
    bool clearSyncProgress = false,
  }) =>
      PluginsState(
        plugins: plugins ?? this.plugins,
        subscriptions: subscriptions ?? this.subscriptions,
        accounts: accounts ?? this.accounts,
        busy: busy ?? this.busy,
        syncProgress:
            clearSyncProgress ? null : (syncProgress ?? this.syncProgress),
      );
}

class PluginsNotifier extends StateNotifier<PluginsState> {
  PluginsNotifier(this._storage, this._manager)
      : super(PluginsState(
          plugins: _storage.loadPlugins(),
          subscriptions: _storage.loadSubscriptions(),
        ));

  final PrismauraStorage _storage;
  final PluginManager _manager;
  final Random _random = Random.secure();
  final Set<String> _cancelledSyncIds = {};
  String? _activeSyncSubId;
  int _syncRunSeq = 0;

  String _newId(String prefix) =>
      '${prefix}_${DateTime.now().millisecondsSinceEpoch}_${_random.nextInt(9999)}';

  void _reload() {
    state = state.copyWith(
      plugins: _storage.loadPlugins(),
      subscriptions: _storage.loadSubscriptions(),
    );
  }

  void clearSyncProgress() {
    if (!state.busy && state.syncProgress != null) {
      state = state.copyWith(clearSyncProgress: true);
    }
  }

  /// Cancels any currently running subscription sync immediately.
  void cancelActiveSubscriptionSync() {
    final active = _activeSyncSubId;
    if (active != null) {
      _cancelledSyncIds.add(active);
      _activeSyncSubId = null;
    }
    _syncRunSeq++;
    if (state.busy || state.syncProgress != null) {
      state = state.copyWith(busy: false, clearSyncProgress: true);
    }
  }

  Future<InstalledPlugin> installFromSource(
    String sourceCode, {
    String installUrl = '',
    String? subscriptionId,
    bool manageBusy = true,
    bool Function()? isCancelled,
    PluginMeta? precomputedMeta,
  }) async {
    if (manageBusy) state = state.copyWith(busy: true);
    try {
      final meta = precomputedMeta ?? await _manager.describeSource(sourceCode);
      if (isCancelled?.call() == true) {
        throw StateError('同步已取消');
      }
      final hash = _manager.computeSourceHash(sourceCode);
      final existing = state.plugins
          .where((p) =>
              p.platform == meta.platform &&
              (subscriptionId == null || p.subscriptionId == subscriptionId))
          .firstOrNull;

      if (existing != null && !_manager.canUpgrade(existing, meta)) {
        throw StateError(
          '拒绝降级安装 ${meta.platform}：当前 ${existing.meta.version}，目标 ${meta.version}',
        );
      }

      final nextOrder = state.plugins.isEmpty
          ? 0
          : state.plugins.map((p) => p.order).reduce(max) + 1;
      final plugin = InstalledPlugin(
        id: existing?.id ?? _newId('plg'),
        meta: meta,
        sourceCode: sourceCode,
        sourceHash: hash,
        installUrl: installUrl.isNotEmpty
            ? installUrl
            : (existing?.installUrl ?? ''),
        subscriptionId: subscriptionId ?? existing?.subscriptionId,
        enabled: existing?.enabled ?? true,
        order: existing?.order ?? nextOrder,
        userVariables: existing?.userVariables ?? const {},
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      if (isCancelled?.call() == true) {
        throw StateError('同步已取消');
      }
      _storage.upsertPlugin(plugin);
      _manager.invalidatePluginCaches(plugin.id);
      _reload();
      return plugin;
    } finally {
      if (manageBusy) state = state.copyWith(busy: false);
    }
  }

  Future<InstalledPlugin> installFromUrl(
    String url, {
    String? subscriptionId,
    bool manageBusy = true,
    bool Function()? isCancelled,
  }) async {
    if (manageBusy) state = state.copyWith(busy: true);
    try {
      final fetched = await _manager.fetchAndDescribe(url.trim());
      if (isCancelled?.call() == true) {
        throw StateError('同步已取消');
      }
      return await installFromSource(
        fetched.sourceCode,
        installUrl: url.trim(),
        subscriptionId: subscriptionId,
        manageBusy: false,
        isCancelled: isCancelled,
        precomputedMeta: fetched.meta,
      );
    } finally {
      if (manageBusy) state = state.copyWith(busy: false);
    }
  }

  Future<({int succeeded, int failed})> addOrRefreshSubscription(
    String name,
    String url, {
    String? existingId,
  }) async {
    final cleanUrl = url.trim();
    final subTitle = name.trim().isEmpty
        ? (Uri.tryParse(cleanUrl)?.host.isNotEmpty == true
            ? Uri.parse(cleanUrl).host
            : '音源订阅')
        : name.trim();
    final subId = existingId ?? _newId('sub');
    final runSeq = ++_syncRunSeq;
    _cancelledSyncIds.remove(subId);
    _activeSyncSubId = subId;

    bool cancelled() =>
        _cancelledSyncIds.contains(subId) || runSeq != _syncRunSeq;

    var progress = SubscriptionSyncProgress(
      title: subTitle,
      currentName: '正在拉取订阅清单…',
    );
    state = state.copyWith(busy: true, syncProgress: progress);
    try {
      final entries = await _manager.fetchSubscription(cleanUrl);
      if (cancelled()) {
        return (succeeded: 0, failed: 0);
      }
      _storage.upsertSubscription(PluginSubscription(
        id: subId,
        name: subTitle,
        url: cleanUrl,
        lastCheckedAtMs: DateTime.now().millisecondsSinceEpoch,
      ));

      progress = progress.copyWith(total: entries.length);
      state = state.copyWith(syncProgress: progress);

      var ok = 0;
      var fail = 0;
      var completed = 0;
      final failures = <({String name, String error})>[];
      var nextIndex = 0;
      final activeLabels = <String>[];
      const maxConcurrency = 5;
      final workerCount = min(maxConcurrency, entries.length);

      void emitProgress() {
        if (cancelled()) return;
        final currentLabel = activeLabels.isEmpty
            ? ''
            : activeLabels.length == 1
                ? activeLabels.first
                : '${activeLabels.first} 等 ${activeLabels.length} 项';
        progress = progress.copyWith(
          currentName: currentLabel,
          completed: completed,
          succeeded: ok,
          failed: fail,
          failures: List.unmodifiable(failures),
        );
        state = state.copyWith(syncProgress: progress);
      }

      Future<void> worker() async {
        while (!cancelled()) {
          final i = nextIndex++;
          if (i >= entries.length) break;
          final entry = entries[i];
          final label = entry.name.trim().isNotEmpty
              ? entry.name.trim()
              : (Uri.tryParse(entry.url)?.pathSegments.lastOrNull ?? entry.url);
          activeLabels.add(label);
          emitProgress();
          try {
            await installFromUrl(
              entry.url,
              subscriptionId: subId,
              manageBusy: false,
              isCancelled: cancelled,
            );
            if (!cancelled()) ok++;
          } catch (e) {
            if (!cancelled()) {
              fail++;
              failures.add((name: label, error: '$e'));
            }
          } finally {
            activeLabels.remove(label);
            if (!cancelled()) {
              completed++;
              emitProgress();
            }
          }
        }
      }

      await Future.wait([
        for (var w = 0; w < workerCount; w++) worker(),
      ]);
      if (cancelled()) {
        return (succeeded: ok, failed: fail);
      }
      _reload();
      progress = progress.copyWith(
        finished: true,
        currentName: '',
      );
      state = state.copyWith(busy: false, syncProgress: progress);
      return (succeeded: ok, failed: fail);
    } catch (e) {
      if (!cancelled()) {
        state = state.copyWith(
          busy: false,
          syncProgress: progress.copyWith(
            finished: true,
            currentName: '',
            fatalError: '$e',
          ),
        );
      }
      rethrow;
    } finally {
      if (_activeSyncSubId == subId && runSeq == _syncRunSeq) {
        _activeSyncSubId = null;
      }
    }
  }

  void deleteSubscription(String subId) {
    _cancelledSyncIds.add(subId);
    if (_activeSyncSubId == subId) {
      _activeSyncSubId = null;
      _syncRunSeq++;
    }
    for (final p in state.plugins.where((e) => e.subscriptionId == subId)) {
      _manager.invalidatePluginCaches(p.id);
    }
    _storage.deleteSubscriptionAndPlugins(subId);
    state = state.copyWith(
      plugins: _storage.loadPlugins(),
      subscriptions: _storage.loadSubscriptions(),
      busy: _activeSyncSubId != null ? state.busy : false,
      clearSyncProgress: _activeSyncSubId == null,
    );
  }

  void setEnabled(String pluginId, bool enabled) {
    final target = state.byId(pluginId);
    if (target == null) return;
    _storage.upsertPlugin(target.copyWith(enabled: enabled));
    _manager.invalidatePluginCaches(pluginId);
    _reload();
  }

  void updateUserVariables(String pluginId, Map<String, String> variables) {
    final target = state.byId(pluginId);
    if (target == null) return;
    final merged = Map<String, String>.from(target.userVariables)
      ..addAll(variables);
    _storage.upsertPlugin(target.copyWith(userVariables: merged));
    _manager.invalidatePluginCaches(pluginId);
    _reload();
    refreshAccountInfo(pluginId);
  }

  void clearPluginCookies(String pluginId) {
    final engine = _manager.jsEngine;
    if (engine is QuickJsPluginEngine) {
      unawaited(engine.clearPluginCookies(pluginId));
    }
    final bridge = _manager.bridge;
    if (bridge is DioPluginHostBridge) {
      bridge.cookieStore.clearAll(pluginId);
    }
    _manager.invalidatePluginCaches(pluginId);
  }

  void deletePlugin(String pluginId) {
    clearPluginCookies(pluginId);
    _storage.deletePlugin(pluginId);
    _reload();
  }

  /// Reorders installed plugins and persists `sort_order` atomically.
  /// Expects `newIndex` already adjusted for removing `oldIndex` (as passed by `onReorderItem`).
  void reorderPlugins(int oldIndex, int newIndex) {
    final list = List<InstalledPlugin>.of(state.plugins);
    if (oldIndex < 0 || oldIndex >= list.length) return;
    final target = newIndex.clamp(0, list.length - 1);
    if (oldIndex == target) return;
    final moved = list.removeAt(oldIndex);
    list.insert(target, moved);
    final updated = [
      for (var i = 0; i < list.length; i++) list[i].copyWith(order: i),
    ];
    state = state.copyWith(plugins: updated);
    _storage.updatePluginOrders([for (final p in updated) p.id]);
  }

  Future<AccountInfo?> refreshAccountInfo(String pluginId) async {
    final target = state.byId(pluginId);
    if (target == null || !target.meta.capabilities.accountInfo) return null;
    final info = await _manager.getAccountInfo(target);
    state = state.copyWith(accounts: {...state.accounts, pluginId: info});
    return info;
  }
}

final pluginsProvider =
    StateNotifierProvider<PluginsNotifier, PluginsState>((ref) {
  return PluginsNotifier(
    ref.watch(storageProvider),
    ref.watch(pluginManagerProvider),
  );
});

// --- Library (Favorites, Playlists, History, Backup) ---

class LibraryState {
  const LibraryState({
    this.favorites = const [],
    this.playlists = const [],
    this.history = const [],
    this.searchHistory = const [],
  });

  final List<MusicItem> favorites;
  final List<LocalPlaylist> playlists;
  final List<MusicItem> history;
  final List<String> searchHistory;

  bool isFavorite(String key) => favorites.any((e) => e.key == key);
}

class LibraryNotifier extends StateNotifier<LibraryState> {
  LibraryNotifier(this._storage, this._manager) : super(_load(_storage));

  final PrismauraStorage _storage;
  final PluginManager _manager;

  static LibraryState _load(PrismauraStorage s) => LibraryState(
        favorites: s.loadFavorites(),
        playlists: s.loadPlaylists(),
        history: s.loadHistory(),
        searchHistory: s.loadSearchHistory(),
      );

  void _reload() => state = _load(_storage);

  void toggleFavorite(MusicItem track) {
    _storage.toggleFavorite(track);
    _reload();
  }

  void recordHistory(MusicItem track) {
    _storage.recordHistory(track);
    _reload();
  }

  void addSearchHistory(String q) {
    _storage.addSearchHistory(q);
    _reload();
  }

  void clearSearchHistory() {
    _storage.clearSearchHistory();
    _reload();
  }

  LocalPlaylist createPlaylist(String title, {List<MusicItem> tracks = const []}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final pl = LocalPlaylist(
      id: 'pl_$now',
      title: title.trim().isEmpty ? '新建歌单' : title.trim(),
      artwork: tracks.firstOrNull?.artwork,
      tracks: tracks,
      createdAtMs: now,
      updatedAtMs: now,
    );
    _storage.upsertPlaylist(pl);
    _reload();
    return pl;
  }

  void addTrackToPlaylist(String playlistId, MusicItem track) {
    final target = state.playlists.where((p) => p.id == playlistId).firstOrNull;
    if (target == null) return;
    if (target.tracks.any((t) => t.key == track.key)) return;
    _storage.upsertPlaylist(target.copyWith(
      tracks: [...target.tracks, track],
      artwork: target.artwork ?? track.artwork,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    ));
    _reload();
  }

  void removeTrackFromPlaylist(String playlistId, String trackKey) {
    final target = state.playlists.where((p) => p.id == playlistId).firstOrNull;
    if (target == null) return;
    _storage.upsertPlaylist(target.copyWith(
      tracks: target.tracks.where((t) => t.key != trackKey).toList(),
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    ));
    _reload();
  }

  void deletePlaylist(String playlistId) {
    _storage.deletePlaylist(playlistId);
    _reload();
  }

  Future<LocalPlaylist?> importPlaylistFromUrl(
    List<InstalledPlugin> plugins,
    String urlLike, {
    String? customTitle,
  }) async {
    final result = await _manager.importByUrl(plugins, urlLike.trim());
    if (result == null || result.tracks.isEmpty) return null;
    final title = (customTitle != null && customTitle.trim().isNotEmpty)
        ? customTitle.trim()
        : (result.title ?? '导入歌单');
    return createPlaylist(title, tracks: result.tracks);
  }

  String exportBackupJson() =>
      const JsonEncoder.withIndent('  ').convert(_storage.exportBackup().toJson());

  void importBackupJson(String jsonStr) {
    final decoded = jsonDecode(jsonStr) as Map<String, dynamic>;
    _storage.importBackup(LibraryBackup.fromJson(decoded));
    _manager.clearCloudCache();
    _reload();
  }
}

final libraryProvider =
    StateNotifierProvider<LibraryNotifier, LibraryState>((ref) {
  return LibraryNotifier(
    ref.watch(storageProvider),
    ref.watch(pluginManagerProvider),
  );
});

// --- Playback + Lyrics + Personal Radar Endless Continuation ---

class PlaybackState {
  const PlaybackState({
    this.queue = const [],
    this.currentIndex = -1,
    this.isPlaying = false,
    this.isBuffering = false,
    this.position = Duration.zero,
    this.buffered = Duration.zero,
    this.duration = Duration.zero,
    this.volume = 85,
    this.order = PlaybackOrder.sequential,
    this.activeQuality,
    this.lyrics = const [],
    this.lyricsLoading = false,
    this.lyricOffsetMs = 0,
    this.errorMessage,
    this.isPersonalRadar = false,
    this.isAuroraRadio = false,
    this.radioLoading = false,
    this.prefetchedTrackKeys = const {},
  });

  final List<MusicItem> queue;
  final int currentIndex;
  final bool isPlaying;
  final bool isBuffering;
  final Duration position;
  final Duration buffered;
  final Duration duration;
  final double volume;
  final PlaybackOrder order;
  final String? activeQuality;
  final List<LyricLine> lyrics;
  final bool lyricsLoading;
  final int lyricOffsetMs;
  final String? errorMessage;
  final bool isPersonalRadar;
  final bool isAuroraRadio;
  final bool radioLoading;
  final Set<String> prefetchedTrackKeys;

  MusicItem? get currentTrack =>
      currentIndex >= 0 && currentIndex < queue.length
          ? queue[currentIndex]
          : null;

  PlaybackState copyWith({
    List<MusicItem>? queue,
    int? currentIndex,
    bool? isPlaying,
    bool? isBuffering,
    Duration? position,
    Duration? buffered,
    Duration? duration,
    double? volume,
    PlaybackOrder? order,
    String? activeQuality,
    List<LyricLine>? lyrics,
    bool? lyricsLoading,
    int? lyricOffsetMs,
    String? errorMessage,
    bool clearError = false,
    bool? isPersonalRadar,
    bool? isAuroraRadio,
    bool? radioLoading,
    Set<String>? prefetchedTrackKeys,
  }) =>
      PlaybackState(
        queue: queue ?? this.queue,
        currentIndex: currentIndex ?? this.currentIndex,
        isPlaying: isPlaying ?? this.isPlaying,
        isBuffering: isBuffering ?? this.isBuffering,
        position: position ?? this.position,
        buffered: buffered ?? this.buffered,
        duration: duration ?? this.duration,
        volume: volume ?? this.volume,
        order: order ?? this.order,
        activeQuality: activeQuality ?? this.activeQuality,
        lyrics: lyrics ?? this.lyrics,
        lyricsLoading: lyricsLoading ?? this.lyricsLoading,
        lyricOffsetMs: lyricOffsetMs ?? this.lyricOffsetMs,
        errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
        isPersonalRadar: isPersonalRadar ?? this.isPersonalRadar,
        isAuroraRadio: isAuroraRadio ?? this.isAuroraRadio,
        radioLoading: radioLoading ?? this.radioLoading,
        prefetchedTrackKeys: prefetchedTrackKeys ?? this.prefetchedTrackKeys,
      );
}

class PlaybackNotifier extends StateNotifier<PlaybackState> {
  PlaybackNotifier(this._ref) : super(const PlaybackState()) {
    _init();
  }

  final Ref _ref;
  final QueueController _queue = QueueController();
  final AuroraRadioEngine _radioEngine = AuroraRadioEngine();
  final DynamicBufferController _bufferCtrl = DynamicBufferController(
    isDesktop: Platform.isWindows || Platform.isMacOS || Platform.isLinux,
  );
  int _prefetchGateEpoch = 0;
  bool _lastCanPrefetchNext = false;
  bool? _lastPausedReadAhead;
  int _lastBufferLogMs = 0;
  BufferStateMode? _lastLoggedMode;
  NetworkQualityTier? _lastLoggedTier;
  final List<StreamSubscription<dynamic>> _subs = [];
  bool _fetchingRadar = false;
  bool _fetchingRadio = false;
  int _radioPluginCursor = 0;
  int _radioConsecutiveSkips = 0;
  static const int _maxRadioConsecutiveSkips = 5;
  final Map<String, int> _radioConsecutiveFailures = {};
  List<String> _radioRecentFingerprints = [];
  static const String _radioRecentKvKey = 'aurora_radio_recent_v1';
  int _playToken = 0;
  int _handledCompleteToken = -1;
  String? _retriedErrorTrackKey;
  int _retriedErrorCount = 0;
  String? _failedQualitiesTrackKey;
  final Set<String> _failedQualities = {};
  String? _pendingOverrideQuality;
  bool _userPaused = false;
  bool _wasPlaying = false;
  bool _switching = false;
  bool _hasOpenedCurrentTrack = false;
  int _lastPositionUiMs = 0;
  int _lastBufferUiMs = 0;
  int _lastRepeatSeekMs = 0;
  int _trackOpenedAtMs = 0;
  int _lastPreEofRefreshToken = -1;
  int _lastProactiveRefreshToken = -1;
  int _lastProactiveRefreshMs = 0;
  bool _proactiveRefreshInFlight = false;
  String? _lastLyricTrackKey;
  Duration _expectedStartPos = Duration.zero;
  int _suppressBufferUntilMs = 0;
  // Ephemeral in-memory prefetch pool (max 6 adjacent tracks, 3 min TTL, never persisted).
  final Map<String, ({MediaSource source, int expiresAtMs})> _prefetchPool = {};
  final Map<String, Future<MediaSource?>> _inflightPrefetch = {};
  // Rapid next/prev must not stack plugin resolves. One resolve runs at a time
  // and superseded tokens are dropped before getMediaSource.
  bool _resolveActive = false;
  bool _pendingForceRefresh = false;
  Duration? _pendingResumePos;
  final Map<int, Completer<void>> _switchWaiters = {};
  Timer? _diskCacheTimer;
  bool _playingFromDiskCache = false;
  Timer? _networkRecoveryTimer;
  Timer? _bufferingStallTimer;
  Timer? _unexpectedPauseTimer;
  Timer? _positionStallTimer;
  Timer? _interruptionVerifyTimer;
  Duration _bufferingStallStartPos = Duration.zero;
  Duration _lastProgressPos = Duration.zero;
  bool _pendingNetworkRecovery = false;
  bool _pendingAllowDiskCache = true;
  String? _networkRecoveryTrackKey;
  Duration _networkRecoveryPos = Duration.zero;
  int _networkRecoveryAttempts = 0;
  static const List<int> _networkBackoffSeconds = [3, 6, 12, 20];
  static const Duration _bufferingStallTimeout = Duration(seconds: 10);
  static const Duration _unexpectedPauseConfirmDelay =
      Duration(milliseconds: 1500);
  static const Duration _positionStallTimeout = Duration(seconds: 8);

  PrismauraPlayerEngine get _player => _ref.read(playerEngineProvider);
  PluginManager get _manager => _ref.read(pluginManagerProvider);
  PrismauraStorage get _storage => _ref.read(storageProvider);
  AudioDiskCache? _cachedDiskCache;
  AudioDiskCache get _diskCache {
    final cached = _cachedDiskCache;
    if (cached != null) return cached;
    final resolved = _ref.read(audioDiskCacheProvider);
    _cachedDiskCache = resolved;
    return resolved;
  }

  void _init() {
    final savedVol = double.tryParse(_storage.getKv('playback_volume') ?? '');
    if (savedVol != null && savedVol.isFinite) {
      final clamped = savedVol.clamp(0.0, 100.0);
      state = state.copyWith(volume: clamped);
      unawaited(_player.setVolume(clamped));
    }

    _loadRadioRecent();

    final snapshot = _storage.loadResumeSnapshot();
    if (snapshot != null && snapshot.tracks.isNotEmpty) {
      _queue.restoreSnapshot(snapshot);
      state = state.copyWith(
        queue: _queue.tracks,
        currentIndex: _queue.currentIndex,
        order: _queue.order,
        position: Duration(milliseconds: snapshot.positionMs),
        duration: _queue.currentTrack?.duration ?? Duration.zero,
        isPersonalRadar: _queue.isPersonalRadar,
        isAuroraRadio: _queue.isAuroraRadio,
      );
      _syncPlayerRepeatMode();
      // Silently warm up restored current track + next 3 / prev 2 on background Isolate!
      unawaited(_warmupRestoredQueue(_playToken));
    }

    _subs.add(_player.playingStream.listen((playing) {
      if (_switching) {
        // Never swallow playing=true from the newly opened track; only ignore
        // trailing playing=false from the previous track while switching.
        if (playing && !_userPaused) {
          _wasPlaying = true;
          state = state.copyWith(isPlaying: true, isBuffering: false);
        }
        return;
      }
      final stoppedNaturally = _wasPlaying && !playing && !_userPaused;
      _wasPlaying = playing;
      if (playing) {
        _cancelBufferingStallWatchdog();
        _cancelUnexpectedPauseWatchdog();
      } else {
        _cancelPositionStallWatchdog();
      }
      state = state.copyWith(
        isPlaying: playing,
        isBuffering: playing ? false : state.isBuffering,
      );
      final curTrack = _queue.currentTrack;
      if (curTrack != null) {
        _applyBufferDecision(_bufferCtrl.onProgress(
          trackKey: curTrack.key,
          isPlaying: playing,
        ));
      }
      if (stoppedNaturally && state.position.inSeconds >= 3) {
        final dur = state.duration;
        final nearEnd = dur > Duration.zero &&
            state.position >= dur - const Duration(milliseconds: 1500);
        if (nearEnd) {
          _onTrackEnded();
        } else if (!_playingFromDiskCache) {
          // Mid-track unexpected pause (e.g. expired QQ vkey returning 403 or
          // silent CDN drop where libmpv stops without emitting error/completed).
          _armUnexpectedPauseWatchdog();
        }
      }
    }));
    _subs.add(_player.bufferingStream.listen((buffering) {
      if (buffering &&
          DateTime.now().millisecondsSinceEpoch < _suppressBufferUntilMs) {
        return;
      }
      state = state.copyWith(isBuffering: buffering);
      if (buffering) {
        final curTrack = _queue.currentTrack;
        if (curTrack != null && !_playingFromDiskCache && _hasOpenedCurrentTrack) {
          _applyBufferDecision(_bufferCtrl.onStall(curTrack.key));
        }
        _cancelPositionStallWatchdog();
        _armBufferingStallWatchdog();
      } else {
        _cancelBufferingStallWatchdog();
      }
    }));
    _subs.add(_player.networkSampleStream.listen((sample) {
      if (_switching || _playingFromDiskCache) return;
      _applyBufferDecision(_bufferCtrl.onNetworkSample(
        trackKey: sample.trackKey,
        bytesPerSec: sample.bytesPerSec,
        bytesDelta: sample.bytesDelta,
        ttfbMs: sample.ttfbMs,
        totalTrackBytes: sample.totalTrackBytes,
      ));
    }));
    _subs.add(_player.positionStream.listen((pos) {
      if (_switching) return;
      final now = DateTime.now().millisecondsSinceEpoch;

      // Reject stale position ticks from the previous track for 700ms after opening
      // a new track from 0:00 (prevents "4:12 / 4:59" position bleed on track switch).
      if (_expectedStartPos == Duration.zero &&
          now - _trackOpenedAtMs < 700 &&
          pos > const Duration(seconds: 3)) {
        return;
      }

      // 15s before EOF: ensure the +1 next track has a fresh (<35s old) signed URL
      // so short-TTL CDNs like kuwo.cn (60s expiry) never fail with "Error decoding audio."!
      if (_queue.order != PlaybackOrder.repeatOne &&
          state.isPlaying &&
          state.duration > const Duration(seconds: 25) &&
          pos >= state.duration - const Duration(seconds: 15) &&
          _lastPreEofRefreshToken != _playToken) {
        _lastPreEofRefreshToken = _playToken;
        unawaited(_refreshImmediateNextIfStale(_playToken));
      }

      if (_bufferingStallTimer != null &&
          (pos - _bufferingStallStartPos).abs() >= const Duration(seconds: 1)) {
        _cancelBufferingStallWatchdog();
      }
      if ((pos - _lastProgressPos).abs() >= const Duration(milliseconds: 500)) {
        _lastProgressPos = pos;
        if (state.isPlaying && !state.isBuffering && !_playingFromDiskCache) {
          _armPositionStallWatchdog();
        }
      }

      // Throttle UI state updates to ~4Hz (250ms) to keep CPU flat & near-0%
      // (WordLyricView uses its own local wall-clock 60fps interpolation).
      // Zero SQLite writes during continuous playback; snapshots persist on
      // track switch, pause, order change, and app quit.
      if (now - _lastPositionUiMs >= 250 ||
          (pos - state.position).abs() >= const Duration(seconds: 1)) {
        _lastPositionUiMs = now;
        state = state.copyWith(position: pos);
        final curTrack = _queue.currentTrack;
        if (curTrack != null && !_playingFromDiskCache) {
          _applyBufferDecision(_bufferCtrl.onProgress(
            trackKey: curTrack.key,
            position: pos,
          ));
        }
      }
    }));
    _subs.add(_player.bufferStream.listen((buf) {
      if (_switching) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastBufferUiMs < 1000 &&
          (buf - state.buffered).abs() < const Duration(seconds: 2)) {
        return;
      }
      _lastBufferUiMs = now;
      state = state.copyWith(buffered: buf);
      final curTrack = _queue.currentTrack;
      if (curTrack != null && !_playingFromDiskCache) {
        _applyBufferDecision(_bufferCtrl.onProgress(
          trackKey: curTrack.key,
          buffered: buf,
        ));
      }
    }));
    _subs.add(_player.durationStream.listen((dur) {
      if (_switching) return;
      if (dur > Duration.zero) {
        state = state.copyWith(duration: dur);
      } else if (_wasPlaying && !_userPaused && state.position.inSeconds >= 3) {
        // libmpv resets duration to 0:00 on EOF for some streams; treat as natural completion.
        _onTrackEnded();
      }
    }));
    _subs.add(_player.volumeStream.listen((vol) {
      state = state.copyWith(volume: vol);
    }));
    _subs.add(_player.errorStream.listen((err) {
      final msg = err.trim();
      if (msg.isEmpty) return;
      // Ignore benign FFmpeg AVERROR_EXIT (0xdfb9b0bb) emitted when libmpv
      // aborts an in-flight TCP read on track switch / seek, or teardown noise.
      if (_switching ||
          msg.contains('0xdfb9b0bb') ||
          msg.contains('AVERROR_EXIT')) {
        debugPrint('[PrismAura Playback] ignored benign mpv abort: $msg');
        return;
      }
      debugPrint('[PrismAura Playback] player error: $msg');
      // If a proxy upstream socket dropped/timed out while libmpv still has
      // plenty of audio buffered in RAM and is actively playing, do NOT interrupt
      // playback immediately; watchdogs will seamlessly recover if it ever stalls.
      // When the error is a signature expiry (401/403/410), silently re-sign in
      // the background right away and hot-swap the active proxy session!
      if (msg.startsWith('Proxy upstream error') &&
          state.isPlaying &&
          !state.isBuffering &&
          state.buffered > state.position + const Duration(seconds: 5)) {
        debugPrint(
          '[PrismAura Playback] ignoring premature proxy error while RAM buffer is healthy (${state.buffered.inSeconds}s vs ${state.position.inSeconds}s)',
        );
        final isAuthExpiry = msg.contains('(401)') ||
            msg.contains('(403)') ||
            msg.contains('(410)');
        final activeTrack = _queue.currentTrack;
        if (isAuthExpiry && activeTrack != null) {
          unawaited(_proactivelyRefreshCurrentUrl(
            _playToken,
            activeTrack,
            state.activeQuality ?? _ref.read(settingsProvider).preferredQuality,
          ));
        }
        return;
      }
      final cur = _queue.currentTrack;
      // Auto-heal expired cached signed URLs at most ONCE per track (never infinite loop!).
      if (cur != null) {
        if (_retriedErrorTrackKey != cur.key) {
          _retriedErrorTrackKey = cur.key;
          _retriedErrorCount = 0;
        }
        if (_retriedErrorCount < 1) {
          _retriedErrorCount++;
          debugPrint('[PrismAura Playback] retrying once with forceRefresh=true');
          unawaited(_playCurrent(
            forceRefresh: true,
            resumePos: state.position,
            overrideQuality: state.activeQuality,
            isNetworkRetry: true,
          ));
          return;
        }
        // If libmpv failed to open/decode the resolved stream (e.g. broken/403
        // high-quality QMC2/FLAC URL), automatically step down to the next lower quality!
        if (_failedQualitiesTrackKey != cur.key) {
          _failedQualitiesTrackKey = cur.key;
          _failedQualities.clear();
        }
        final curQuality =
            state.activeQuality ?? _ref.read(settingsProvider).preferredQuality;
        _failedQualities.add(curQuality.toLowerCase());
        final plugin = _ref.read(pluginsProvider).byId(cur.pluginId);
        final available = cur.qualities.isNotEmpty
            ? cur.qualities
            : (plugin != null && plugin.meta.supportedQualities.isNotEmpty
                ? plugin.meta.supportedQualities
                : QualityRanks.defaultQualities);
        final nextQuality = QualityRanks.nextLowerQuality(
          available,
          curQuality,
          excluded: _failedQualities,
        );
        if (nextQuality != null) {
          _retriedErrorCount = 0;
          debugPrint(
            '[PrismAura Playback] stream failed at "$curQuality" -> auto-downgrading to "$nextQuality"',
          );
          unawaited(_playCurrent(
            forceRefresh: true,
            resumePos: state.position,
            overrideQuality: nextQuality,
            isNetworkRetry: true,
          ));
          return;
        }
        if (!_userPaused) {
          _scheduleNetworkRecovery(resumePos: state.position);
        }
      }
      state = state.copyWith(
        isBuffering: false,
        errorMessage: '播放器错误：$msg',
      );
    }));
    _subs.add(_player.completedStream.listen((completed) {
      if (_switching) return;
      if (completed) {
        final dur = state.duration;
        final pos = state.position;
        final isPrematureRemoteEof = !_playingFromDiskCache &&
            !_userPaused &&
            dur > const Duration(seconds: 15) &&
            pos > const Duration(seconds: 2) &&
            pos < dur - const Duration(seconds: 8);
        if (isPrematureRemoteEof) {
          debugPrint(
            '[PrismAura Playback] premature remote EOF at ${pos.inSeconds}s/${dur.inSeconds}s -> scheduling network recovery',
          );
          _wasPlaying = false;
          state = state.copyWith(isPlaying: false, isBuffering: true);
          _scheduleNetworkRecovery(resumePos: pos);
          return;
        }
        _onTrackEnded();
      }
    }));
  }

  void _onTrackEnded() {
    if (_queue.order == PlaybackOrder.repeatOne) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastRepeatSeekMs < 800) return;
      _lastRepeatSeekMs = now;
      if (_queue.currentTrack == null) return;
      // Re-open cleanly at 0:00: if disk cache finished while playing, this
      // immediately hands off to the local file for zero-network C-level looping;
      // otherwise it cleanly restarts without ever stalling at EOF.
      debugPrint('[PrismAura Playback] repeatOne EOF -> clean restart');
      unawaited(_playCurrent(resumePos: Duration.zero));
      return;
    }
    if (_handledCompleteToken == _playToken) return;
    _handledCompleteToken = _playToken;
    debugPrint('[PrismAura Playback] track ended -> auto next');
    unawaited(next(userInitiated: false));
  }

  void _saveSnapshot() {
    _storage.saveResumeSnapshot(
      _queue.toSnapshot(positionMs: state.position.inMilliseconds),
    );
  }

  Future<void> playQueue(
    List<MusicItem> tracks, {
    int startIndex = 0,
    bool isPersonalRadar = false,
    bool isAuroraRadio = false,
    String? radarPluginId,
    int radarNextPage = 2,
    bool radarEnded = false,
  }) async {
    if (tracks.isEmpty) return;
    _queue.setQueue(
      tracks,
      startIndex: startIndex,
      isPersonalRadar: isPersonalRadar,
      isAuroraRadio: isAuroraRadio,
      radarPluginId: radarPluginId,
      radarNextPage: radarNextPage,
      radarEnded: radarEnded,
    );
    await _playCurrent();
  }

  void _loadRadioRecent() {
    try {
      final raw = _storage.getKv(_radioRecentKvKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        _radioRecentFingerprints = decoded
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList();
      }
    } catch (_) {}
  }

  void _recordRadioPlayed(MusicItem track) {
    if (!_queue.isAuroraRadio) return;
    _radioRecentFingerprints =
        AuroraRadioEngine.recordPlayed(_radioRecentFingerprints, track);
    try {
      _storage.setKv(_radioRecentKvKey, jsonEncode(_radioRecentFingerprints));
    } catch (_) {}
  }

  List<MusicItem> _collectFamiliarPool() {
    final lib = _ref.read(libraryProvider);
    final pluginsState = _ref.read(pluginsProvider);
    final enabledById = {
      for (final p in pluginsState.enabledPlugins) p.id: p,
    };
    final enabledByPlatform = <String, InstalledPlugin>{};
    for (final p in pluginsState.enabledPlugins) {
      final key = p.platform.trim().toLowerCase();
      if (key.isNotEmpty) enabledByPlatform.putIfAbsent(key, () => p);
    }

    bool canPlay(InstalledPlugin p) {
      if (p.meta.capabilities.media) return true;
      return pluginsState.enabledPlugins
          .any((lx) => lx.meta.supportsLxPlatform(p.platform));
    }

    final raw = <MusicItem>[
      ...lib.favorites,
      ...lib.history,
      for (final pl in lib.playlists) ...pl.tracks,
    ];
    final pool = <MusicItem>[];
    for (final item in raw) {
      final direct = enabledById[item.pluginId];
      if (direct != null) {
        if (canPlay(direct)) pool.add(item);
        continue;
      }
      // If user deleted & re-imported a subscription, rebind old pluginId by platform name.
      final rawPlat = item.raw['platform']?.toString().trim().toLowerCase() ?? '';
      final rebound = rawPlat.isNotEmpty ? enabledByPlatform[rawPlat] : null;
      if (rebound != null && canPlay(rebound)) {
        pool.add(item.copyWith(pluginId: rebound.id));
      } else if (item.url != null && item.url!.isNotEmpty) {
        pool.add(item);
      }
    }
    return pool;
  }

  /// Fetches discovery tracks from at most 2 enabled plugins per batch within a
  /// strict shared network budget. Reuses cached Discover playlists/topLists
  /// from SQLite KV whenever available to eliminate redundant network round-trips.
  Future<List<MusicItem>> _fetchAuroraRadioDiscovery({
    Duration budget = AuroraRadioEngine.discoveryNetworkBudget,
  }) async {
    final plugins = _ref
        .read(pluginsProvider)
        .enabledPlugins
        .where((p) =>
            p.meta.capabilities.media &&
            (_radioConsecutiveFailures[p.id] ?? 0) < 2 &&
            (p.meta.capabilities.personalRadar ||
                p.meta.capabilities.topLists ||
                p.meta.capabilities.canShowRecommendSheets))
        .toList();
    if (plugins.isEmpty) return const [];

    // Sample at most 2 plugins round-robin per batch to keep CPU/network lean.
    final sampleCount = min(2, plugins.length);
    final selected = <InstalledPlugin>[];
    for (var i = 0; i < sampleCount; i++) {
      selected.add(plugins[(_radioPluginCursor + i) % plugins.length]);
    }
    _radioPluginCursor = (_radioPluginCursor + sampleCount) % plugins.length;

    final deadline = DateTime.now().add(budget);
    final results = await Future.wait(
      selected.map((plugin) => _fetchDiscoveryFromPlugin(plugin, deadline)),
    );
    return [for (final list in results) ...list];
  }

  Future<List<MusicItem>> _fetchDiscoveryFromPlugin(
    InstalledPlugin plugin,
    DateTime deadline,
  ) async {
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) return Duration.zero;
      return left > const Duration(seconds: 5)
          ? const Duration(seconds: 5)
          : left;
    }

    try {
      final left1 = remaining();
      if (left1 <= Duration.zero) return const [];

      // 1. Prefer personal radar if supported (1 single lightweight RPC).
      if (plugin.meta.capabilities.personalRadar) {
        final radar = await _manager
            .getPersonalRadar(plugin, page: 1)
            .timeout(left1);
        if (radar.data.isNotEmpty) {
          _radioConsecutiveFailures[plugin.id] = 0;
          return radar.data;
        }
      }

      // 2. Reuse cached Discover playlists/topLists from SQLite KV (0 list RPCs!).
      RemoteEntity? picked;
      String pickedKind = 'playlist';
      final cachedRaw = _storage.getKv('discover_cache_v1_${plugin.id}');
      if (cachedRaw != null && cachedRaw.isNotEmpty) {
        try {
          final map = jsonDecode(cachedRaw) as Map<String, dynamic>;
          final candidates = <({RemoteEntity entity, String kind})>[];
          final pls = (map['playlists'] as List?)?.whereType<Map>() ?? const [];
          for (final raw in pls.take(6)) {
            candidates.add((
              entity: RemoteEntity.fromPluginJson(
                  plugin.id, Map<String, dynamic>.from(raw)),
              kind: 'playlist',
            ));
          }
          final topGroups =
              (map['topLists'] as List?)?.whereType<Map>() ?? const [];
          for (final g in topGroups.take(2)) {
            final items = (g['items'] as List?)?.whereType<Map>() ?? const [];
            for (final raw in items.take(4)) {
              candidates.add((
                entity: RemoteEntity.fromPluginJson(
                    plugin.id, Map<String, dynamic>.from(raw)),
                kind: 'topList',
              ));
            }
          }
          if (candidates.isNotEmpty) {
            final chosen =
                candidates[Random().nextInt(candidates.length)];
            picked = chosen.entity;
            pickedKind = chosen.kind;
          }
        } catch (_) {}
      }

      // 3. Fallback: fetch topLists once if no Discover cache exists yet.
      if (picked == null && plugin.meta.capabilities.topLists) {
        final left2 = remaining();
        if (left2 <= Duration.zero) return const [];
        final groups = await _manager.getTopLists(plugin).timeout(left2);
        final flat = [for (final g in groups) ...g.items];
        if (flat.isNotEmpty) {
          picked = flat[Random().nextInt(min(flat.length, 6))];
          pickedKind = 'topList';
        }
      }

      if (picked == null) return const [];
      final left3 = remaining();
      if (left3 <= Duration.zero) return const [];
      final detail = pickedKind == 'topList'
          ? await _manager
              .getTopListDetail(plugin, picked, page: 1)
              .timeout(left3)
          : await _manager
              .getPlaylistInfo(plugin, picked, page: 1)
              .timeout(left3);
      if (detail.tracks.isNotEmpty) {
        _radioConsecutiveFailures[plugin.id] = 0;
      }
      return detail.tracks;
    } catch (e) {
      _radioConsecutiveFailures[plugin.id] =
          (_radioConsecutiveFailures[plugin.id] ?? 0) + 1;
      debugPrint(
        '[PrismAura Radio] discovery from "${plugin.platform}" failed: $e',
      );
      return const [];
    }
  }

  /// Starts or resumes Aurora Radio from the Discover home entry point.
  Future<void> startAuroraRadio() async {
    if (_queue.isAuroraRadio && _queue.tracks.isNotEmpty) {
      if (!state.isPlaying) {
        await togglePlayPause();
      }
      return;
    }
    if (_fetchingRadio) return;
    _fetchingRadio = true;
    state = state.copyWith(radioLoading: true, clearError: true);
    try {
      final familiar = _collectFamiliarPool();
      // When local familiar tracks already exist, cap initial online discovery
      // to 3s so starting radio NEVER stalls on a slow/blackhole network.
      final discovery = await _fetchAuroraRadioDiscovery(
        budget: familiar.isNotEmpty
            ? const Duration(seconds: 3)
            : AuroraRadioEngine.discoveryNetworkBudget,
      );
      final batch = _radioEngine.composeBatch(
        familiarPool: familiar,
        discoveryPool: discovery,
        recentFingerprints: _radioRecentFingerprints,
        limit: AuroraRadioEngine.initialBatchSize,
      );
      if (batch.isEmpty) {
        state = state.copyWith(
          radioLoading: false,
          errorMessage: '极光电台暂无可用曲目，请先收藏歌曲或启用至少一个音源插件',
        );
        return;
      }
      state = state.copyWith(radioLoading: false);
      await playQueue(batch, startIndex: 0, isAuroraRadio: true);
    } catch (e) {
      state = state.copyWith(
        radioLoading: false,
        errorMessage: '极光电台启动失败：$e',
      );
    } finally {
      _fetchingRadio = false;
      if (state.radioLoading) {
        state = state.copyWith(radioLoading: false);
      }
    }
  }

  /// Toggles Aurora Radio from the player bar without interrupting the current
  /// track or its playback progress. Turning off preserves the existing queue.
  Future<void> toggleAuroraRadio() async {
    if (_queue.isAuroraRadio) {
      _queue.setAuroraRadio(false);
      state = state.copyWith(isAuroraRadio: false);
      _saveSnapshot();
      return;
    }
    if (_queue.currentTrack == null) {
      await startAuroraRadio();
      return;
    }
    await refreshAuroraRadioUpcoming();
  }

  /// Keeps the current track & playback progress intact and composes a fresh
  /// upcoming Aurora Radio queue right behind it.
  Future<void> refreshAuroraRadioUpcoming() async {
    if (_queue.currentTrack == null) {
      await startAuroraRadio();
      return;
    }
    if (_fetchingRadio) return;
    _fetchingRadio = true;
    _queue.setAuroraRadio(true);
    state = state.copyWith(
      isAuroraRadio: true,
      isPersonalRadar: false,
      radioLoading: true,
      clearError: true,
    );
    _saveSnapshot();
    try {
      final cur = _queue.currentTrack;
      final familiar = _collectFamiliarPool();
      final discovery = await _fetchAuroraRadioDiscovery();
      final batch = _radioEngine.composeBatch(
        familiarPool: familiar,
        discoveryPool: discovery,
        recentFingerprints: _radioRecentFingerprints,
        excludeQueue: cur != null ? [cur] : const [],
        limit: AuroraRadioEngine.initialBatchSize,
      );
      if (batch.isNotEmpty && _queue.isAuroraRadio) {
        _queue.replaceUpcoming(batch, isAuroraRadio: true);
        state = state.copyWith(
          queue: _queue.tracks,
          currentIndex: _queue.currentIndex,
          isAuroraRadio: true,
          isPersonalRadar: false,
        );
        _saveSnapshot();
        if (_hasOpenedCurrentTrack) {
          unawaited(_prefetchAdjacentTracks(
            _playToken,
            _ref.read(settingsProvider).preferredQuality,
          ));
        }
      }
    } catch (e) {
      debugPrint('[PrismAura Radio] refresh upcoming failed: $e');
    } finally {
      _fetchingRadio = false;
      state = state.copyWith(radioLoading: false);
    }
  }

  Future<void> _maybeRefillAuroraRadio() async {
    if (_fetchingRadio || !_queue.needsRadioMore) return;
    _fetchingRadio = true;
    try {
      final familiar = _collectFamiliarPool();
      // When local familiar tracks already exist, cap initial online discovery
      // to 3s so starting radio NEVER stalls on a slow/blackhole network.
      final discovery = await _fetchAuroraRadioDiscovery(
        budget: familiar.isNotEmpty
            ? const Duration(seconds: 3)
            : AuroraRadioEngine.discoveryNetworkBudget,
      );
      if (!_queue.isAuroraRadio) return;
      final tail = _queue.currentIndex >= 0
          ? _queue.tracks.sublist(_queue.currentIndex)
          : _queue.tracks;
      final batch = _radioEngine.composeBatch(
        familiarPool: familiar,
        discoveryPool: discovery,
        recentFingerprints: _radioRecentFingerprints,
        excludeQueue: tail,
        limit: AuroraRadioEngine.refillBatchSize,
      );
      if (batch.isNotEmpty && _queue.isAuroraRadio) {
        _queue.appendRadioTracks(batch);
        state = state.copyWith(
          queue: _queue.tracks,
          currentIndex: _queue.currentIndex,
        );
        _saveSnapshot();
      }
    } catch (e) {
      debugPrint('[PrismAura Radio] auto-refill failed: $e');
    } finally {
      _fetchingRadio = false;
    }
  }

  /// Fetches tracks of a remote playlist / topList / album and starts playing immediately.
  Future<void> playRemoteEntity(
    InstalledPlugin plugin,
    RemoteEntity entity, {
    required String kind, // 'playlist' | 'topList' | 'album'
  }) async {
    state = state.copyWith(isBuffering: true, clearError: true);
    try {
      final DetailPageResult res = switch (kind) {
        'topList' => await _manager.getTopListDetail(plugin, entity, page: 1),
        'album' => await _manager.getAlbumInfo(plugin, entity, page: 1),
        _ => await _manager.getPlaylistInfo(plugin, entity, page: 1),
      };
      if (res.tracks.isEmpty) {
        state = state.copyWith(
          isBuffering: false,
          errorMessage: '该歌单暂无可播放曲目',
        );
        return;
      }
      await playQueue(res.tracks, startIndex: 0);
    } catch (e) {
      state = state.copyWith(
        isBuffering: false,
        errorMessage: '加载歌单失败：$e',
      );
    }
  }

  Future<void> playTrack(MusicItem track) async {
    final idx = _queue.tracks.indexWhere((t) => t.key == track.key);
    if (idx >= 0) {
      _queue.selectIndex(idx);
      await _playCurrent();
    } else {
      await playQueue([track], startIndex: 0);
    }
  }

  void addNext(MusicItem track) {
    _queue.addNext(track);
    state = state.copyWith(
      queue: _queue.tracks,
      currentIndex: _queue.currentIndex,
    );
    _saveSnapshot();
  }

  void removeFromQueue(int index) {
    final wasCurrent = index == _queue.currentIndex;
    _queue.removeAt(index);
    state = state.copyWith(
      queue: _queue.tracks,
      currentIndex: _queue.currentIndex,
    );
    if (wasCurrent && _queue.currentTrack != null) {
      _playCurrent();
    } else if (_queue.isEmpty) {
      _player.stop();
    }
    _saveSnapshot();
  }

  Future<void> selectQueueIndex(int index) async {
    if (_queue.selectIndex(index) == null) return;
    await _playCurrent();
  }

  Future<void> next({bool userInitiated = true}) async {
    if (_queue.order == PlaybackOrder.repeatOne &&
        _queue.currentTrack != null) {
      await seekAndPlay(Duration.zero);
      return;
    }
    if (_queue.next(userInitiated: userInitiated) == null) return;
    await _playCurrent();
  }

  Future<void> previous() async {
    if (_queue.order == PlaybackOrder.repeatOne &&
        _queue.currentTrack != null) {
      await seekAndPlay(Duration.zero);
      return;
    }
    if (_queue.previous() == null) return;
    await _playCurrent();
  }

  /// Arms a 10s watchdog whenever a remote stream enters buffering so silent
  /// TCP blackholes (e.g. iOS 3s dead-zone / Wi-Fi->5G handoff where neither
  /// `error` nor `completed` fires) automatically trigger breakpoint recovery.
  void _armBufferingStallWatchdog() {
    if (_playingFromDiskCache ||
        _userPaused ||
        _switching ||
        !_hasOpenedCurrentTrack) {
      return;
    }
    if (_bufferingStallTimer != null) return;
    final expectedToken = _playToken;
    final expectedKey = _queue.currentTrack?.key;
    if (expectedKey == null) return;
    _bufferingStallStartPos = state.position;
    _bufferingStallTimer = Timer(_bufferingStallTimeout, () {
      _bufferingStallTimer = null;
      if (_userPaused || _switching || _playingFromDiskCache) return;
      if (_playToken != expectedToken) return;
      if (_queue.currentTrack?.key != expectedKey) return;
      if (!state.isBuffering) return;
      if ((state.position - _bufferingStallStartPos).abs() >=
          const Duration(seconds: 1)) {
        return;
      }
      debugPrint(
        '[PrismAura Playback] buffering stalled for ${_bufferingStallTimeout.inSeconds}s at ${state.position.inSeconds}s -> forcing network recovery',
      );
      unawaited(_playCurrent(
        forceRefresh: true,
        resumePos: state.position,
        isNetworkRetry: true,
      ));
    });
  }

  void _cancelBufferingStallWatchdog() {
    _bufferingStallTimer?.cancel();
    _bufferingStallTimer = null;
  }

  /// Arms a short confirmation timer when a remote stream unexpectedly flips
  /// `playing: true -> false` mid-track (not near EOF and not user-paused).
  /// Recovers expired signed URLs (e.g. QQ Music `vkey` 403) or silent CDN
  /// disconnects automatically from the exact breakpoint.
  void _armUnexpectedPauseWatchdog() {
    if (_playingFromDiskCache ||
        _userPaused ||
        _switching ||
        !_hasOpenedCurrentTrack) {
      return;
    }
    _unexpectedPauseTimer?.cancel();
    final expectedToken = _playToken;
    final expectedKey = _queue.currentTrack?.key;
    final resumePos = state.position;
    if (expectedKey == null) return;
    _unexpectedPauseTimer = Timer(_unexpectedPauseConfirmDelay, () {
      _unexpectedPauseTimer = null;
      if (_userPaused || _switching || _playingFromDiskCache) return;
      if (_playToken != expectedToken) return;
      if (_queue.currentTrack?.key != expectedKey) return;
      if (state.isPlaying) return;
      debugPrint(
        '[PrismAura Playback] unexpected mid-track pause at ${resumePos.inSeconds}s -> forcing breakpoint recovery',
      );
      unawaited(_playCurrent(
        forceRefresh: true,
        resumePos: resumePos,
        isNetworkRetry: true,
      ));
    });
  }

  void _cancelUnexpectedPauseWatchdog() {
    _unexpectedPauseTimer?.cancel();
    _unexpectedPauseTimer = null;
  }

  /// One-shot watchdog reset on every real position advance while playing a
  /// remote stream: if `isPlaying == true` yet playback position stops moving
  /// for [_positionStallTimeout] (silent network freeze without `buffering=true`),
  /// force breakpoint recovery.
  void _armPositionStallWatchdog() {
    if (_playingFromDiskCache ||
        _userPaused ||
        _switching ||
        !_hasOpenedCurrentTrack ||
        !state.isPlaying ||
        state.isBuffering) {
      return;
    }
    _positionStallTimer?.cancel();
    final expectedToken = _playToken;
    final expectedKey = _queue.currentTrack?.key;
    final startPos = _lastProgressPos;
    if (expectedKey == null) return;
    _positionStallTimer = Timer(_positionStallTimeout, () {
      _positionStallTimer = null;
      if (_userPaused ||
          _switching ||
          _playingFromDiskCache ||
          !state.isPlaying) {
        return;
      }
      if (_playToken != expectedToken ||
          _queue.currentTrack?.key != expectedKey) {
        return;
      }
      if ((state.position - startPos).abs() >= const Duration(seconds: 1)) {
        return;
      }
      final resumePos = state.position;
      debugPrint(
        '[PrismAura Playback] position frozen for ${_positionStallTimeout.inSeconds}s at ${resumePos.inSeconds}s -> forcing breakpoint recovery',
      );
      unawaited(_playCurrent(
        forceRefresh: true,
        resumePos: resumePos,
        isNetworkRetry: true,
      ));
    });
  }

  void _cancelPositionStallWatchdog() {
    _positionStallTimer?.cancel();
    _positionStallTimer = null;
  }

  /// Clears any pending weak-network auto-recovery timer/state.
  void _clearNetworkRecovery({bool resetAttempts = true}) {
    _networkRecoveryTimer?.cancel();
    _networkRecoveryTimer = null;
    if (resetAttempts) {
      _pendingNetworkRecovery = false;
      _networkRecoveryTrackKey = null;
      _networkRecoveryPos = Duration.zero;
      _networkRecoveryAttempts = 0;
    }
  }

  /// Schedules bounded exponential-backoff recovery when weak network interrupts
  /// playback or track resolution. Keeps [_pendingNetworkRecovery] armed even
  /// after timer attempts exhaust so foreground resume can recover immediately.
  void _scheduleNetworkRecovery({required Duration resumePos}) {
    if (_userPaused) return;
    final cur = _queue.currentTrack;
    if (cur == null) return;
    if (_networkRecoveryTrackKey != cur.key) {
      _networkRecoveryTrackKey = cur.key;
      _networkRecoveryAttempts = 0;
    }
    _pendingNetworkRecovery = true;
    _networkRecoveryPos = resumePos;
    _networkRecoveryTimer?.cancel();
    _networkRecoveryTimer = null;

    if (_networkRecoveryAttempts >= _networkBackoffSeconds.length) {
      debugPrint(
        '[PrismAura Playback] backoff exhausted for "${cur.title}"; armed for foreground/network recovery',
      );
      return;
    }
    final delaySec = _networkBackoffSeconds[_networkRecoveryAttempts++];
    final expectedToken = _playToken;
    final expectedKey = cur.key;
    debugPrint(
      '[PrismAura Playback] scheduling network recovery #$_networkRecoveryAttempts in ${delaySec}s at ${resumePos.inSeconds}s',
    );
    _networkRecoveryTimer = Timer(Duration(seconds: delaySec), () {
      _networkRecoveryTimer = null;
      if (!_pendingNetworkRecovery || _userPaused || _switching) return;
      if (_playToken != expectedToken) return;
      if (_queue.currentTrack?.key != expectedKey) return;
      if (state.isPlaying) {
        _clearNetworkRecovery(resetAttempts: true);
        return;
      }
      unawaited(_playCurrent(
        forceRefresh: true,
        resumePos: _networkRecoveryPos,
        isNetworkRetry: true,
      ));
    });
  }

  /// Called when the app returns to foreground (e.g. after iOS suspended a
  /// stalled background session) to resume a track interrupted by network loss.
  Future<void> retryPendingNetworkRecovery() async {
    if (!_pendingNetworkRecovery || _userPaused || _switching || state.isPlaying) {
      return;
    }
    final cur = _queue.currentTrack;
    if (cur == null || cur.key != _networkRecoveryTrackKey) {
      _clearNetworkRecovery(resetAttempts: true);
      return;
    }
    _networkRecoveryTimer?.cancel();
    _networkRecoveryTimer = null;
    _networkRecoveryAttempts = 0;
    debugPrint(
      '[PrismAura Playback] foreground recovery -> resuming "${cur.title}" at ${_networkRecoveryPos.inSeconds}s',
    );
    await _playCurrent(
      forceRefresh: true,
      resumePos: _networkRecoveryPos,
      isNetworkRetry: true,
    );
  }

  Future<void> togglePlayPause() async {
    if (_queue.currentTrack == null) return;
    _interruptionVerifyTimer?.cancel();
    _interruptionVerifyTimer = null;
    if (_switching) {
      // Mid-resolve: toggle intended play/pause state so completion honors user's choice.
      _userPaused = !_userPaused;
      if (_userPaused) {
        _clearNetworkRecovery(resetAttempts: true);
        _cancelBufferingStallWatchdog();
        _cancelUnexpectedPauseWatchdog();
        _cancelPositionStallWatchdog();
      }
      state = state.copyWith(isPlaying: !_userPaused);
      return;
    }
    if (!_hasOpenedCurrentTrack) {
      _userPaused = false;
      await _playCurrent(resumePos: state.position);
    } else {
      _userPaused = state.isPlaying;
      if (_userPaused) {
        _clearNetworkRecovery(resetAttempts: true);
        _cancelBufferingStallWatchdog();
        _cancelUnexpectedPauseWatchdog();
        _cancelPositionStallWatchdog();
        _saveSnapshot();
      }
      await _player.playOrPause();
    }
  }

  /// Explicitly pauses playback (safe and idempotent even mid-track-switch or
  /// while buffering/opening a new track, e.g. when a sleep timer or OS audio
  /// interruption fires).
  Future<void> pause() async {
    _userPaused = true;
    _interruptionVerifyTimer?.cancel();
    _interruptionVerifyTimer = null;
    _clearNetworkRecovery(resetAttempts: true);
    _cancelBufferingStallWatchdog();
    _cancelUnexpectedPauseWatchdog();
    _cancelPositionStallWatchdog();
    if (state.isPlaying) {
      state = state.copyWith(isPlaying: false);
      _saveSnapshot();
    }
    _applyBufferDecision(_bufferCtrl.onPauseChanged(true));
    if (_switching) {
      // Mid-resolve: _resolveCurrent will open with autoPlay: false.
      return;
    }
    await _player.pause();
  }

  /// Idempotently resumes playback after an OS audio session interruption
  /// (phone call, Siri, or another app grabbing audio). Verifies after 500ms
  /// that the native AudioUnit actually resumed; if stalled, kicks it via
  /// `ensurePlayingOrKick` and falls back to reopening at the breakpoint.
  Future<void> resumeFromInterruption() async {
    final cur = _queue.currentTrack;
    if (cur == null) return;
    _interruptionVerifyTimer?.cancel();
    _interruptionVerifyTimer = null;
    _userPaused = false;
    if (_switching) {
      state = state.copyWith(isPlaying: true);
      return;
    }
    if (!_hasOpenedCurrentTrack) {
      await _playCurrent(resumePos: state.position);
      return;
    }
    final resumePos = state.position;
    final expectedToken = _playToken;
    final expectedKey = cur.key;
    await _player.reloadAudioOutput();
    await _player.play();
    _interruptionVerifyTimer = Timer(const Duration(milliseconds: 500), () {
      _interruptionVerifyTimer = null;
      if (_userPaused || _switching) return;
      if (_playToken != expectedToken ||
          _queue.currentTrack?.key != expectedKey) {
        return;
      }
      if (state.isPlaying && _player.isPlaying) return;
      debugPrint(
        '[PrismAura Playback] post-interruption play() stalled -> kicking AudioUnit at ${resumePos.inSeconds}s',
      );
      unawaited(() async {
        final ok = await _player.ensurePlayingOrKick(resumePos);
        if (ok || _userPaused || _switching || _playToken != expectedToken) {
          return;
        }
        if (!state.isPlaying && !_player.isPlaying) {
          debugPrint(
            '[PrismAura Playback] AudioUnit kick did not resume -> reopening track at ${resumePos.inSeconds}s',
          );
          await _playCurrent(
            forceRefresh: true,
            resumePos: resumePos,
            isNetworkRetry: true,
          );
        }
      }());
    });
  }

  Future<void> seek(Duration pos) async {
    final cur = _queue.currentTrack;
    if (cur != null && !_playingFromDiskCache) {
      _applyBufferDecision(_bufferCtrl.onSeek(cur.key, pos));
    }
    await _player.seek(pos);
    state = state.copyWith(position: pos);
  }

  /// Seeks to [pos] and resumes playback if currently paused (used by clicking a lyric line).
  Future<void> seekAndPlay(Duration pos) async {
    _userPaused = false;
    if (!_hasOpenedCurrentTrack) {
      await _playCurrent(resumePos: pos);
      return;
    }
    await _player.seek(pos);
    state = state.copyWith(position: pos);
    if (!state.isPlaying) {
      await _player.play();
    }
  }

  Future<void> setVolume(double v) async {
    final clamped = v.clamp(0.0, 100.0);
    await _player.setVolume(clamped);
    state = state.copyWith(volume: clamped);
    _storage.setKv('playback_volume', clamped.toStringAsFixed(1));
  }

  void _syncPlayerRepeatMode() {
    // Only use native libmpv PlaylistMode.single when backed by a local disk file;
    // for remote HTTP streams, let EOF fire cleanly so _onTrackEnded can hand off
    // to the newly cached local file (or cleanly refresh an expired URL) without stalling.
    unawaited(
      _player.setRepeatOne(
        _queue.order == PlaybackOrder.repeatOne && _playingFromDiskCache,
      ),
    );
  }

  void cycleOrder() {
    final nextOrder = _queue.cycleOrder();
    state = state.copyWith(order: nextOrder);
    _syncPlayerRepeatMode();
    _saveSnapshot();
    // Immediately prefetch the newly ordered upcoming tracks (especially on entering shuffle).
    if (_hasOpenedCurrentTrack) {
      unawaited(_prefetchAdjacentTracks(
        _playToken,
        _ref.read(settingsProvider).preferredQuality,
      ));
    }
  }

  void clearError() {
    if (state.errorMessage != null) {
      state = state.copyWith(clearError: true);
    }
  }

  void adjustLyricOffset(int deltaMs) {
    final next = (state.lyricOffsetMs + deltaMs).clamp(-5000, 5000);
    state = state.copyWith(lyricOffsetMs: next);
  }

  void resetLyricOffset() => state = state.copyWith(lyricOffsetMs: 0);

  Future<void> switchQuality(String quality) async {
    _ref.read(settingsProvider.notifier).setPreferredQuality(quality);
    if (_queue.currentTrack != null) {
      await _playCurrent(
        forceRefresh: true,
        resumePos: state.position,
        allowDiskCache: false,
      );
    }
  }

  Future<void> _playCurrent({
    bool forceRefresh = false,
    Duration? resumePos,
    String? overrideQuality,
    bool isNetworkRetry = false,
    bool allowDiskCache = true,
  }) {
    final track = _queue.currentTrack;
    if (track == null) return Future.value();
    final token = ++_playToken;
    _prefetchGateEpoch++;
    _lastCanPrefetchNext = false;
    _player.cancelActiveProxySession();
    _diskCacheTimer?.cancel();
    _diskCacheTimer = null;
    _diskCache.cancelActiveDownload();
    _interruptionVerifyTimer?.cancel();
    _interruptionVerifyTimer = null;
    _cancelBufferingStallWatchdog();
    _cancelUnexpectedPauseWatchdog();
    _cancelPositionStallWatchdog();
    _clearNetworkRecovery(resetAttempts: !isNetworkRetry);
    _playingFromDiskCache = false;
    _pendingForceRefresh = forceRefresh;
    _pendingAllowDiskCache = allowDiskCache;
    _pendingResumePos = resumePos;
    _pendingOverrideQuality = overrideQuality;
    _userPaused = false;
    _wasPlaying = false;
    _switching = true;
    _hasOpenedCurrentTrack = false;

    if (!forceRefresh) {
      _retriedErrorTrackKey = null;
      _retriedErrorCount = 0;
      _failedQualitiesTrackKey = null;
      _failedQualities.clear();
    }
    final preferredQuality = _ref.read(settingsProvider).preferredQuality;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final poolKey = '${track.key}|$preferredQuality';
    final instantHit = !forceRefresh ? _prefetchPool[poolKey] : null;
    final isInstantRamHit = instantHit != null &&
        nowMs < instantHit.expiresAtMs &&
        _player.isHeadCached(instantHit.source.url);
    debugPrint(
      '[PrismAura Playback] switch -> "${track.title}" | pool=${_prefetchPool.length} | urlHit=${instantHit != null} | headHit=$isInstantRamHit',
    );
    if (isInstantRamHit) {
      // Suppress brief <400ms local-proxy probe buffering flicker on RAM hit.
      _suppressBufferUntilMs = nowMs + 400;
    } else {
      _suppressBufferUntilMs = 0;
    }

    // Immediately pause previous audio when we have to wait on network resolve;
    // on an instant RAM hit, _resolveLoop opens the new track in <2ms without a pause IPC race.
    if (!isInstantRamHit) {
      unawaited(_player.pause());
    }
    final preserveLyrics = track.key == _lastLyricTrackKey &&
        (forceRefresh || isNetworkRetry || (resumePos != null && resumePos > Duration.zero));
    if (!preserveLyrics) {
      _lastLyricTrackKey = track.key;
    }
    _bufferCtrl.onTrackChanged(
      trackKey: track.key,
      duration: track.duration,
      paused: false,
    );
    state = state.copyWith(
      queue: _queue.tracks,
      currentIndex: _queue.currentIndex,
      isPlaying: false,
      position: resumePos ?? Duration.zero,
      // Skip spinner & buffer-bar reset when both URL & first ~10s audio head are already in RAM!
      buffered: isInstantRamHit ? state.buffered : Duration.zero,
      duration: preserveLyrics && state.duration > Duration.zero
          ? state.duration
          : (track.duration ?? Duration.zero),
      isBuffering: !isInstantRamHit,
      clearError: true,
      lyrics: preserveLyrics ? state.lyrics : const [],
      lyricsLoading: preserveLyrics ? state.lyricsLoading : true,
      lyricOffsetMs: preserveLyrics ? state.lyricOffsetMs : 0,
      isPersonalRadar: _queue.isPersonalRadar,
      isAuroraRadio: _queue.isAuroraRadio,
    );
    _saveSnapshot();
    _maybePrefetchRadar();
    unawaited(_maybeRefillAuroraRadio());

    final done = Completer<void>();
    _switchWaiters[token] = done;
    _ensureResolveLoop();
    return done.future;
  }

  void _finishSwitchWaiters(bool Function(int token) test) {
    for (final key in _switchWaiters.keys.where(test).toList()) {
      final waiter = _switchWaiters.remove(key);
      if (waiter != null && !waiter.isCompleted) waiter.complete();
    }
  }

  void _ensureResolveLoop() {
    if (_resolveActive) return;
    _resolveActive = true;
    unawaited(_resolveLoop());
  }

  /// Runs a single plugin resolve at a time. Skips that were superseded while
  /// a resolve was in flight never call getMediaSource.
  Future<void> _resolveLoop() async {
    try {
      while (true) {
        final token = _playToken;
        _finishSwitchWaiters((t) => t < token);
        final track = _queue.currentTrack;
        if (track == null) {
          _switching = false;
          _finishSwitchWaiters((t) => t <= token);
          return;
        }
        final forceRefresh = _pendingForceRefresh;
        final allowDiskCache = _pendingAllowDiskCache;
        final resumePos = _pendingResumePos;
        final overrideQuality = _pendingOverrideQuality;
        _pendingForceRefresh = false;
        _pendingAllowDiskCache = true;
        _pendingResumePos = null;
        _pendingOverrideQuality = null;
        await _resolveCurrent(
          token,
          track,
          forceRefresh: forceRefresh,
          allowDiskCache: allowDiskCache,
          resumePos: resumePos,
          overrideQuality: overrideQuality,
        );
        if (token == _playToken) {
          _finishSwitchWaiters((t) => t <= token);
          return;
        }
      }
    } finally {
      _resolveActive = false;
      if (_switchWaiters.isNotEmpty) _ensureResolveLoop();
    }
  }

  Future<void> _resolveCurrent(
    int token,
    MusicItem track, {
    required bool forceRefresh,
    bool allowDiskCache = true,
    Duration? resumePos,
    String? overrideQuality,
  }) async {
    if (token != _playToken) return;
    if (!forceRefresh) {
      _retriedErrorTrackKey = null;
      _retriedErrorCount = 0;
    }
    final preferredQuality =
        overrideQuality ?? _ref.read(settingsProvider).preferredQuality;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final poolKey = '${track.key}|$preferredQuality';
    final instantHit = !forceRefresh ? _prefetchPool[poolKey] : null;
    final plugins = _ref.read(pluginsProvider);
    final primaryPlugin = plugins.byId(track.pluginId);

    String? primaryError;
    try {
      MediaSource? source;
      var fromDiskCache = false;
      if (allowDiskCache) {
        final diskHit = await _diskCache.getCachedAudio(
          track.key,
          preferredQuality,
        );
        if (token != _playToken) return;
        if (diskHit != null) {
          source = MediaSource(
            url: diskHit.path,
            quality: diskHit.actualQuality,
          );
          fromDiskCache = true;
          debugPrint(
            '[PrismAura Playback] DISK CACHE HIT "${track.title}" (${diskHit.actualQuality})',
          );
        }
      }
      if (!fromDiskCache && !forceRefresh) {
        if (instantHit != null && nowMs < instantHit.expiresAtMs) {
          source = instantHit.source;
          debugPrint('[PrismAura Playback] INSTANT PREFETCH HIT for "${track.title}"');
        } else if (_inflightPrefetch.containsKey(poolKey)) {
          debugPrint('[PrismAura Playback] joining in-flight prefetch for "${track.title}"');
          source = await _inflightPrefetch[poolKey];
        }
      } else if (forceRefresh) {
        _prefetchPool.remove(poolKey);
      }
      if (token != _playToken) return;

      if (source == null && primaryPlugin != null && primaryPlugin.enabled) {
        debugPrint(
          '[PrismAura Playback] resolving "${track.title}" via ${primaryPlugin.platform} (pref=$preferredQuality)',
        );
        try {
          source = await _manager.getMediaSource(
            primaryPlugin,
            track,
            preferredQuality: preferredQuality,
            forceRefresh: forceRefresh,
            isCancelled: () => token != _playToken,
          );
        } catch (e) {
          primaryError = '$e';
          debugPrint('[PrismAura Playback] primary failed: $e');
        }
      } else if (source == null && track.url != null && track.url!.isNotEmpty) {
        source = MediaSource(url: track.url!);
      }
      if (token != _playToken) return;

      // Automatic exact-ID fallback via enabled 洛雪 LX custom sources (tx/wy/kg/kw/mg).
      source ??= await _tryLxSourceResolution(
        token,
        track,
        preferredQuality,
        forceRefresh: forceRefresh,
      );

      if (token != _playToken) return;
      _ref.read(libraryProvider.notifier).recordHistory(track);
      _recordRadioPlayed(track);
      if (source == null || source.url.isEmpty) {
        _switching = false;
        if (_queue.isAuroraRadio &&
            !_userPaused &&
            _queue.tracks.length > 1 &&
            _radioConsecutiveSkips < _maxRadioConsecutiveSkips) {
          _radioConsecutiveSkips++;
          _radioConsecutiveFailures[track.pluginId] =
              (_radioConsecutiveFailures[track.pluginId] ?? 0) + 1;
          debugPrint(
            '[PrismAura Radio] unplayable "${track.title}" -> auto-skipping ($_radioConsecutiveSkips/$_maxRadioConsecutiveSkips)',
          );
          unawaited(next(userInitiated: false));
          return;
        }
        state = state.copyWith(
          isBuffering: false,
          lyricsLoading: false,
          errorMessage: primaryError != null
              ? '音源解析失败（${track.title}）：$primaryError'
              : '无法解析音源播放地址（${track.title}）',
        );
        if (!_userPaused) {
          _scheduleNetworkRecovery(resumePos: resumePos ?? Duration.zero);
        }
        return;
      }

      if (!fromDiskCache && shouldProbeForDrm(source)) {
        final isDrm = await probeRemoteSourceHasUnsupportedDrm(source);
        if (token != _playToken) return;
        if (isDrm) {
          _prefetchPool.remove(poolKey);
          _switching = false;
          if (_queue.isAuroraRadio &&
              !_userPaused &&
              _queue.tracks.length > 1 &&
              _radioConsecutiveSkips < _maxRadioConsecutiveSkips) {
            _radioConsecutiveSkips++;
            _radioConsecutiveFailures[track.pluginId] =
                (_radioConsecutiveFailures[track.pluginId] ?? 0) + 1;
            debugPrint(
              '[PrismAura Radio] DRM-protected "${track.title}" -> auto-skipping ($_radioConsecutiveSkips/$_maxRadioConsecutiveSkips)',
            );
            unawaited(next(userInitiated: false));
            return;
          }
          state = state.copyWith(
            isPlaying: false,
            isBuffering: false,
            lyricsLoading: false,
            errorMessage: '《${track.title}》受平台 DRM 加密保护，暂不支持播放',
          );
          return;
        }
      }

      if (!fromDiskCache) {
        // Cache the current track's resolved URL so switching Next -> Prev is instant.
        _putPrefetchPool(poolKey, source);
      }
      _playingFromDiskCache = fromDiskCache;
      _syncPlayerRepeatMode();

      debugPrint(
        '[PrismAura Playback] opening url=${source.url} quality=${source.quality} disk=$fromDiskCache ekey=${source.ekey != null} cek=${source.cek != null} headers=${source.effectiveHeaders.keys.toList()}',
      );
      _expectedStartPos = resumePos ?? Duration.zero;
      _trackOpenedAtMs = DateTime.now().millisecondsSinceEpoch;
      state = state.copyWith(
        activeQuality: source.quality ?? preferredQuality,
        position: _expectedStartPos,
      );
      await _player.playAudioSource(
        source,
        startPosition: resumePos,
        autoPlay: !_userPaused,
        trackKey: track.key,
        preferredQuality: preferredQuality,
        diskCache: fromDiskCache ? null : _diskCache,
        onRefreshSource: fromDiskCache
            ? null
            : (_) => _refreshSourceForProxy(token, track, preferredQuality),
      );
      if (token != _playToken) return;
      _hasOpenedCurrentTrack = true;
      _switching = false;
      if (_userPaused) {
        await _player.pause();
        _wasPlaying = false;
        state = state.copyWith(isPlaying: false, isBuffering: false);
      } else {
        // Ensure libmpv unpauses cleanly even if a prior pause() or EOF state raced with open().
        await _player.play();
        _wasPlaying = true;
        _radioConsecutiveSkips = 0;
        _clearNetworkRecovery(resetAttempts: true);
        _lastProgressPos = _expectedStartPos;
        state = state.copyWith(isPlaying: true, isBuffering: false);
        if (!fromDiskCache && _diskCache.enabled) {
          _scheduleDiskCache(token, track, preferredQuality, source);
        }
      }

      // Adjacent prefetching `[+1, -1, +2, -2, +3]` is strictly gated by
      // `_applyBufferDecision()` so it never competes with the active track
      // while buffering or on weak networks.
      if (track.key != _lastLyricTrackKey ||
          state.lyrics.isEmpty ||
          state.lyricsLoading) {
        _lastLyricTrackKey = track.key;
        unawaited(_loadLyrics(primaryPlugin, track, token));
      }
    } catch (e) {
      if (token != _playToken) return;
      debugPrint('[PrismAura Playback] play failed: $e');
      _switching = false;
      state = state.copyWith(
        isBuffering: false,
        lyricsLoading: false,
        errorMessage: '播放失败: $e',
      );
      if (!_userPaused) {
        _scheduleNetworkRecovery(resumePos: resumePos ?? state.position);
      }
    }
  }

  Future<MediaSource?> _tryLxSourceResolution(
    int token,
    MusicItem track,
    String preferredQuality, {
    bool forceRefresh = false,
  }) async {
    final pluginsState = _ref.read(pluginsProvider);
    final trackPlatform = pluginsState.byId(track.pluginId)?.platform ??
        track.raw['platform']?.toString() ??
        '';
    final lxKey = PluginMeta.normalizeLxPlatformKey(trackPlatform);
    if (lxKey == null) return null;

    final lxPlugins = pluginsState.enabledPlugins
        .where((p) => p.meta.supportsLxPlatform(trackPlatform))
        .toList();
    if (lxPlugins.isEmpty) return null;

    final lxTrack = track.copyWith(
      raw: {...track.raw, 'lxSource': lxKey},
    );

    for (final lx in lxPlugins) {
      if (token != _playToken) return null;
      try {
        debugPrint(
          '[PrismAura Playback] resolving "${track.title}" via LX "${lx.platform}" (source=$lxKey, pref=$preferredQuality)',
        );
        final src = await _manager
            .getMediaSource(
              lx,
              lxTrack,
              preferredQuality: preferredQuality,
              forceRefresh: forceRefresh,
              isCancelled: () => token != _playToken,
            )
            .timeout(const Duration(seconds: 6));
        if (token != _playToken) return null;
        if (src != null && src.url.isNotEmpty) {
          debugPrint(
            '[PrismAura Playback] resolved via LX "${lx.platform}" -> quality=${src.quality}',
          );
          return src;
        }
      } catch (e) {
        if (token != _playToken) return null;
        debugPrint('[PrismAura Playback] LX "${lx.platform}" failed: $e');
      }
    }
    return null;
  }

  Future<void> _warmupRestoredQueue(int token) async {
    final current = _queue.currentTrack;
    if (current == null) return;
    final preferredQuality = _ref.read(settingsProvider).preferredQuality;
    final plugins = _ref.read(pluginsProvider);

    // 1. Warm up the restored current track first (disk cache first, then plugin).
    final curPlugin = plugins.byId(current.pluginId);
    final diskHit = await _diskCache.getCachedAudio(current.key, preferredQuality);
    if (diskHit != null && token == _playToken && !_hasOpenedCurrentTrack) {
      _playingFromDiskCache = true;
      _syncPlayerRepeatMode();
      state = state.copyWith(activeQuality: diskHit.actualQuality);
      await _player.playAudioSource(
        MediaSource(url: diskHit.path, quality: diskHit.actualQuality),
        startPosition: state.position,
        autoPlay: false,
      );
      if (token == _playToken) {
        _hasOpenedCurrentTrack = true;
        _userPaused = true;
        unawaited(_loadLyrics(curPlugin, current, token));
        debugPrint(
          '[PrismAura Startup Warmup] pre-opened local disk cache "${current.title}"!',
        );
      }
    } else if (curPlugin != null && curPlugin.enabled) {
      final poolKey = '${current.key}|$preferredQuality';
      debugPrint('[PrismAura Startup Warmup] starting "${current.title}"...');
      try {
        final future = _manager.getMediaSource(
          curPlugin,
          current,
          preferredQuality: preferredQuality,
          background: true,
        );
        _inflightPrefetch[poolKey] = future;
        final src = await future;
        _inflightPrefetch.remove(poolKey);
        if (src != null && src.url.isNotEmpty) {
          _putPrefetchPool(poolKey, src);
          // Open paused directly inside libmpv at saved position so libmpv pre-buffers
          // 30s ahead and clicking Play is a 0ms instant resume with ZERO jitter/reload!
          if (token == _playToken && !_hasOpenedCurrentTrack) {
            state = state.copyWith(activeQuality: src.quality ?? preferredQuality);
            await _player.playAudioSource(
              src,
              startPosition: state.position,
              autoPlay: false,
            );
            if (token == _playToken) {
              _hasOpenedCurrentTrack = true;
              _userPaused = true;
              unawaited(_loadLyrics(curPlugin, current, token));
              debugPrint(
                '[PrismAura Startup Warmup] pre-opened paused "${current.title}" in mpv!',
              );
            }
          }
        }
      } catch (e) {
        _inflightPrefetch.remove(poolKey);
        debugPrint('[PrismAura Startup Warmup] failed: $e');
      }
    }

    // 2. Then warm up next 3 + prev 2 tracks.
    if (token == _playToken) {
      await _prefetchAdjacentTracks(token, preferredQuality);
    }
  }

  void _putPrefetchPool(String poolKey, MediaSource source) {
    _prefetchPool.remove(poolKey);
    // Respect plugin-declared maxAge when present; otherwise use 50s for
    // short-TTL CDNs (kuwo.cn) and 2 min for all other sources (QQ/NetEase/Kugou/relays).
    final isShortTtlCdn = source.url.toLowerCase().contains('kuwo.cn');
    final int ttlSec = source.maxAge != null && source.maxAge! > 0
        ? source.maxAge!.clamp(30, 600).toInt()
        : (isShortTtlCdn ? 50 : 120);
    _prefetchPool[poolKey] = (
      source: source,
      expiresAtMs: DateTime.now()
          .add(Duration(seconds: ttlSec))
          .millisecondsSinceEpoch,
    );
    if (_prefetchPool.length > 6) {
      // Build the active 6-track window (current + next 3 + prev 2) and evict
      // out-of-window entries first so -1 / current is NEVER evicted by +3!
      final preferredQuality = _ref.read(settingsProvider).preferredQuality;
      final tracks = _queue.tracks;
      final keep = <String>{};
      final cur = _queue.currentTrack;
      if (cur != null) keep.add('${cur.key}|$preferredQuality');
      for (final idx in _queue.adjacentIndices(nextCount: 3, prevCount: 2)) {
        if (idx >= 0 && idx < tracks.length) {
          keep.add('${tracks[idx].key}|$preferredQuality');
        }
      }
      for (final k in _prefetchPool.keys.toList()) {
        if (_prefetchPool.length <= 6) break;
        if (!keep.contains(k)) _prefetchPool.remove(k);
      }
      while (_prefetchPool.length > 6) {
        _prefetchPool.remove(_prefetchPool.keys.first);
      }
    }
    _syncPrefetchedKeys();
  }

  void _syncPrefetchedKeys() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final keys = <String>{};
    for (final entry in _prefetchPool.entries) {
      if (now < entry.value.expiresAtMs) {
        final sep = entry.key.lastIndexOf('|');
        if (sep > 0) keys.add(entry.key.substring(0, sep));
      }
    }
    if (keys.length == state.prefetchedTrackKeys.length &&
        keys.containsAll(state.prefetchedTrackKeys)) {
      return;
    }
    state = state.copyWith(prefetchedTrackKeys: Set.unmodifiable(keys));
  }

  /// Silently re-signs the currently playing track in the background when the
  /// proxy reports HTTP 401/403/410 while RAM buffer is still healthy.
  /// Hot-swaps the active proxy session and updates `_prefetchPool` so the next
  /// upstream request succeeds with zero stutter or lyrics flicker.
  Future<void> _proactivelyRefreshCurrentUrl(
    int token,
    MusicItem track,
    String quality,
  ) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_proactiveRefreshInFlight) return;
    if (_lastProactiveRefreshToken == token &&
        now - _lastProactiveRefreshMs < 20000) {
      return;
    }
    _proactiveRefreshInFlight = true;
    _lastProactiveRefreshToken = token;
    _lastProactiveRefreshMs = now;
    try {
      final plugin = _ref.read(pluginsProvider).byId(track.pluginId);
      MediaSource? fresh;
      if (plugin != null && plugin.enabled) {
        debugPrint(
          '[PrismAura Playback] proactive background re-sign for "${track.title}" (quality=$quality)',
        );
        fresh = await _manager.getMediaSource(
          plugin,
          track,
          preferredQuality: quality,
          forceRefresh: true,
          background: true,
          isCancelled: () => token != _playToken,
        );
      }
      if (token != _playToken) return;
      fresh ??= await _tryLxSourceResolution(
        token,
        track,
        quality,
        forceRefresh: true,
      );
      if (token != _playToken || fresh == null || fresh.url.isEmpty) return;

      final poolKey = '${track.key}|$quality';
      _putPrefetchPool(poolKey, fresh);
      final swapped = _player.updateActiveProxySource(fresh);
      debugPrint(
        '[PrismAura Playback] proactive re-sign succeeded for "${track.title}" (proxySwapped=$swapped)',
      );
    } catch (e) {
      debugPrint(
        '[PrismAura Playback] proactive re-sign failed for "${track.title}": $e',
      );
    } finally {
      _proactiveRefreshInFlight = false;
    }
  }

  /// Refreshes ONLY the immediate +1 next track ~15s before EOF if its cached
  /// URL is missing or expiring soon, guaranteeing instant zero-retry auto-next.
  Future<void> _refreshImmediateNextIfStale(int token) async {
    final adj = _queue.adjacentIndices(nextCount: 1, prevCount: 0);
    if (adj.isEmpty) return;
    final nextIdx = adj.first;
    final tracks = _queue.tracks;
    if (nextIdx < 0 || nextIdx >= tracks.length) return;
    final nextTrack = tracks[nextIdx];
    final preferredQuality = _ref.read(settingsProvider).preferredQuality;
    final poolKey = '${nextTrack.key}|$preferredQuality';
    final existing = _prefetchPool[poolKey];
    final now = DateTime.now().millisecondsSinceEpoch;
    // Already fresh for at least 25 more seconds -> no work needed!
    if (existing != null && existing.expiresAtMs - now > 25000) return;
    if (_inflightPrefetch.containsKey(poolKey)) return;

    final plugin = _ref.read(pluginsProvider).byId(nextTrack.pluginId);
    if (plugin == null || !plugin.enabled) return;
    debugPrint('[PrismAura Prefetch] pre-EOF refresh +1 "${nextTrack.title}"');
    final future = _manager.getMediaSource(
      plugin,
      nextTrack,
      preferredQuality: preferredQuality,
      forceRefresh: true,
      background: true,
    );
    _inflightPrefetch[poolKey] = future;
    try {
      final src = await future;
      if (src != null && src.url.isNotEmpty && token == _playToken) {
        _putPrefetchPool(poolKey, src);
      }
    } catch (_) {
    } finally {
      _inflightPrefetch.remove(poolKey);
    }
  }

  Future<void> _prefetchAdjacentTracks(
    int token,
    String preferredQuality,
  ) async {
    final tracks = _queue.tracks;
    // Fetch next 3 + prev 2, then interleave [+1, -1, +2, -2, +3] so BOTH
    // Next and Prev are warmed up first instead of waiting for +2/+3 before -1.
    final raw = _queue.adjacentIndices(nextCount: 3, prevCount: 2);
    if (raw.isEmpty) return;
    final split = raw.length > 3 ? 3 : raw.length;
    final nextPart = raw.sublist(0, split);
    final prevPart = raw.sublist(split);
    final indices = <int>[];
    final maxLen = nextPart.length > prevPart.length
        ? nextPart.length
        : prevPart.length;
    for (var i = 0; i < maxLen; i++) {
      if (i < nextPart.length) indices.add(nextPart[i]);
      if (i < prevPart.length) indices.add(prevPart[i]);
    }

    final plugins = _ref.read(pluginsProvider);
    final gateEpoch = _prefetchGateEpoch;
    for (final idx in indices) {
      if (token != _playToken) return; // User switched track; stop starting new resolves
      if (gateEpoch != _prefetchGateEpoch && !_switching && _hasOpenedCurrentTrack) {
        return; // Current track buffer dropped or paused -> yield bandwidth immediately!
      }
      final neighbor = tracks[idx];
      final poolKey = '${neighbor.key}|$preferredQuality';
      final existing = _prefetchPool[poolKey];
      if (existing != null &&
          DateTime.now().millisecondsSinceEpoch < existing.expiresAtMs) {
        // URL is already warm; if the 512 KiB head wasn't cached yet, fetch it in background.
        if (!_player.isHeadCached(existing.source.url)) {
          unawaited(
            _player.prefetchAudioHead(existing.source).then((ok) {
              debugPrint(
                '[PrismAura Prefetch] head-fill "${neighbor.title}" (headCached=$ok)',
              );
            }),
          );
        }
        continue;
      }
      if (_inflightPrefetch.containsKey(poolKey)) continue;

      final plugin = plugins.byId(neighbor.pluginId);
      if (plugin == null || !plugin.enabled) continue;
      debugPrint('[PrismAura Prefetch] start "${neighbor.title}"');
      Future<MediaSource?> resolveNeighbor() async {
        MediaSource? src = await _manager.getMediaSource(
          plugin,
          neighbor,
          preferredQuality: preferredQuality,
          background: true,
        );
        if (src == null || src.url.isEmpty) {
          src = await _tryLxSourceResolution(token, neighbor, preferredQuality);
        }
        return src;
      }

      try {
        final future = resolveNeighbor();
        _inflightPrefetch[poolKey] = future;
        final src = await future;
        _inflightPrefetch.remove(poolKey);
        if (src != null && src.url.isNotEmpty) {
          _putPrefetchPool(poolKey, src);
          // Download the 512 KiB audio head concurrently without blocking the next
          // neighbor's URL resolution so +1 and -1 are both ready in ~1-2s!
          unawaited(
            _player.prefetchAudioHead(src).then((headOk) {
              debugPrint(
                '[PrismAura Prefetch] ready "${neighbor.title}" (headCached=$headOk)',
              );
            }),
          );
        }
      } catch (e) {
        _inflightPrefetch.remove(poolKey);
        debugPrint('[PrismAura Prefetch] failed "${neighbor.title}": $e');
      }
    }
  }

  Future<void> _loadLyrics(
    InstalledPlugin? plugin,
    MusicItem track,
    int token,
  ) async {
    try {
      List<LyricLine> parsed = const [];
      if (plugin != null && plugin.enabled && plugin.meta.capabilities.lyric) {
        final payload = await _manager.getLyric(plugin, track);
        if (payload != null) {
          parsed = LyricParser.parsePayload(payload);
          final wordCount = parsed.where((l) => l.isWordTimed).length;
          debugPrint(
            '[PrismAura Lyric] "${track.title}" keys=${payload.keys.toList()} lines=${parsed.length} wordTimed=$wordCount',
          );
        }
      } else if (track.rawLrc != null && track.rawLrc!.isNotEmpty) {
        parsed = LyricParser.parse(track.rawLrc!);
      }
      if (token != _playToken) return;
      state = state.copyWith(lyrics: parsed, lyricsLoading: false);
    } catch (_) {
      if (token != _playToken) return;
      state = state.copyWith(lyrics: const [], lyricsLoading: false);
    }
  }

  Future<void> _maybePrefetchRadar() async {
    if (_fetchingRadar || !_queue.needsRadarMore) return;
    final pluginId = _queue.radarPluginId;
    if (pluginId == null) return;
    final plugin = _ref.read(pluginsProvider).byId(pluginId);
    if (plugin == null || !plugin.enabled) return;

    _fetchingRadar = true;
    try {
      final res = await _manager.getPersonalRadar(
        plugin,
        page: _queue.radarNextPage,
      );
      _queue.appendRadarTracks(
        res.data,
        nextPage: res.nextPage ?? (_queue.radarNextPage + 1),
        isEnd: res.isEnd,
      );
      state = state.copyWith(
        queue: _queue.tracks,
        currentIndex: _queue.currentIndex,
      );
      _saveSnapshot();
    } catch (_) {
    } finally {
      _fetchingRadar = false;
    }
  }

  /// Supplies a freshly signed [MediaSource] directly to [LocalAudioStreamProxy]
  /// when an upstream CDN returns 401/403/410 or drops mid-stream, enabling
  /// seamless `Range: bytes=<cursor>-` continuation with zero playback stutter.
  Future<MediaSource?> _refreshSourceForProxy(
    int token,
    MusicItem track,
    String quality,
  ) async {
    if (token != _playToken) return null;
    try {
      final plugin = _ref.read(pluginsProvider).byId(track.pluginId);
      MediaSource? fresh;
      if (plugin != null && plugin.enabled) {
        debugPrint(
          '[PrismAura Playback] proxy auto re-sign for "${track.title}" (quality=$quality)',
        );
        fresh = await _manager.getMediaSource(
          plugin,
          track,
          preferredQuality: quality,
          forceRefresh: true,
          background: true,
          isCancelled: () => token != _playToken,
        );
      }
      if (token != _playToken) return null;
      fresh ??= await _tryLxSourceResolution(
        token,
        track,
        quality,
        forceRefresh: true,
      );
      if (token != _playToken || fresh == null || fresh.url.isEmpty) {
        return null;
      }
      _putPrefetchPool('${track.key}|$quality', fresh);
      return fresh;
    } catch (e) {
      debugPrint(
        '[PrismAura Playback] proxy auto re-sign failed for "${track.title}": $e',
      );
      return null;
    }
  }

  void _scheduleDiskCache(
    int token,
    MusicItem track,
    String preferredQuality,
    MediaSource source,
  ) {
    _diskCacheTimer?.cancel();
    // Dynamic sliding-window buffer: immediately push initial policy decision
    // instead of blindly expanding to a static size after 5s.
    final initial = _bufferCtrl.onProgress(
      trackKey: track.key,
      position: state.position,
      buffered: state.buffered,
      duration: state.duration,
      isPlaying: state.isPlaying,
    );
    _applyBufferDecision(initial);
  }

  /// Applies the latest [BufferDecision] from [DynamicBufferController]:
  /// - Dynamically updates `libmpv`'s sliding window (`readAheadSecs` / `maxBytes`).
  /// - Pauses read-ahead traffic (`readAheadSecs: 0`) when user pauses or offline
  ///   while keeping all existing buffered audio intact.
  /// - Strictly gates the adjacent `[+1, -1, +2, -2, +3]` prefetch pool:
  ///   only runs when current track buffer >= target, network is `good`, and no
  ///   emergency refill is active; cancels immediately if health drops.
  void _applyBufferDecision(BufferDecision decision) {
    if (_switching || _playingFromDiskCache || !_hasOpenedCurrentTrack) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final pauseChanged = _lastPausedReadAhead != decision.shouldPauseReadAhead;
    if (pauseChanged ||
        decision.mode != _lastLoggedMode ||
        decision.tier != _lastLoggedTier ||
        nowMs - _lastBufferLogMs >= 5000) {
      final reason = pauseChanged
          ? (decision.shouldPauseReadAhead
              ? (decision.mode == BufferStateMode.paused
                  ? 'pause_user'
                  : (decision.mode == BufferStateMode.offline
                      ? 'pause_offline'
                      : 'stop_high_water'))
              : (decision.mode == BufferStateMode.emergency
                  ? 'resume_low_water_or_seek'
                  : 'resume_fill'))
          : 'periodic';
      _lastPausedReadAhead = decision.shouldPauseReadAhead;
      _lastLoggedMode = decision.mode;
      _lastLoggedTier = decision.tier;
      _lastBufferLogMs = nowMs;
      debugPrint(
        '[PrismAura Buffer] ${_bufferCtrl.snapshot()} target=${decision.readAheadSecs}s pauseRead=${decision.shouldPauseReadAhead} reason=$reason maxMB=${(decision.maxBytes / (1024 * 1024)).toStringAsFixed(1)}',
      );
    }
    unawaited(_player.applyBufferWindow(
      readAheadSecs: decision.readAheadSecs,
      maxBytes: decision.maxBytes,
    ));
    if (decision.canPrefetchNext && !_lastCanPrefetchNext) {
      _lastCanPrefetchNext = true;
      final preferredQuality = _ref.read(settingsProvider).preferredQuality;
      unawaited(_prefetchAdjacentTracks(_playToken, preferredQuality));
    } else if (!decision.canPrefetchNext && _lastCanPrefetchNext) {
      _lastCanPrefetchNext = false;
      _prefetchGateEpoch++;
    }
  }

  @override
  void dispose() {
    _diskCacheTimer?.cancel();
    _networkRecoveryTimer?.cancel();
    _bufferingStallTimer?.cancel();
    _unexpectedPauseTimer?.cancel();
    _positionStallTimer?.cancel();
    _interruptionVerifyTimer?.cancel();
    _cachedDiskCache?.cancelActiveDownload();
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }
}

final playbackProvider =
    StateNotifierProvider<PlaybackNotifier, PlaybackState>((ref) {
  return PlaybackNotifier(ref);
});
