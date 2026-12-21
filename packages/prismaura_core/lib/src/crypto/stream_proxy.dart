import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;

import 'audio_head_cache.dart';
import 'qmc2_cipher.dart';

class _ProxyRegistration {
  _ProxyRegistration({
    required this.targetUrl,
    required this.headers,
    required this.cipher,
  });

  final String targetUrl;
  final Map<String, String> headers;
  final Qmc2Cipher? cipher;
}

/// Local loopback HTTP streaming proxy that:
/// 1. Serves precached head bytes (~10s) from [AudioHeadCache] at 0ms latency
///    and seamlessly streams the remaining tail via upstream HTTP `Range`.
/// 2. Transparently decrypts QMC2 audio streams on the fly with full `Range` seeking.
class LocalAudioStreamProxy {
  LocalAudioStreamProxy({
    Dio? dio,
    AudioHeadCache? headCache,
    this.onUpstreamError,
  })  : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 20),
              followRedirects: true,
              maxRedirects: 5,
            )),
        headCache = headCache ?? AudioHeadCache(dio: dio);

  final Dio _dio;
  final AudioHeadCache headCache;
  void Function(String targetUrl, int statusCode, String message)?
      onUpstreamError;
  final Map<String, _ProxyRegistration> _sessions = {};
  final Random _random = Random.secure();
  HttpServer? _server;

  int get port => _server?.port ?? 0;
  bool get isRunning => _server != null;

  Future<void> start() async {
    if (_server != null) return;
    _server = await shelf_io.serve(
      _handleRequest,
      InternetAddress.loopbackIPv4,
      0,
    );
  }

  Future<void> stop() async {
    _sessions.clear();
    headCache.clear();
    await _server?.close(force: true);
    _server = null;
  }

  /// Registers a stream and returns a loopback URL ready for `media_kit`.
  Future<String> register({
    required String targetUrl,
    Map<String, String> headers = const {},
    Qmc2Cipher? qmc2Cipher,
  }) async {
    await start();
    final token = List.generate(
      16,
      (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();

    if (_sessions.length >= 16) {
      _sessions.remove(_sessions.keys.first);
    }
    _sessions[token] = _ProxyRegistration(
      targetUrl: targetUrl,
      headers: Map<String, String>.from(headers),
      cipher: qmc2Cipher,
    );
    return 'http://127.0.0.1:${_server!.port}/stream/$token';
  }

  Future<shelf.Response> _handleRequest(shelf.Request req) async {
    final segments = req.url.pathSegments;
    if (segments.length != 2 || segments[0] != 'stream') {
      return shelf.Response.notFound('Not found');
    }
    final reg = _sessions[segments[1]];
    if (reg == null) {
      return shelf.Response.notFound('Stream expired');
    }

    final rangeHeader = req.headers['range'];
    final reqStart = _parseStartOffset(null, rangeHeader);
    final reqEnd = _parseEndOffset(rangeHeader);

    // Fast path: serve from precached head bytes (0ms latency) and stream tail seamlessly.
    final cached = headCache.get(reg.targetUrl);
    if (cached != null && reqStart < cached.bytes.length) {
      return _serveWithHeadCache(reg, cached, reqStart, reqEnd, rangeHeader != null);
    }

    return _serveFromUpstream(reg, rangeHeader);
  }

  shelf.Response _serveWithHeadCache(
    _ProxyRegistration reg,
    CachedAudioHead cached,
    int start,
    int? requestedEnd,
    bool isRangeRequest,
  ) {
    final total = cached.totalLength;
    final headLen = cached.bytes.length;
    final effectiveEnd = requestedEnd ?? (total != null ? total - 1 : null);
    final cipher = reg.cipher;

    // Entire requested slice fits inside cached head bytes!
    if (effectiveEnd != null && effectiveEnd < headLen) {
      final slice = Uint8List.fromList(cached.bytes.sublist(start, effectiveEnd + 1));
      if (cipher != null) cipher.decrypt(start, slice);
      return shelf.Response(
        isRangeRequest ? 206 : 200,
        body: slice,
        headers: {
          'content-type': cached.contentType,
          'content-length': '${slice.length}',
          'accept-ranges': 'bytes',
          if (isRangeRequest && total != null)
            'content-range': 'bytes $start-$effectiveEnd/$total',
        },
      );
    }

    // Stream cached head immediately, then seamlessly stitch upstream tail from `headLen`.
    // Start the upstream tail request in parallel with yielding the cached head so
    // TCP/TLS handshake overlaps with libmpv decoding the first 512 KiB from RAM.
    Stream<List<int>> combinedStream() async* {
      final tailCancel = CancelToken();
      Future<Response<ResponseBody>?>? tailFuture;
      if (total == null || headLen < total) {
        final tailRange = effectiveEnd != null
            ? 'bytes=$headLen-$effectiveEnd'
            : 'bytes=$headLen-';
        final upstreamHeaders = Map<String, dynamic>.from(reg.headers)
          ..['Range'] = tailRange;
        tailFuture = _dio
            .get<ResponseBody>(
              reg.targetUrl,
              cancelToken: tailCancel,
              options: Options(
                headers: upstreamHeaders,
                responseType: ResponseType.stream,
                validateStatus: (_) => true,
                followRedirects: true,
              ),
            )
            .then<Response<ResponseBody>?>((r) => r, onError: (_) => null);
      }

      try {
        final headSlice = Uint8List.fromList(cached.bytes.sublist(start));
        if (cipher != null) cipher.decrypt(start, headSlice);
        yield headSlice;

        if (tailFuture == null) return;

        final resp = await tailFuture;
        final body = resp?.data;
        final status = resp?.statusCode ?? 0;
        if (body == null || status < 200 || status >= 300) {
          if (!tailCancel.isCancelled) {
            onUpstreamError?.call(
              reg.targetUrl,
              status,
              status == 0
                  ? 'Upstream tail connection failed'
                  : 'Upstream tail HTTP $status',
            );
          }
          return;
        }

        // If upstream ignored Range and returned 200 OK from byte 0, skip
        // the already-yielded `headLen` bytes instead of duplicating them!
        var skipBytes = status == 200 ? headLen : 0;
        var cursor = headLen;
        await for (final chunk in body.stream) {
          List<int> slice = chunk;
          if (skipBytes > 0) {
            if (slice.length <= skipBytes) {
              skipBytes -= slice.length;
              continue;
            }
            slice = slice.sublist(skipBytes);
            skipBytes = 0;
          }
          if (cipher == null) {
            yield slice;
          } else {
            final buf = Uint8List.fromList(slice);
            cipher.decrypt(cursor, buf);
            yield buf;
          }
          cursor += slice.length;
        }
      } catch (e) {
        if (!tailCancel.isCancelled) {
          onUpstreamError?.call(reg.targetUrl, 0, 'Upstream tail stream error: $e');
        }
      } finally {
        if (!tailCancel.isCancelled) {
          tailCancel.cancel('stream_closed');
        }
      }
    }

    final respHeaders = <String, Object>{
      'content-type': cached.contentType,
      'accept-ranges': 'bytes',
    };
    if (total != null) {
      final endByte = effectiveEnd ?? (total - 1);
      respHeaders['content-length'] = '${endByte - start + 1}';
      if (isRangeRequest) {
        respHeaders['content-range'] = 'bytes $start-$endByte/$total';
      }
    }
    return shelf.Response(
      isRangeRequest ? 206 : 200,
      body: combinedStream(),
      headers: respHeaders,
    );
  }

  Future<shelf.Response> _serveFromUpstream(
    _ProxyRegistration reg,
    String? rangeHeader,
  ) async {
    final upstreamHeaders = Map<String, dynamic>.from(reg.headers);
    if (rangeHeader != null && rangeHeader.isNotEmpty) {
      upstreamHeaders['Range'] = rangeHeader;
    }

    try {
      final response = await _dio.get<ResponseBody>(
        reg.targetUrl,
        options: Options(
          headers: upstreamHeaders,
          responseType: ResponseType.stream,
          validateStatus: (_) => true,
          followRedirects: true,
        ),
      );

      final statusCode = response.statusCode ?? 502;
      if (statusCode == 401 ||
          statusCode == 403 ||
          statusCode == 410 ||
          statusCode >= 500) {
        onUpstreamError?.call(
          reg.targetUrl,
          statusCode,
          'Upstream HTTP $statusCode',
        );
      }
      final body = response.data;
      if (body == null) return shelf.Response(statusCode);

      final respHeaders = <String, Object>{};
      final contentType = response.headers.value('content-type');
      respHeaders['content-type'] =
          (contentType != null && contentType.isNotEmpty)
              ? contentType
              : 'application/octet-stream';

      final contentLength = response.headers.value('content-length');
      if (contentLength != null) respHeaders['content-length'] = contentLength;

      final contentRange = response.headers.value('content-range');
      if (contentRange != null) respHeaders['content-range'] = contentRange;

      final acceptRanges = response.headers.value('accept-ranges');
      if (acceptRanges != null) respHeaders['accept-ranges'] = acceptRanges;

      final startOffset = _parseStartOffset(contentRange, rangeHeader);
      final cipher = reg.cipher;

      int? totalLength;
      if (contentRange != null) {
        final slash = contentRange.lastIndexOf('/');
        if (slash >= 0) {
          totalLength = int.tryParse(contentRange.substring(slash + 1).trim());
        }
      }
      totalLength ??=
          (startOffset == 0 && contentLength != null)
              ? int.tryParse(contentLength)
              : null;

      // Passively populate AudioHeadCache while streaming from offset 0 so
      // switching back to this track later (Prev) is a 0ms RAM hit at zero extra cost.
      final ct = respHeaders['content-type'] as String;
      final ctLower = ct.toLowerCase();
      final isAudioLike = !ctLower.startsWith('text/') &&
          !ctLower.contains('json') &&
          !ctLower.contains('mpegurl');
      final shouldCaptureHead =
          startOffset == 0 &&
          (statusCode == 200 || statusCode == 206) &&
          isAudioLike &&
          !headCache.contains(reg.targetUrl);

      if (cipher == null && !shouldCaptureHead) {
        return shelf.Response(
          statusCode,
          body: body.stream.map((chunk) => chunk),
          headers: respHeaders,
        );
      }

      Stream<List<int>> teeStream() async* {
        final capture = shouldCaptureHead ? BytesBuilder(copy: false) : null;
        var captured = false;
        var cursor = startOffset;
        try {
          await for (final chunk in body.stream) {
            if (capture != null && !captured) {
              final remaining = headCache.headBytesPerTrack - capture.length;
              if (remaining > 0) {
                if (chunk.length >= remaining) {
                  capture.add(chunk.sublist(0, remaining));
                  captured = true;
                  headCache.put(CachedAudioHead(
                    url: reg.targetUrl,
                    bytes: capture.takeBytes(),
                    contentType: ct,
                    totalLength: totalLength,
                  ));
                } else {
                  capture.add(chunk);
                }
              }
            }
            if (cipher == null) {
              yield chunk;
            } else {
              final buf = Uint8List.fromList(chunk);
              cipher.decrypt(cursor, buf);
              yield buf;
            }
            cursor += chunk.length;
          }
          if (capture != null &&
              !captured &&
              capture.length > 0 &&
              (capture.length >= 128 * 1024 ||
                  (totalLength != null && capture.length >= totalLength))) {
            headCache.put(CachedAudioHead(
              url: reg.targetUrl,
              bytes: capture.takeBytes(),
              contentType: ct,
              totalLength: totalLength,
            ));
          }
        } catch (e) {
          onUpstreamError?.call(reg.targetUrl, 0, 'Upstream stream error: $e');
          rethrow;
        }
      }

      return shelf.Response(
        statusCode,
        body: teeStream(),
        headers: respHeaders,
      );
    } catch (e) {
      onUpstreamError?.call(reg.targetUrl, 502, 'Proxy error: $e');
      return shelf.Response.internalServerError(body: 'Proxy error: $e');
    }
  }

  static final RegExp _contentRangeStart = RegExp(r'bytes\s+(\d+)-');
  static final RegExp _reqRange = RegExp(r'bytes=(\d+)-(\d*)');

  int _parseStartOffset(String? contentRange, String? reqRange) {
    if (contentRange != null) {
      final m = _contentRangeStart.firstMatch(contentRange);
      if (m != null) return int.tryParse(m.group(1)!) ?? 0;
    }
    if (reqRange != null) {
      final m = _reqRange.firstMatch(reqRange);
      if (m != null) return int.tryParse(m.group(1)!) ?? 0;
    }
    return 0;
  }

  int? _parseEndOffset(String? reqRange) {
    if (reqRange == null) return null;
    final m = _reqRange.firstMatch(reqRange);
    if (m == null) return null;
    final endStr = m.group(2) ?? '';
    return endStr.isEmpty ? null : int.tryParse(endStr);
  }
}
