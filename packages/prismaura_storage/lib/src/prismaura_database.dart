import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:sqlite3/sqlite3.dart';

/// Cross-platform SQLite storage repository for PrismAura.
/// Supports both persistent file DB (Windows/macOS/Android/iOS) and in-memory DB for unit tests.
class PrismauraStorage {
  PrismauraStorage._(this._db);

  final Database _db;

  static Future<PrismauraStorage> openPersistent({String? customPath}) async {
    final dbPath = customPath ?? await _defaultDbPath();
    final dir = Directory(p.dirname(dbPath));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final db = sqlite3.open(dbPath);
    final storage = PrismauraStorage._(db);
    storage._migrate();
    return storage;
  }

  factory PrismauraStorage.openInMemory() {
    final db = sqlite3.openInMemory();
    final storage = PrismauraStorage._(db);
    storage._migrate();
    return storage;
  }

  static Future<String> _defaultDbPath() async {
    final appSupport = await getApplicationSupportDirectory();
    return p.join(appSupport.path, 'prismaura', 'prismaura.db');
  }

  void _migrate() {
    _db.execute('PRAGMA journal_mode = WAL;');
    _db.execute('PRAGMA auto_vacuum = INCREMENTAL;');
    _db.execute('PRAGMA wal_autocheckpoint = 100;');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS plugins (
        id TEXT PRIMARY KEY,
        platform TEXT NOT NULL,
        meta_json TEXT NOT NULL,
        source_code TEXT NOT NULL,
        source_hash TEXT NOT NULL,
        install_url TEXT NOT NULL DEFAULT '',
        subscription_id TEXT,
        enabled INTEGER NOT NULL DEFAULT 1,
        sort_order INTEGER NOT NULL DEFAULT 0,
        user_variables_json TEXT NOT NULL DEFAULT '{}',
        updated_at_ms INTEGER NOT NULL DEFAULT 0
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS subscriptions (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        url TEXT NOT NULL,
        last_checked_at_ms INTEGER NOT NULL DEFAULT 0
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS favorites (
        track_key TEXT PRIMARY KEY,
        track_json TEXT NOT NULL,
        added_at_ms INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS playlists (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        artwork TEXT,
        tracks_json TEXT NOT NULL,
        created_at_ms INTEGER NOT NULL,
        updated_at_ms INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS history (
        track_key TEXT PRIMARY KEY,
        track_json TEXT NOT NULL,
        played_at_ms INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS kv_store (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
    ''');
  }

  void dispose() => _db.dispose();

  // --- Plugins ---

  List<InstalledPlugin> loadPlugins() {
    final rows = _db.select(
      'SELECT * FROM plugins ORDER BY sort_order ASC, updated_at_ms DESC',
    );
    return rows.map((row) {
      final metaJson =
          jsonDecode(row['meta_json'] as String) as Map<String, dynamic>;
      final varsJson = jsonDecode(row['user_variables_json'] as String)
          as Map<String, dynamic>;
      return InstalledPlugin(
        id: row['id'] as String,
        meta: PluginMeta.fromDescribeJson(metaJson),
        sourceCode: row['source_code'] as String,
        sourceHash: row['source_hash'] as String,
        installUrl: row['install_url'] as String? ?? '',
        subscriptionId: row['subscription_id'] as String?,
        enabled: (row['enabled'] as int) != 0,
        order: row['sort_order'] as int,
        userVariables: varsJson.map((k, v) => MapEntry(k, '$v')),
        updatedAtMs: row['updated_at_ms'] as int,
      );
    }).toList();
  }

  void upsertPlugin(InstalledPlugin plugin) {
    _db.execute(
      '''
      INSERT INTO plugins (
        id, platform, meta_json, source_code, source_hash,
        install_url, subscription_id, enabled, sort_order,
        user_variables_json, updated_at_ms
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        platform = excluded.platform,
        meta_json = excluded.meta_json,
        source_code = excluded.source_code,
        source_hash = excluded.source_hash,
        install_url = excluded.install_url,
        subscription_id = excluded.subscription_id,
        enabled = excluded.enabled,
        sort_order = excluded.sort_order,
        user_variables_json = excluded.user_variables_json,
        updated_at_ms = excluded.updated_at_ms
      ''',
      [
        plugin.id,
        plugin.platform,
        jsonEncode(plugin.meta.toJson()),
        plugin.sourceCode,
        plugin.sourceHash,
        plugin.installUrl,
        plugin.subscriptionId,
        plugin.enabled ? 1 : 0,
        plugin.order,
        jsonEncode(plugin.userVariables),
        plugin.updatedAtMs,
      ],
    );
  }

  void deletePlugin(String pluginId) {
    _db.execute('DELETE FROM plugins WHERE id = ?', [pluginId]);
  }

  /// Atomically persists the display/priority order (`0..n-1`) for installed plugins.
  void updatePluginOrders(List<String> orderedIds) {
    if (orderedIds.isEmpty) return;
    _db.execute('BEGIN TRANSACTION');
    try {
      final stmt = _db.prepare('UPDATE plugins SET sort_order = ? WHERE id = ?');
      try {
        for (var i = 0; i < orderedIds.length; i++) {
          stmt.execute([i, orderedIds[i]]);
        }
      } finally {
        stmt.dispose();
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // --- Subscriptions ---

  List<PluginSubscription> loadSubscriptions() {
    final rows = _db.select('SELECT * FROM subscriptions ORDER BY name ASC');
    return rows
        .map((r) => PluginSubscription(
              id: r['id'] as String,
              name: r['name'] as String,
              url: r['url'] as String,
              lastCheckedAtMs: r['last_checked_at_ms'] as int,
            ))
        .toList();
  }

  void upsertSubscription(PluginSubscription sub) {
    _db.execute(
      '''
      INSERT INTO subscriptions (id, name, url, last_checked_at_ms)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        name = excluded.name,
        url = excluded.url,
        last_checked_at_ms = excluded.last_checked_at_ms
      ''',
      [sub.id, sub.name, sub.url, sub.lastCheckedAtMs],
    );
  }

  void deleteSubscriptionAndPlugins(String subscriptionId) {
    _db.execute('DELETE FROM plugins WHERE subscription_id = ?', [subscriptionId]);
    _db.execute('DELETE FROM subscriptions WHERE id = ?', [subscriptionId]);
  }

  // --- Favorites ---

  List<MusicItem> loadFavorites() {
    final rows =
        _db.select('SELECT track_json FROM favorites ORDER BY added_at_ms DESC');
    return rows
        .map((r) => MusicItem.fromStorageJson(
            jsonDecode(r['track_json'] as String) as Map<String, dynamic>))
        .toList();
  }

  void toggleFavorite(MusicItem track) {
    final existing = _db.select(
      'SELECT 1 FROM favorites WHERE track_key = ?',
      [track.key],
    );
    if (existing.isNotEmpty) {
      _db.execute('DELETE FROM favorites WHERE track_key = ?', [track.key]);
    } else {
      _db.execute(
        'INSERT OR REPLACE INTO favorites (track_key, track_json, added_at_ms) VALUES (?, ?, ?)',
        [
          track.key,
          jsonEncode(track.toStorageJson()),
          DateTime.now().millisecondsSinceEpoch,
        ],
      );
    }
  }

  bool isFavorite(String trackKey) {
    final rows = _db.select(
      'SELECT 1 FROM favorites WHERE track_key = ?',
      [trackKey],
    );
    return rows.isNotEmpty;
  }

  // --- Local Playlists ---

  List<LocalPlaylist> loadPlaylists() {
    final rows =
        _db.select('SELECT * FROM playlists ORDER BY updated_at_ms DESC');
    return rows.map((r) {
      final tracksRaw = jsonDecode(r['tracks_json'] as String) as List;
      return LocalPlaylist(
        id: r['id'] as String,
        title: r['title'] as String,
        artwork: r['artwork'] as String?,
        tracks: tracksRaw
            .whereType<Map>()
            .map((e) => MusicItem.fromStorageJson(Map<String, dynamic>.from(e)))
            .toList(),
        createdAtMs: r['created_at_ms'] as int,
        updatedAtMs: r['updated_at_ms'] as int,
      );
    }).toList();
  }

  void upsertPlaylist(LocalPlaylist playlist) {
    _db.execute(
      '''
      INSERT INTO playlists (id, title, artwork, tracks_json, created_at_ms, updated_at_ms)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        title = excluded.title,
        artwork = excluded.artwork,
        tracks_json = excluded.tracks_json,
        updated_at_ms = excluded.updated_at_ms
      ''',
      [
        playlist.id,
        playlist.title,
        playlist.artwork,
        jsonEncode(playlist.tracks.map((e) => e.toStorageJson()).toList()),
        playlist.createdAtMs,
        playlist.updatedAtMs,
      ],
    );
  }

  void deletePlaylist(String id) {
    _db.execute('DELETE FROM playlists WHERE id = ?', [id]);
  }

  // --- History ---

  List<MusicItem> loadHistory({int limit = 200}) {
    final rows = _db.select(
      'SELECT track_json FROM history ORDER BY played_at_ms DESC LIMIT ?',
      [limit],
    );
    return rows
        .map((r) => MusicItem.fromStorageJson(
            jsonDecode(r['track_json'] as String) as Map<String, dynamic>))
        .toList();
  }

  void recordHistory(MusicItem track) {
    _db.execute(
      'INSERT OR REPLACE INTO history (track_key, track_json, played_at_ms) VALUES (?, ?, ?)',
      [
        track.key,
        jsonEncode(track.toStorageJson()),
        DateTime.now().millisecondsSinceEpoch,
      ],
    );
    _db.execute('''
      DELETE FROM history WHERE track_key NOT IN (
        SELECT track_key FROM history ORDER BY played_at_ms DESC LIMIT 200
      )
    ''');
  }

  // --- Key-Value (Settings, Search History, Resume Snapshot, Lyric Calibration) ---

  String? getKv(String key) {
    final rows = _db.select('SELECT value FROM kv_store WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  void setKv(String key, String value) {
    _db.execute(
      'INSERT OR REPLACE INTO kv_store (key, value) VALUES (?, ?)',
      [key, value],
    );
  }

  QueueSnapshot? loadResumeSnapshot() {
    final raw = getKv('resume_snapshot');
    if (raw == null || raw.isEmpty) return null;
    try {
      return QueueSnapshot.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  void saveResumeSnapshot(QueueSnapshot snapshot) {
    setKv('resume_snapshot', jsonEncode(snapshot.toJson()));
  }

  List<String> loadSearchHistory() {
    final raw = getKv('search_history');
    if (raw == null || raw.isEmpty) return const [];
    try {
      return (jsonDecode(raw) as List).map((e) => '$e').toList();
    } catch (_) {
      return const [];
    }
  }

  void addSearchHistory(String query) {
    final clean = query.trim();
    if (clean.isEmpty) return;
    final list = loadSearchHistory().where((e) => e != clean).toList();
    list.insert(0, clean);
    setKv('search_history', jsonEncode(list.take(20).toList()));
  }

  void clearSearchHistory() => setKv('search_history', '[]');

  Map<String, dynamic> loadSettings() {
    final raw = getKv('settings');
    if (raw == null || raw.isEmpty) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  void saveSettings(Map<String, dynamic> settings) {
    setKv('settings', jsonEncode(settings));
  }

  // --- Backup & Restore (excludes cloud cache & credentials per ARCHITECTURE.md) ---

  LibraryBackup exportBackup() => LibraryBackup(
        schemaVersion: 1,
        exportedAtMs: DateTime.now().millisecondsSinceEpoch,
        favorites: loadFavorites(),
        playlists: loadPlaylists(),
        history: loadHistory(),
        searchHistory: loadSearchHistory(),
        settings: loadSettings(),
      );

  void importBackup(LibraryBackup backup) {
    _db.execute('BEGIN TRANSACTION');
    try {
      _db.execute('DELETE FROM favorites');
      var ts = DateTime.now().millisecondsSinceEpoch;
      for (final fav in backup.favorites) {
        _db.execute(
          'INSERT OR REPLACE INTO favorites (track_key, track_json, added_at_ms) VALUES (?, ?, ?)',
          [fav.key, jsonEncode(fav.toStorageJson()), ts--],
        );
      }

      _db.execute('DELETE FROM playlists');
      for (final pl in backup.playlists) {
        upsertPlaylist(pl);
      }

      _db.execute('DELETE FROM history');
      ts = DateTime.now().millisecondsSinceEpoch;
      for (final item in backup.history) {
        _db.execute(
          'INSERT OR REPLACE INTO history (track_key, track_json, played_at_ms) VALUES (?, ?, ?)',
          [item.key, jsonEncode(item.toStorageJson()), ts--],
        );
      }

      setKv('search_history', jsonEncode(backup.searchHistory));
      saveSettings(backup.settings);
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }
}
