import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;

import '../models/entities.dart';
import '../playback/audio_disk_cache.dart';
import 'audio_head_cache.dart';
import 'qmc2_cipher.dart';

typedef ProxySourceRefresher = Future<MediaSource?> Function(
  String expiredUrl,
);

typedef ProxyNetworkSampleCallback = void Function({
  required String trackKey,
  required double bytesPerSec,
  required int bytesDelta,
  int? ttfbMs,
  int? totalTrackBytes,
});

class _ProxyRegistration {
  _ProxyRegistration({
    required this.targetUrl,
    required this.headers,
    required this.cipher,
    this.trackKey,
    this.preferredQuality,
    this.actualQuality,
    this.onRefreshSource,
    this.diskCache,
  });

  String targetUrl;
  Map<String, String> headers;
  Qmc2Cipher? cipher;
  final String? trackKey;
  final String? preferredQuality;
  String? actualQuality;
  final ProxySourceRefresher? onRefreshSource;
  final AudioDiskCache? diskCache;
  Future<MediaSource?>? inflightRefresh;
  int refreshCount = 0;
  final Set<CancelToken> activeCancelTokens = {};
  bool cancelled = false;

  void cancelAll() {
    cancelled = true;
    for (final t in activeCancelTokens.toList()) {
      if (!t.isCancelled) {
        t.cancel('track_superseded');
      }
    }
    activeCancelTokens.clear();
  }

