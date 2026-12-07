import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../widgets/artwork_image.dart';

/// Lightweight, zero-dependency disk cache for album artwork on mobile.
///
/// Key properties:
/// - **Disk persistence** under `<cacheDir>/artwork_cache_v1` with 80 MiB LRU cap
///   so covers never re-download across app restarts.
/// - **In-flight deduplication**: foreground cover, blurred background, and lock-screen
///   MediaSession share a single HTTP request per URL.
/// - **Audio-first network deferral**: when [setAudioPriorityBusy] is `true`
///   (track resolving / initial audio buffering), uncached cover downloads wait
///   up to 2.5s so weak-network bandwidth goes 100% to audio playback first.
///   Already-cached covers still return synchronously with 0ms delay.
/// - **Bounded concurrency** (max 3 simultaneous cover downloads) so list scrolling
///   never saturates slow connections.
class ArtworkDiskCache {
  ArtworkDiskCache._();

  static final ArtworkDiskCache instance = ArtworkDiskCache._();

  static const int maxTotalBytes = 80 * 1024 * 1024; // 80 MiB
  static const int maxSingleImageBytes = 4 * 1024 * 1024; // 4 MiB
  static const int _maxConcurrentDownloads = 3;
  static const Duration _maxAudioDeferral = Duration(milliseconds: 2500);

  Directory? _dir;
  Future<Directory?>? _dirInit;
  final Map<String, File> _memIndex = {};
  final Map<String, Future<File?>> _inflight = {};
  final Queue<Completer<void>> _downloadWaiters = Queue<Completer<void>>();
  int _activeDownloads = 0;

  bool _audioPriorityBusy = false;
  Timer? _audioBusySafetyTimer;
  Completer<void>? _audioReadyCompleter;

  int _writesSincePrune = 0;
  bool _pruning = false;

  HttpClient? _httpClient;

  HttpClient get _client => _httpClient ??= (HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..maxConnectionsPerHost = 3
    ..userAgent =
        'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148');

  /// Called by MobileShell when playback is resolving/buffering a track.
  /// Uncached cover fetches yield until audio is ready (capped at 2.5s).
  void setAudioPriorityBusy(bool busy) {
    if (_audioPriorityBusy == busy) return;
    _audioPriorityBusy = busy;
    _audioBusySafetyTimer?.cancel();
    _audioBusySafetyTimer = null;

    if (busy) {
      _audioReadyCompleter ??= Completer<void>();
      _audioBusySafetyTimer = Timer(_maxAudioDeferral, () {
        setAudioPriorityBusy(false);
      });
    } else {
      final c = _audioReadyCompleter;
      _audioReadyCompleter = null;
      if (c != null && !c.isCompleted) {
        c.complete();
      }
    }
  }

  Future<Directory?> _ensureDir() {
    if (_dir != null) return Future.value(_dir);
    return _dirInit ??= _initDir();
  }

