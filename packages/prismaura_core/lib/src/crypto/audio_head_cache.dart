import 'dart:collection';
import 'dart:typed_data';

import 'package:dio/dio.dart';

class CachedAudioHead {
  const CachedAudioHead({
    required this.url,
    required this.bytes,
    required this.contentType,
    this.totalLength,
  });

  final String url;
  final Uint8List bytes;
  final String contentType;
  final int? totalLength;
}

/// Bounded LRU in-memory cache storing the first ~512 KiB (~10-15s) of
/// upcoming/previous tracks for instant zero-latency playback start.
/// Hard memory cap: [maxTotalBytes] (default 3 MiB, max 6 tracks).
class AudioHeadCache {
  AudioHeadCache({
    Dio? dio,
    this.headBytesPerTrack = 512 * 1024,
    this.maxEntries = 6,
    this.maxTotalBytes = 3 * 1024 * 1024,
  }) : _dio = dio ?? Dio();

  final Dio _dio;
  final int headBytesPerTrack;
  final int maxEntries;
  final int maxTotalBytes;

  final LinkedHashMap<String, CachedAudioHead> _entries = LinkedHashMap();
  final Set<String> _inflight = {};
  int _totalBytes = 0;

  int get totalBytes => _totalBytes;
  int get length => _entries.length;

  CachedAudioHead? get(String url) {
    final entry = _entries.remove(url);
    if (entry == null) return null;
    _entries[url] = entry; // touch LRU
    return entry;
  }

  bool contains(String url) => _entries.containsKey(url);

  void remove(String url) {
    final removed = _entries.remove(url);
    if (removed != null) _totalBytes -= removed.bytes.length;
  }

  void put(CachedAudioHead entry) {
    if (entry.bytes.isEmpty || entry.bytes.length > maxTotalBytes) return;
    final old = _entries.remove(entry.url);
    if (old != null) _totalBytes -= old.bytes.length;

    _entries[entry.url] = entry;
    _totalBytes += entry.bytes.length;

    while (_entries.length > maxEntries || _totalBytes > maxTotalBytes) {
      final oldestKey = _entries.keys.first;
      final removed = _entries.remove(oldestKey);
      if (removed != null) _totalBytes -= removed.bytes.length;
    }
  }

  /// Prefetches the first [headBytesPerTrack] bytes of [url] in the background
  /// using a stream + early cancel so even CDNs ignoring `Range` only transfer 512 KiB.
  Future<bool> prefetch(
    String url, {
    Map<String, String> headers = const {},
  }) async {
    if (url.isEmpty || _entries.containsKey(url) || !_inflight.add(url)) {
      return _entries.containsKey(url);
    }
    final cancelToken = CancelToken();
    try {
      final reqHeaders = Map<String, dynamic>.from(headers);
      reqHeaders['Range'] = 'bytes=0-${headBytesPerTrack - 1}';

      final resp = await _dio.get<ResponseBody>(
        url,
        cancelToken: cancelToken,
        options: Options(
          headers: reqHeaders,
          responseType: ResponseType.stream,
          sendTimeout: const Duration(seconds: 6),
          receiveTimeout: const Duration(seconds: 8),
          validateStatus: (code) => code != null && (code == 200 || code == 206),
        ),
      );
      final body = resp.data;
      if (body == null) return false;

      int? totalLength;
      final contentRange = resp.headers.value('content-range');
      if (contentRange != null) {
        final slash = contentRange.lastIndexOf('/');
        if (slash >= 0) {
          totalLength = int.tryParse(contentRange.substring(slash + 1).trim());
        }
      }
      if (totalLength == null && resp.statusCode == 200) {
        totalLength = int.tryParse(resp.headers.value('content-length') ?? '');
      }

      final builder = BytesBuilder(copy: false);
      final serverHonoredRange = resp.statusCode == 206;
      try {
        await for (final chunk in body.stream) {
          final remaining = headBytesPerTrack - builder.length;
          if (remaining <= 0) break;
          if (chunk.length >= remaining) {
            builder.add(chunk.sublist(0, remaining));
            // Only abort socket if server ignored Range (200 OK); on 206 let
            // the 512 KiB response finish cleanly to avoid HttpException noise.
            if (!serverHonoredRange) {
              cancelToken.cancel('head_complete');
            }
            break;
          } else {
            builder.add(chunk);
          }
        }
      } on DioException catch (e) {
        if (e.type != DioExceptionType.cancel) rethrow;
      } catch (_) {
        // Ignore socket close error after intentional head-cap abort.
        if (builder.length < 4096) rethrow;
      }

      final bytes = builder.takeBytes();
      if (bytes.length < 4096) return false;
      // Guard against caching HTML/JSON error pages as audio bytes.
      final b0 = bytes[0];
      if (b0 == 0x3C /* '<' */ || b0 == 0x7B /* '{' */) return false;

      final ct = resp.headers.value('content-type') ?? 'application/octet-stream';
      put(CachedAudioHead(
        url: url,
        bytes: bytes,
        contentType: ct,
        totalLength: totalLength,
      ));
      return true;
    } catch (_) {
      return false;
    } finally {
      _inflight.remove(url);
    }
  }

  void clear() {
    _entries.clear();
    _totalBytes = 0;
  }
}