  Future<bool> refreshExpiredSource(String failedUrl) async {
    final refresher = onRefreshSource;
    if (refresher == null || refreshCount >= 2) return false;
    if (inflightRefresh != null) {
      final res = await inflightRefresh;
      return res != null && res.url.isNotEmpty;
    }
    refreshCount++;
    final future = refresher(failedUrl);
    inflightRefresh = future;
    try {
      final fresh = await future;
      if (fresh == null || fresh.url.isEmpty) return false;
      targetUrl = fresh.url;
      headers = Map<String, String>.from(fresh.effectiveHeaders);
      cipher = (fresh.ekey != null && fresh.ekey!.trim().isNotEmpty)
          ? Qmc2Cipher.fromEkey(fresh.ekey!)
          : null;
      if (fresh.quality != null && fresh.quality!.isNotEmpty) {
        actualQuality = fresh.quality;
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      inflightRefresh = null;
    }
  }
}

/// Local loopback HTTP streaming proxy that:
/// 1. Serves precached head bytes (~10s) from [AudioHeadCache] at 0ms latency
///    and seamlessly streams the remaining tail via upstream HTTP `Range`.
/// 2. Transparently decrypts QMC2 audio streams on the fly with full `Range` seeking.
/// 3. Transparently refreshes expired upstream signatures (HTTP 401/403/410) and
///    resumes from `Range: bytes=<cursor>-` without interrupting `libmpv`.
/// 4. Optionally tees plaintext sequential streams directly into [AudioDiskCache]
///    so playback + caching share ONE HTTP connection (zero double traffic).
class LocalAudioStreamProxy {
  LocalAudioStreamProxy({
    Dio? dio,
    AudioHeadCache? headCache,
    this.onUpstreamError,
    this.onNetworkSample,
  })  : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              // Audio streams are long-lived and may sit idle due to libmpv
              // buffer backpressure or user pause; never abort with a short
              // receiveTimeout (which causes spurious ~48s mid-song reloads).
              receiveTimeout: Duration.zero,
              followRedirects: true,
              maxRedirects: 5,
            )),
        headCache = headCache ?? AudioHeadCache(dio: dio);

  final Dio _dio;
  final AudioHeadCache headCache;
  void Function(String targetUrl, int statusCode, String message)?
      onUpstreamError;
  ProxyNetworkSampleCallback? onNetworkSample;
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
    String? trackKey,
    String? preferredQuality,
    String? actualQuality,
    ProxySourceRefresher? onRefreshSource,
    AudioDiskCache? diskCache,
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
      trackKey: trackKey,
      preferredQuality: preferredQuality,
      actualQuality: actualQuality,
      onRefreshSource: onRefreshSource,
      diskCache: diskCache,
    );
    return 'http://127.0.0.1:${_server!.port}/stream/$token';
  }

  /// Replaces the upstream signed URL/headers/cipher for any active session
  /// currently pointing at [oldTargetUrl], so subsequent Range/retry requests
  /// from `libmpv` transparently use the fresh signature with zero interruption.
  int updateSession({
    required String oldTargetUrl,
    required String newTargetUrl,
    Map<String, String>? newHeaders,
    Qmc2Cipher? newCipher,
  }) {
    var updated = 0;
    for (final entry in _sessions.entries.toList()) {
      final reg = entry.value;
      if (reg.targetUrl == oldTargetUrl) {
        _sessions[entry.key] = _ProxyRegistration(
          targetUrl: newTargetUrl,
          headers: newHeaders != null
              ? Map<String, String>.from(newHeaders)
              : reg.headers,
          cipher: newCipher ?? reg.cipher,
        );
        updated++;
      }
    }
    return updated;
  }

  /// Immediately cancels any in-flight upstream HTTP downloads for sessions
  /// matching [targetUrl] (called on track switch to stop wasted traffic and
  /// prevent stale data from polluting the next track).
  int cancelSessionsForUrl(String targetUrl) {
    var count = 0;
    for (final entry in _sessions.entries.toList()) {
      if (entry.value.targetUrl == targetUrl) {
        entry.value.cancelAll();
        _sessions.remove(entry.key);
        count++;
      }
    }
    return count;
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

    return _serveFromUpstream(reg, rangeHeader, reqEnd);
  }

  Future<Response<ResponseBody>> _openUpstreamWithRetry(
    _ProxyRegistration reg,
    String? rangeHeader, {
    CancelToken? cancelToken,
    void Function(int ttfbMs)? onTtfb,
  }) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      if (reg.cancelled) {
        throw StateError('Session cancelled');
      }
      final attemptUrl = reg.targetUrl;
      final upstreamHeaders = Map<String, dynamic>.from(reg.headers);
      if (rangeHeader != null && rangeHeader.isNotEmpty) {
        upstreamHeaders['Range'] = rangeHeader;
      }
      final startedAt = DateTime.now().millisecondsSinceEpoch;
      // ignore: avoid_print
      print(
        '[PrismAura HTTP] START track=${reg.trackKey ?? "-"} range=${rangeHeader ?? "bytes=0-"} url=${_shortUrl(attemptUrl)}',
      );
      final resp = await _dio.get<ResponseBody>(
        attemptUrl,
        cancelToken: cancelToken,
        options: Options(
          headers: upstreamHeaders,
          responseType: ResponseType.stream,
          validateStatus: (_) => true,
          followRedirects: true,
        ),
      );
      final ttfb = DateTime.now().millisecondsSinceEpoch - startedAt;
      onTtfb?.call(ttfb);
      final code = resp.statusCode ?? 502;
      // ignore: avoid_print
      print(
        '[PrismAura HTTP] RESP track=${reg.trackKey ?? "-"} status=$code ttfb=${ttfb}ms len=${resp.headers.value("content-length") ?? "-"} range=${resp.headers.value("content-range") ?? "-"}',
      );
      if (code == 416 && rangeHeader != null && rangeHeader.isNotEmpty) {
        // Server rejected Range offset; gracefully fall back to full GET.
        try {
          await resp.data?.stream.drain<void>();
        } catch (_) {}
        return _openUpstreamWithRetry(
          reg,
          null,
          cancelToken: cancelToken,
          onTtfb: onTtfb,
        );
      }
      final isAuthExpiry = code == 401 || code == 403 || code == 410;
      if (isAuthExpiry && attempt < 2 && reg.onRefreshSource != null) {
        try {
          await resp.data?.stream.drain<void>();
        } catch (_) {}
        final refreshed = await reg.refreshExpiredSource(attemptUrl);
        if (refreshed) {
          continue;
        }
      }
      return resp;
    }
    throw StateError('Upstream retry exhausted');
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
        tailFuture = _openUpstreamWithRetry(
          reg,
          tailRange,
          cancelToken: tailCancel,
        ).then<Response<ResponseBody>?>((r) => r, onError: (_) => null);
      }

      try {
        final headSlice = Uint8List.fromList(cached.bytes.sublist(start));
        if (cipher != null) cipher.decrypt(start, headSlice);
        yield headSlice;

        if (tailFuture == null) return;

        final resp = await tailFuture;
        var body = resp?.data;
        var status = resp?.statusCode ?? 0;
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
        var activeCipher = reg.cipher;
        while (true) {
          try {
            await for (final chunk in body!.stream) {
              List<int> slice = chunk;
              if (skipBytes > 0) {
                if (slice.length <= skipBytes) {
                  skipBytes -= slice.length;
                  continue;
                }
                slice = slice.sublist(skipBytes);
                skipBytes = 0;
              }
              if (activeCipher == null) {
                yield slice;
              } else {
                final buf = Uint8List.fromList(slice);
                activeCipher.decrypt(cursor, buf);
                yield buf;
              }
              cursor += slice.length;
            }
            break;
          } catch (e) {
            final isCancel =
                e is DioException && e.type == DioExceptionType.cancel;
            if (tailCancel.isCancelled || isCancel) break;
            if (total != null && cursor >= total) break;
            if (reg.onRefreshSource != null) {
              final refreshed = await reg.refreshExpiredSource(reg.targetUrl);
              if (refreshed) {
                final resumeRange = effectiveEnd != null
                    ? 'bytes=$cursor-$effectiveEnd'
                    : 'bytes=$cursor-';
                final retryResp = await _openUpstreamWithRetry(
                  reg,
                  resumeRange,
                  cancelToken: tailCancel,
                );
                body = retryResp.data;
                status = retryResp.statusCode ?? 0;
                if (body != null && status >= 200 && status < 300) {
                  skipBytes = status == 200 ? cursor : 0;
                  activeCipher = reg.cipher;
                  continue;
                }
              }
            }
            rethrow;
          }
        }
      } catch (e) {
        final isCancel =
            e is DioException && e.type == DioExceptionType.cancel;
        if (!tailCancel.isCancelled && !isCancel) {
          onUpstreamError?.call(
            reg.targetUrl,
            0,
            'Upstream tail stream error: $e',
          );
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
    int? requestedEnd,
  ) async {
    final cancelToken = CancelToken();
    reg.activeCancelTokens.add(cancelToken);
    int? firstPacketMs;
    try {
      final response = await _openUpstreamWithRetry(
        reg,
        rangeHeader,
        cancelToken: cancelToken,
        onTtfb: (ms) => firstPacketMs ??= ms,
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
      final initialBody = response.data;
      if (initialBody == null) return shelf.Response(statusCode);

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

      // Single-stream disk caching: when libmpv reads sequentially from byte 0
      // to EOF (no capped end byte), tee the decrypted plaintext stream into a
      // temp `.part` file and atomically commit into AudioDiskCache on finish!
      final diskCache = reg.diskCache;
      final trackKey = reg.trackKey;
      final prefQuality = reg.preferredQuality;
      final shouldTeeToDisk =
          diskCache != null &&
          diskCache.enabled &&
          trackKey != null &&
          prefQuality != null &&
          startOffset == 0 &&
          requestedEnd == null &&
          (statusCode == 200 || statusCode == 206) &&
          isAudioLike &&
          (totalLength == null ||
              (totalLength <= AudioDiskCache.maxSingleFileBytes &&
                  totalLength <= diskCache.maxBytes));

      final needTee = reg.cipher != null ||
          shouldCaptureHead ||
          shouldTeeToDisk ||
          reg.onRefreshSource != null;

      if (!needTee) {
        return shelf.Response(
          statusCode,
          body: initialBody.stream.map((chunk) => chunk),
          headers: respHeaders,
        );
      }

      Stream<List<int>> teeStream() async* {
        final capture = shouldCaptureHead ? BytesBuilder(copy: false) : null;
        var captured = false;
        var cursor = startOffset;
        var activeBody = initialBody;
        var activeCipher = reg.cipher;
        var skipBytes = 0;
        var sampleBytes = 0;
        var sampleWindowStartMs = DateTime.now().millisecondsSinceEpoch;
        var sentInitialTtfb = false;

        void emitSampleIfReady({bool force = false}) {
          final cb = onNetworkSample;
          if (cb == null || trackKey == null || sampleBytes <= 0) return;
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          final elapsedMs = nowMs - sampleWindowStartMs;
          if (!force && sampleBytes < 256 * 1024 && elapsedMs < 500) return;
          final effectiveSec = (elapsedMs <= 0 ? 1 : elapsedMs) / 1000.0;
          cb(
            trackKey: trackKey,
            bytesPerSec: sampleBytes / effectiveSec,
            bytesDelta: sampleBytes,
            ttfbMs: sentInitialTtfb ? null : firstPacketMs,
            totalTrackBytes: totalLength,
          );
          sentInitialTtfb = true;
          sampleBytes = 0;
          sampleWindowStartMs = nowMs;
        }

        File? tempDiskFile;
        RandomAccessFile? diskRaf;
        final diskBuf = shouldTeeToDisk ? BytesBuilder(copy: false) : null;
        var diskWritten = 0;
        var diskAborted = false;

        Future<void> abortDiskFile() async {
          if (diskAborted) return;
          diskAborted = true;
          try {
            await diskRaf?.close();
          } catch (_) {}
          diskRaf = null;
          final tf = tempDiskFile;
          tempDiskFile = null;
          if (tf != null) {
            try {
              if (await tf.exists()) {
                await tf.delete();
              }
            } catch (_) {}
          }
        }

        if (shouldTeeToDisk) {
          try {
            final dir = await diskCache.getCacheDirectory();
            if (dir != null) {
              final stamp = DateTime.now().microsecondsSinceEpoch;
              final tf = File(
                '${dir.path}${Platform.pathSeparator}${AudioDiskCache.buildKey(trackKey, prefQuality)}.$stamp.stream.part',
              );
              tempDiskFile = tf;
              diskRaf = await tf.open(mode: FileMode.write);
            }
          } catch (_) {
            await abortDiskFile();
          }
        }

        try {
          var completedCleanly = false;
          while (true) {
            try {
              await for (final chunk in activeBody.stream) {
                List<int> slice = chunk;
                if (skipBytes > 0) {
                  if (slice.length <= skipBytes) {
                    skipBytes -= slice.length;
                    continue;
                  }
                  slice = slice.sublist(skipBytes);
                  skipBytes = 0;
                }
                if (capture != null && !captured) {
                  final remaining = headCache.headBytesPerTrack - capture.length;
                  if (remaining > 0) {
                    if (slice.length >= remaining) {
                      capture.add(slice.sublist(0, remaining));
                      captured = true;
                      headCache.put(CachedAudioHead(
                        url: reg.targetUrl,
                        bytes: capture.takeBytes(),
                        contentType: ct,
                        totalLength: totalLength,
                      ));
                    } else {
                      capture.add(slice);
                    }
                  }
                }
                List<int> outBytes;
                if (activeCipher == null) {
                  outBytes = slice;
                } else {
                  final decrypted = Uint8List.fromList(slice);
                  activeCipher.decrypt(cursor, decrypted);
                  outBytes = decrypted;
                }

                final rafLocal = diskRaf;
                if (rafLocal != null && !diskAborted && diskBuf != null) {
                  if (diskWritten + diskBuf.length + outBytes.length >
                      AudioDiskCache.maxSingleFileBytes) {
                    await abortDiskFile();
                  } else {
                    diskBuf.add(outBytes);
                    if (diskBuf.length >= 256 * 1024) {
                      final block = diskBuf.takeBytes();
                      await rafLocal.writeFrom(block);
                      diskWritten += block.length;
                    }
                  }
                }
                yield outBytes;
                cursor += slice.length;
                sampleBytes += slice.length;
                emitSampleIfReady();
              }
              emitSampleIfReady(force: true);
              completedCleanly = totalLength == null || cursor >= totalLength;
              // ignore: avoid_print
              print(
                '[PrismAura HTTP] END track=${trackKey ?? "-"} bytes=${cursor - startOffset} cursor=$cursor total=${totalLength ?? "-"} reason=${completedCleanly ? "eof" : "premature_eof"}',
              );
              if (completedCleanly) break;
              // Premature EOF before totalLength -> try seamless refresh + Range resume!
              if (reg.onRefreshSource != null &&
                  await reg.refreshExpiredSource(reg.targetUrl)) {
                final resumeRange = 'bytes=$cursor-';
                final retryResp =
                    await _openUpstreamWithRetry(reg, resumeRange);
                final retryBody = retryResp.data;
                final retryStatus = retryResp.statusCode ?? 0;
                if (retryBody != null &&
                    retryStatus >= 200 &&
                    retryStatus < 300) {
                  activeBody = retryBody;
                  skipBytes = retryStatus == 200 ? cursor : 0;
                  activeCipher = reg.cipher;
                  continue;
                }
              }
              break;
            } catch (e) {
              final isCancel =
                  e is DioException && e.type == DioExceptionType.cancel;
              if (isCancel) break;
              if (totalLength != null && cursor >= totalLength) {
                completedCleanly = true;
                break;
              }
              if (reg.onRefreshSource != null &&
                  await reg.refreshExpiredSource(reg.targetUrl)) {
                final resumeRange = 'bytes=$cursor-';
                final retryResp =
                    await _openUpstreamWithRetry(reg, resumeRange);
                final retryBody = retryResp.data;
                final retryStatus = retryResp.statusCode ?? 0;
                if (retryBody != null &&
                    retryStatus >= 200 &&
                    retryStatus < 300) {
                  activeBody = retryBody;
                  skipBytes = retryStatus == 200 ? cursor : 0;
                  activeCipher = reg.cipher;
                  continue;
                }
              }
              onUpstreamError?.call(
                reg.targetUrl,
                0,
                'Upstream stream error: $e',
              );
              rethrow;
            }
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

          final finalRaf = diskRaf;
          final finalTmp = tempDiskFile;
          if (finalRaf != null && !diskAborted && finalTmp != null) {
            if (completedCleanly && diskBuf != null) {
              if (diskBuf.isNotEmpty) {
                final block = diskBuf.takeBytes();
                await finalRaf.writeFrom(block);
                diskWritten += block.length;
              }
              await finalRaf.flush();
              await finalRaf.close();
              diskRaf = null;
              tempDiskFile = null;
              await diskCache!.commitTempFile(
                trackKey: trackKey!,
                preferredQuality: prefQuality!,
                actualQuality: reg.actualQuality ?? prefQuality,
                contentType: ct,
                sourceUrl: reg.targetUrl,
                tempFile: finalTmp,
                sizeBytes: diskWritten,
              );
            } else {
              await abortDiskFile();
            }
          }
        } catch (_) {
          await abortDiskFile();
          rethrow;
        } finally {
          reg.activeCancelTokens.remove(cancelToken);
          if (cancelToken.isCancelled || reg.cancelled) {
            // ignore: avoid_print
            print(
              '[PrismAura HTTP] END track=${trackKey ?? "-"} bytes=${cursor - startOffset} cursor=$cursor total=${totalLength ?? "-"} reason=cancelled',
            );
          }
          if (tempDiskFile != null) {
            await abortDiskFile();
          }
        }
      }

      return shelf.Response(
        statusCode,
        body: teeStream(),
        headers: respHeaders,
      );
    } catch (e) {
      reg.activeCancelTokens.remove(cancelToken);
      if (cancelToken.isCancelled || reg.cancelled) {
        return shelf.Response(499, body: 'Cancelled');
      }
      onUpstreamError?.call(reg.targetUrl, 502, 'Proxy error: $e');
      return shelf.Response.internalServerError(body: 'Proxy error: $e');
    }
  }

  String _shortUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final path = uri.path.length > 32
        ? '...${uri.path.substring(uri.path.length - 28)}'
        : uri.path;
    return '${uri.scheme}://${uri.host}$path';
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
