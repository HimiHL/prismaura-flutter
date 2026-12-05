import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/entities.dart';

class _CachedMediaEntry {
  _CachedMediaEntry(this.source, this.expiresAtMs);
  final MediaSource source;
  final int? expiresAtMs; // null => permanent (maxAge < 0)

  bool isExpired(int nowMs) => expiresAtMs != null && nowMs >= expiresAtMs!;
}

/// Implements PLUGIN_API §3.3 `MediaSource.maxAge` caching rules:
/// - `maxAge > 0`: cache for `maxAge` seconds
/// - `maxAge == 0`: do not cache & evict existing key
/// - `maxAge < 0`: permanent until invalidation / eviction
/// - omitted / non-finite: default 600 seconds
/// - results with `ekey` or `cek` are NEVER cached
/// - max 128 LRU entries, single entry JSON <= 64 KiB
class MediaSourceCache {
  MediaSourceCache({
    this.maxEntries = 128,
    this.maxEntryBytes = 64 * 1024,
    this.defaultTtlSec = 600,
    int Function()? clockMs,
  }) : _clockMs = clockMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int maxEntries;
  final int maxEntryBytes;
  final int defaultTtlSec;
  final int Function() _clockMs;

  final LinkedHashMap<String, _CachedMediaEntry> _entries = LinkedHashMap();

  String buildKey({
    required String pluginId,
    required String sourceHash,
    required Map<String, String> userVariables,
    required String songKey,
    required String quality,
  }) {
    final sortedKeys = userVariables.keys.toList()..sort();
    final configDigest = sha256
        .convert(utf8.encode(
            sortedKeys.map((k) => '$k=${userVariables[k]}').join('&')))
        .toString();
    return '$pluginId|$sourceHash|$configDigest|$songKey|${quality.toLowerCase()}';
  }

  MediaSource? get(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    if (entry.isExpired(_clockMs())) return null;
    // Touch LRU
    _entries[key] = entry;
    return entry.source;
  }

  void put(String key, MediaSource source) {
    if (source.hasEncryptionKey || source.url.isEmpty) {
      _entries.remove(key);
      return;
    }
    final maxAge = source.maxAge;
    if (maxAge != null && maxAge == 0) {
      _entries.remove(key);
      return;
    }
    final serializedBytes = utf8.encode(source.toCacheString()).length;
    if (serializedBytes > maxEntryBytes) return;

    int? expiresAt;
    if (maxAge == null || !maxAge.isFinite) {
      expiresAt = _clockMs() + defaultTtlSec * 1000;
    } else if (maxAge > 0) {
      expiresAt = _clockMs() + (maxAge * 1000).round();
    } else {
      expiresAt = null; // permanent
    }

    _entries.remove(key);
    _entries[key] = _CachedMediaEntry(source, expiresAt);
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  void invalidate(String key) => _entries.remove(key);

  void invalidatePlugin(String pluginId) {
    final prefix = '$pluginId|';
    _entries.removeWhere((k, _) => k.startsWith(prefix));
  }

  void clear() => _entries.clear();

  int get length => _entries.length;
}
