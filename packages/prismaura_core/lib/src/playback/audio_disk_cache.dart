import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../crypto/qmc2_cipher.dart';
import '../models/entities.dart';

/// Represents a cached local audio file and its actual resolved quality tag.
class CachedAudioHit {
  const CachedAudioHit({
    required this.path,
    required this.actualQuality,
  });

  final String path;
  final String actualQuality;
}

class _DiskCacheEntry {
  _DiskCacheEntry({
    required this.key,
    required this.path,
    required this.actualQuality,
    required this.sizeBytes,
    required this.modifiedMs,
  });

  final String key;
  final String path;
  final String actualQuality;
  final int sizeBytes;
  int modifiedMs;
}

/// Low-CPU, low-IOPS bounded LRU disk cache for streamed audio tracks.
///
/// Design goals:
/// - **Zero SQLite writes**: tracks entries in an in-memory LRU map hydrated
///   once from the cache directory's file metadata.
/// - **256 KiB write coalescing**: batches small TCP chunks before writing
///   sequentially to disk, slashing IOPS by ~30x.
/// - **Single active download**: switching tracks cancels any in-flight write
///   and deletes its `.part` file immediately.
/// - **Preserves actual quality & format extension**: filenames encode
///   `<hash>__<actualQuality>.<ext>` so libmpv probes formats instantaneously
///   and the UI keeps displaying the true quality badge (FLAC / HQ / SQ).
/// - **Plaintext storage for QMC2**: decrypts `ekey` streams on write so
///   subsequent plays & single-track loops run directly from `file://` in libmpv
///   with zero proxy / decryption / network overhead.
class AudioDiskCache {
  AudioDiskCache({
    required Future<Directory> Function() directoryProvider,
    int maxBytes = defaultMaxBytes,
    Dio? dio,
  })  : _directoryProvider = directoryProvider,
        _maxBytes = maxBytes < 0 ? 0 : maxBytes,
        _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 30),
              followRedirects: true,
              maxRedirects: 5,
            ));

  static const int defaultMaxBytes = 1024 * 1024 * 1024; // 1 GiB
  static const int maxSingleFileBytes = 120 * 1024 * 1024; // 120 MiB
  static const int minValidAudioBytes = 16 * 1024; // 16 KiB
  static const int _writeFlushThreshold = 256 * 1024; // 256 KiB
  static const Set<String> _knownExts = {
    'flac',
    'mp3',
    'm4a',
    'aac',
    'ogg',
    'opus',
    'wav',
    'audio',
  };

  final Future<Directory> Function() _directoryProvider;
  final Dio _dio;

  // Ordered oldest -> newest for O(1) LRU eviction.
  final LinkedHashMap<String, _DiskCacheEntry> _entries = LinkedHashMap();
  Directory? _dir;
  Future<void>? _initFuture;
  int _maxBytes;
  int _totalBytes = 0;

  CancelToken? _activeCancel;
  String? _activeKey;

  int get maxBytes => _maxBytes;
  int get totalBytes => _totalBytes;
  int get entryCount => _entries.length;
  bool get enabled => _maxBytes > 0;

  static String buildKey(String trackKey, String preferredQuality) {
    final normalizedQuality = preferredQuality.trim().toLowerCase();
    return sha256.convert(utf8.encode('$trackKey|$normalizedQuality')).toString();
  }

  static String _sanitizeToken(String raw, {String fallback = 'high'}) {
    final clean = raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]'), '');
    return clean.isEmpty ? fallback : clean;
  }

  static String _inferExtension(String contentType, String url) {
    final ct = contentType.toLowerCase();
    if (ct.contains('flac')) return 'flac';
    if (ct.contains('mpeg') || ct.contains('mp3')) return 'mp3';
    if (ct.contains('mp4') || ct.contains('m4a') || ct.contains('aac')) {
      return 'm4a';
    }
    if (ct.contains('ogg') || ct.contains('opus')) return 'ogg';
    if (ct.contains('wav')) return 'wav';

    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    for (final ext in const ['flac', 'mp3', 'm4a', 'aac', 'ogg', 'opus', 'wav']) {
      if (path.endsWith('.$ext')) return ext;
    }
    return 'audio';
  }

  Future<void> ensureInitialized() => _initFuture ??= _init();

  Future<void> _init() async {
    final dir = await _directoryProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _dir = dir;

    final scanned = <_DiskCacheEntry>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isNotEmpty
          ? entity.uri.pathSegments.last
          : '';
      if (name.endsWith('.part')) {
        unawaited(entity.delete().catchError((_) => entity));
        continue;
      }
      final dot = name.lastIndexOf('.');
      if (dot <= 0) continue;
      final ext = name.substring(dot + 1).toLowerCase();
      if (!_knownExts.contains(ext)) continue;

      final stem = name.substring(0, dot);
      final sep = stem.indexOf('__');
      final key = sep > 0 ? stem.substring(0, sep) : stem;
      final actualQuality = sep > 0 ? stem.substring(sep + 2) : 'high';
      if (key.length < 16) continue;

      try {
        final stat = await entity.stat();
        if (stat.size < minValidAudioBytes) {
          unawaited(entity.delete().catchError((_) => entity));
          continue;
        }
        scanned.add(_DiskCacheEntry(
          key: key,
          path: entity.path,
          actualQuality: actualQuality,
          sizeBytes: stat.size,
          modifiedMs: stat.modified.millisecondsSinceEpoch,
        ));
      } catch (_) {}
    }

    scanned.sort((a, b) => a.modifiedMs.compareTo(b.modifiedMs));
    _entries.clear();
    _totalBytes = 0;
    for (final e in scanned) {
      final prev = _entries.remove(e.key);
      if (prev != null) {
        _totalBytes = (_totalBytes - prev.sizeBytes).clamp(0, 1 << 62);
      }
      _entries[e.key] = e;
      _totalBytes += e.sizeBytes;
    }
    await _evictIfNeeded();
  }

  /// Fast O(1) lookup for a cached track at [preferredQuality].
  Future<CachedAudioHit?> getCachedAudio(
    String trackKey,
    String preferredQuality,
  ) async {
    if (!enabled) return null;
    await ensureInitialized();
    final key = buildKey(trackKey, preferredQuality);
    final entry = _entries[key];
    if (entry == null) return null;
    final file = File(entry.path);
    if (!await file.exists()) {
      _entries.remove(key);
      _totalBytes = (_totalBytes - entry.sizeBytes).clamp(0, 1 << 62);
      return null;
    }
    _entries.remove(key);
    entry.modifiedMs = DateTime.now().millisecondsSinceEpoch;
    _entries[key] = entry;
    unawaited(file.setLastModified(DateTime.now()).catchError((_) {}));
    return CachedAudioHit(path: entry.path, actualQuality: entry.actualQuality);
  }

  /// Synchronous in-memory lookup (after initialization) for hot paths.
  CachedAudioHit? peekCachedAudio(String trackKey, String preferredQuality) {
    if (!enabled) return null;
    final entry = _entries[buildKey(trackKey, preferredQuality)];
    if (entry == null) return null;
    return CachedAudioHit(path: entry.path, actualQuality: entry.actualQuality);
  }

  /// Cancels any currently running background cache download.
  void cancelActiveDownload() {
    final token = _activeCancel;
    _activeCancel = null;
    _activeKey = null;
    if (token != null && !token.isCancelled) {
      token.cancel('superseded');
    }
  }

  /// Commits a plaintext audio byte file already streamed by [LocalAudioStreamProxy]
  /// into the LRU disk cache (zero duplicate network download).
  /// Returns `null` if disabled, already cached, or invalid.
  Future<CachedAudioHit?> commitStreamedBytes({
    required String trackKey,
    required String preferredQuality,
    required String actualQuality,
    required String contentType,
    required String sourceUrl,
    required List<int> bytes,
  }) async {
    if (!enabled) return null;
    if (bytes.length < minValidAudioBytes ||
        bytes.length > maxSingleFileBytes ||
        bytes.length > _maxBytes) {
      return null;
    }
    await ensureInitialized();
    final dir = _dir;
    if (dir == null) return null;
    final key = buildKey(trackKey, preferredQuality);
    final existing = _entries[key];
    if (existing != null && await File(existing.path).exists()) {
      return CachedAudioHit(
        path: existing.path,
        actualQuality: existing.actualQuality,
      );
    }
    final cleanQuality = _sanitizeToken(
      actualQuality,
      fallback: _sanitizeToken(preferredQuality),
    );
    final ext = _inferExtension(contentType, sourceUrl);
    final finalPath =
        '${dir.path}${Platform.pathSeparator}${key}__$cleanQuality.$ext';
    final partPath = '${dir.path}${Platform.pathSeparator}$key.stream.part';
    final partFile = File(partPath);
    try {
      await partFile.writeAsBytes(bytes, flush: true);
      final prev = _entries.remove(key);
      if (prev != null) {
        _totalBytes = (_totalBytes - prev.sizeBytes).clamp(0, 1 << 62);
        await _safeDelete(File(prev.path));
      }
      final targetFile = File(finalPath);
      if (await targetFile.exists()) {
        await _safeDelete(targetFile);
      }
      await partFile.rename(finalPath);
      _entries[key] = _DiskCacheEntry(
        key: key,
        path: finalPath,
        actualQuality: cleanQuality,
        sizeBytes: bytes.length,
        modifiedMs: DateTime.now().millisecondsSinceEpoch,
      );
      _totalBytes += bytes.length;
      await _evictIfNeeded();
      return CachedAudioHit(path: finalPath, actualQuality: cleanQuality);
    } catch (_) {
      await _safeDelete(partFile);
      return null;
    }
  }

  /// Resolves the temp file path inside the cache dir for streaming writes.
  Future<Directory?> getCacheDirectory() async {
    if (!enabled) return null;
    await ensureInitialized();
    return _dir;
  }

  /// Registers a completed temp file streamed by [LocalAudioStreamProxy] into
  /// the LRU cache using atomic rename (low RAM, zero duplicate download).
  Future<CachedAudioHit?> commitTempFile({
    required String trackKey,
    required String preferredQuality,
    required String actualQuality,
    required String contentType,
    required String sourceUrl,
    required File tempFile,
    required int sizeBytes,
  }) async {
    if (!enabled ||
        sizeBytes < minValidAudioBytes ||
        sizeBytes > maxSingleFileBytes ||
        sizeBytes > _maxBytes) {
      await _safeDelete(tempFile);
      return null;
    }
    await ensureInitialized();
    final dir = _dir;
    if (dir == null) {
      await _safeDelete(tempFile);
      return null;
    }
    final key = buildKey(trackKey, preferredQuality);
    final existing = _entries[key];
    if (existing != null && await File(existing.path).exists()) {
      await _safeDelete(tempFile);
      return CachedAudioHit(
        path: existing.path,
        actualQuality: existing.actualQuality,
      );
    }
    final cleanQuality = _sanitizeToken(
      actualQuality,
      fallback: _sanitizeToken(preferredQuality),
    );
    final ext = _inferExtension(contentType, sourceUrl);
    final finalPath =
        '${dir.path}${Platform.pathSeparator}${key}__$cleanQuality.$ext';
    try {
      final prev = _entries.remove(key);
      if (prev != null) {
        _totalBytes = (_totalBytes - prev.sizeBytes).clamp(0, 1 << 62);
        await _safeDelete(File(prev.path));
      }
      final targetFile = File(finalPath);
      if (await targetFile.exists()) {
        await _safeDelete(targetFile);
      }
      await tempFile.rename(finalPath);
      _entries[key] = _DiskCacheEntry(
        key: key,
        path: finalPath,
        actualQuality: cleanQuality,
        sizeBytes: sizeBytes,
        modifiedMs: DateTime.now().millisecondsSinceEpoch,
      );
      _totalBytes += sizeBytes;
      await _evictIfNeeded();
      return CachedAudioHit(path: finalPath, actualQuality: cleanQuality);
    } catch (_) {
      await _safeDelete(tempFile);
      return null;
    }
  }

  /// Streams [source] sequentially into a `.part` file using a 256 KiB write
  /// buffer, then atomically renames to `<hash>__<actualQuality>.<ext>`.
  Future<CachedAudioHit?> cacheTrack({
    required String trackKey,
    required String preferredQuality,
    required MediaSource source,
  }) async {
    if (!enabled) return null;
    if (source.url.isEmpty) return null;
    if (!source.url.startsWith('http://') && !source.url.startsWith('https://')) {
      return null;
    }
    if (source.cek != null && source.cek!.trim().isNotEmpty) return null;

    await ensureInitialized();
    final dir = _dir;
    if (dir == null) return null;

    final key = buildKey(trackKey, preferredQuality);
    final existing = await getCachedAudio(trackKey, preferredQuality);
    if (existing != null) return existing;

    if (_activeKey == key && _activeCancel != null && !_activeCancel!.isCancelled) {
      return null;
    }

    cancelActiveDownload();
    final cancel = CancelToken();
    _activeCancel = cancel;
    _activeKey = key;

    final actualQuality = _sanitizeToken(
      source.quality ?? preferredQuality,
      fallback: _sanitizeToken(preferredQuality),
    );
    final partPath = '${dir.path}${Platform.pathSeparator}$key.part';
    final partFile = File(partPath);
    RandomAccessFile? raf;

    try {
      final resp = await _dio.get<ResponseBody>(
        source.url,
        cancelToken: cancel,
        options: Options(
          responseType: ResponseType.stream,
          headers: source.effectiveHeaders,
          validateStatus: (code) => code != null && code >= 200 && code < 300,
        ),
      );
      final body = resp.data;
      if (body == null) return null;

      final contentType =
          (resp.headers.value(Headers.contentTypeHeader) ?? '').toLowerCase();
      if (contentType.contains('text/html') ||
          contentType.contains('application/json') ||
          contentType.contains('text/plain')) {
        return null;
      }

      final contentLength =
          int.tryParse(resp.headers.value(Headers.contentLengthHeader) ?? '') ??
              -1;
      if (contentLength > maxSingleFileBytes ||
          (contentLength > 0 && contentLength > _maxBytes)) {
        return null;
      }

      final ext = _inferExtension(contentType, source.url);
      final finalPath =
          '${dir.path}${Platform.pathSeparator}${key}__$actualQuality.$ext';

      final qmc2 = (source.ekey != null && source.ekey!.trim().isNotEmpty)
          ? Qmc2Cipher.fromEkey(source.ekey!)
          : null;

      raf = await partFile.open(mode: FileMode.write);
      final builder = BytesBuilder(copy: false);
      var written = 0;

      await for (final chunk in body.stream) {
        if (cancel.isCancelled) {
          throw DioException.requestCancelled(
            requestOptions: resp.requestOptions,
            reason: 'cancelled',
          );
        }
        if (chunk.isEmpty) continue;
        if (written + builder.length + chunk.length > maxSingleFileBytes) {
          return null;
        }
        builder.add(chunk);
        if (builder.length >= _writeFlushThreshold) {
          final block = builder.takeBytes();
          if (qmc2 != null) {
            qmc2.decrypt(written, block);
          }
          await raf.writeFrom(block);
          written += block.length;
        }
      }

      if (builder.isNotEmpty) {
        final block = builder.takeBytes();
        if (qmc2 != null) {
          qmc2.decrypt(written, block);
        }
        await raf.writeFrom(block);
        written += block.length;
      }

      await raf.flush();
      await raf.close();
      raf = null;

      if (cancel.isCancelled || written < minValidAudioBytes) {
        await _safeDelete(partFile);
        return null;
      }
      if (contentLength > 0 && written < contentLength) {
        await _safeDelete(partFile);
        return null;
      }

      final prev = _entries.remove(key);
      if (prev != null) {
        _totalBytes = (_totalBytes - prev.sizeBytes).clamp(0, 1 << 62);
        await _safeDelete(File(prev.path));
      }
      final targetFile = File(finalPath);
      if (await targetFile.exists()) {
        await _safeDelete(targetFile);
      }
      await partFile.rename(finalPath);

      _entries[key] = _DiskCacheEntry(
        key: key,
        path: finalPath,
        actualQuality: actualQuality,
        sizeBytes: written,
        modifiedMs: DateTime.now().millisecondsSinceEpoch,
      );
      _totalBytes += written;
      await _evictIfNeeded();
      return CachedAudioHit(path: finalPath, actualQuality: actualQuality);
    } catch (_) {
      try {
        await raf?.close();
      } catch (_) {}
      await _safeDelete(partFile);
      return null;
    } finally {
      if (identical(_activeCancel, cancel)) {
        _activeCancel = null;
        _activeKey = null;
      }
    }
  }

  /// Updates the maximum cache budget in bytes (`0` disables disk caching and clears).
  Future<void> setMaxBytes(int bytes) async {
    _maxBytes = bytes < 0 ? 0 : bytes;
    await ensureInitialized();
    if (_maxBytes == 0) {
      await clear();
    } else {
      await _evictIfNeeded();
    }
  }

  /// Clears all cached audio files and resets usage to 0.
  Future<void> clear() async {
    cancelActiveDownload();
    await ensureInitialized();
    final dir = _dir;
    _entries.clear();
    _totalBytes = 0;
    if (dir == null || !await dir.exists()) return;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File) {
        await _safeDelete(entity);
      }
    }
  }

  Future<void> _evictIfNeeded() async {
    if (_totalBytes <= _maxBytes) return;
    final keys = _entries.keys.toList();
    for (final k in keys) {
      if (_totalBytes <= _maxBytes) break;
      final removed = _entries.remove(k);
      if (removed == null) continue;
      _totalBytes = (_totalBytes - removed.sizeBytes).clamp(0, 1 << 62);
      await _safeDelete(File(removed.path));
    }
  }

  Future<void> _safeDelete(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  void dispose() {
    cancelActiveDownload();
    _dio.close(force: true);
  }
}