  Future<Directory?> _initDir() async {
    try {
      final base = await getApplicationCacheDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}artwork_cache_v1');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      _dir = dir;
      return dir;
    } catch (_) {
      _dirInit = null;
      return null;
    }
  }

  /// Fast synchronous check for already-known cached cover files.
  File? getCachedFileSync(String url) {
    final clean = cleanArtworkUrl(url);
    if (!clean.startsWith('http')) return null;
    final key = _hashKey(clean);
    final known = _memIndex[key];
    if (known != null) return known;
    final dir = _dir;
    if (dir == null) return null;
    final file = File('${dir.path}${Platform.pathSeparator}$key.img');
    if (file.existsSync() && file.lengthSync() > 0) {
      _memIndex[key] = file;
      return file;
    }
    return null;
  }

  /// Returns cached cover file from disk if present, otherwise downloads it
  /// (yielding to active audio buffering and sharing in-flight requests).
  Future<File?> getOrFetch(String url) async {
    final clean = cleanArtworkUrl(url);
    if (!clean.startsWith('http')) return null;
    final key = _hashKey(clean);

    final syncHit = getCachedFileSync(clean);
    if (syncHit != null) return syncHit;

    final existing = _inflight[key];
    if (existing != null) return existing;

    final future = _fetchAndCache(clean, key);
    _inflight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inflight[key], future)) {
        _inflight.remove(key);
      }
    }
  }

  Future<File?> _fetchAndCache(String cleanUrl, String key) async {
    final dir = await _ensureDir();
    if (dir == null) return null;

    final target = File('${dir.path}${Platform.pathSeparator}$key.img');
    try {
      if (await target.exists() && await target.length() > 0) {
        _memIndex[key] = target;
        return target;
      }
    } catch (_) {}

    // Yield to audio buffering so weak-network bandwidth goes to audio first.
    if (_audioPriorityBusy) {
      final waiter = _audioReadyCompleter;
      if (waiter != null && !waiter.isCompleted) {
        await waiter.future.timeout(_maxAudioDeferral, onTimeout: () {});
      }
    }

    await _acquireDownloadSlot();
    try {
      final uri = Uri.tryParse(cleanUrl);
      if (uri == null) return null;

      final req = await _client.getUrl(uri).timeout(const Duration(seconds: 12));
      final headers = artworkRequestHeaders(cleanUrl);
      headers?.forEach((k, v) => req.headers.set(k, v));

      final resp = await req.close().timeout(const Duration(seconds: 15));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.drain<void>();
        return null;
      }
      if (resp.contentLength > maxSingleImageBytes) {
        await resp.drain<void>();
        return null;
      }

      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in resp) {
        total += chunk.length;
        if (total > maxSingleImageBytes) return null;
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      if (bytes.isEmpty) return null;

      final tmp = File('${dir.path}${Platform.pathSeparator}$key.tmp');
      await tmp.writeAsBytes(bytes, flush: false);
      try {
        await tmp.rename(target.path);
      } catch (_) {
        await target.writeAsBytes(bytes, flush: false);
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }

      _memIndex[key] = target;
      _writesSincePrune++;
      if (_writesSincePrune >= 25) {
        _writesSincePrune = 0;
        unawaited(_pruneIfNeeded(dir));
      }
      return target;
    } catch (_) {
      return null;
    } finally {
      _releaseDownloadSlot();
    }
  }

  Future<void> _acquireDownloadSlot() async {
    if (_activeDownloads < _maxConcurrentDownloads) {
      _activeDownloads++;
      return;
    }
    final c = Completer<void>();
    _downloadWaiters.addLast(c);
    await c.future;
  }

  void _releaseDownloadSlot() {
    if (_downloadWaiters.isNotEmpty) {
      final next = _downloadWaiters.removeFirst();
      if (!next.isCompleted) next.complete();
    } else if (_activeDownloads > 0) {
      _activeDownloads--;
    }
  }

  Future<void> _pruneIfNeeded(Directory dir) async {
    if (_pruning) return;
    _pruning = true;
    try {
      final entries = <({File file, int size, DateTime modified})>[];
      var total = 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (entity.path.endsWith('.tmp')) {
          try {
            await entity.delete();
          } catch (_) {}
          continue;
        }
        try {
          final stat = await entity.stat();
          total += stat.size;
          entries.add((file: entity, size: stat.size, modified: stat.modified));
        } catch (_) {}
      }
      if (total <= maxTotalBytes) return;

      entries.sort((a, b) => a.modified.compareTo(b.modified));
      final targetBytes = (maxTotalBytes * 0.8).round();
      for (final e in entries) {
        if (total <= targetBytes) break;
        try {
          await e.file.delete();
          total -= e.size;
          _memIndex.removeWhere((_, f) => f.path == e.file.path);
        } catch (_) {}
      }
    } catch (_) {
    } finally {
      _pruning = false;
    }
  }

  /// Deterministic 64-bit FNV-1a hex hash (fast, pure Dart, zero extra packages).
  static String _hashKey(String input) {
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    for (var i = 0; i < input.length; i++) {
      final c = input.codeUnitAt(i);
      h1 ^= c;
      h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
      h2 ^= (c ^ (i & 0xFF));
      h2 = (h2 * 0x85ebca6b) & 0xFFFFFFFF;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
  }
}
