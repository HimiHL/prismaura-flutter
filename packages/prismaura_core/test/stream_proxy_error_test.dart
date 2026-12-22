import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:test/test.dart';

void main() {
  test('LocalAudioStreamProxy reports upstream HTTP 403 via onUpstreamError',
      () async {
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => upstream.close(force: true));
    upstream.listen((req) {
      req.response.statusCode = 403;
      req.response.write('vkey expired');
      req.response.close();
    });

    final reported = <({String url, int status, String msg})>[];
    final proxy = LocalAudioStreamProxy(
      onUpstreamError: (url, status, msg) {
        reported.add((url: url, status: status, msg: msg));
      },
    );
    addTearDown(proxy.stop);

    final targetUrl = 'http://127.0.0.1:${upstream.port}/qq_track.mflac';
    final proxyUrl = await proxy.register(targetUrl: targetUrl);

    final resp = await Dio().get<List<int>>(
      proxyUrl,
      options: Options(
        responseType: ResponseType.bytes,
        validateStatus: (_) => true,
      ),
    );
    expect(resp.statusCode, 403);
    expect(reported.length, 1);
    expect(reported.first.url, targetUrl);
    expect(reported.first.status, 403);
  });

  test('LocalAudioStreamProxy head-cache tail stitch reports 403 instead of silent EOF',
      () async {
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => upstream.close(force: true));
    upstream.listen((req) {
      req.response.statusCode = 403;
      req.response.close();
    });

    final reported = <int>[];
    final proxy = LocalAudioStreamProxy(
      onUpstreamError: (_, status, __) => reported.add(status),
    );
    addTearDown(proxy.stop);

    final targetUrl = 'http://127.0.0.1:${upstream.port}/qq_cached_head.mflac';
    proxy.headCache.put(CachedAudioHead(
      url: targetUrl,
      bytes: Uint8List(64),
      contentType: 'audio/flac',
      totalLength: null,
    ));
    final proxyUrl = await proxy.register(targetUrl: targetUrl);

    final resp = await Dio().get<List<int>>(
      proxyUrl,
      options: Options(
        responseType: ResponseType.bytes,
        validateStatus: (_) => true,
      ),
    );
    expect(resp.statusCode, 200);
    expect(reported, contains(403));
  });

  test('LocalAudioStreamProxy updateSession hot-swaps expired 403 URL to fresh 200 URL',
      () async {
    final oldUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final newUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => oldUpstream.close(force: true));
    addTearDown(() => newUpstream.close(force: true));

    oldUpstream.listen((req) {
      req.response.statusCode = 403;
      req.response.close();
    });
    newUpstream.listen((req) {
      req.response.statusCode = 200;
      req.response.write('fresh-audio-bytes');
      req.response.close();
    });

    final reported = <int>[];
    final proxy = LocalAudioStreamProxy(
      onUpstreamError: (_, status, __) => reported.add(status),
    );
    addTearDown(proxy.stop);

    final oldUrl = 'http://127.0.0.1:${oldUpstream.port}/expired.mflac';
    final newUrl = 'http://127.0.0.1:${newUpstream.port}/fresh.mflac';
    final proxyUrl = await proxy.register(targetUrl: oldUrl);

    final firstResp = await Dio().get<String>(
      proxyUrl,
      options: Options(validateStatus: (_) => true),
    );
    expect(firstResp.statusCode, 403);
    expect(reported, contains(403));

    final swapped = proxy.updateSession(
      oldTargetUrl: oldUrl,
      newTargetUrl: newUrl,
    );
    expect(swapped, 1);

    final secondResp = await Dio().get<String>(
      proxyUrl,
      options: Options(validateStatus: (_) => true),
    );
    expect(secondResp.statusCode, 200);
    expect(secondResp.data, 'fresh-audio-bytes');
  });

  test(
      'LocalAudioStreamProxy transparently refreshes 403, resumes Range mid-stream, and commits single stream to AudioDiskCache',
      () async {
    final fullBytes = List<int>.generate(24 * 1024, (i) => i % 251);
    final oldUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final newUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => oldUpstream.close(force: true));
    addTearDown(() => newUpstream.close(force: true));

    // Old URL returns first 8 KiB then closes early (simulating expiry/CDN drop).
    oldUpstream.listen((req) async {
      final sock = await req.response.detachSocket(writeHeaders: false);
      sock.write(
        'HTTP/1.1 200 OK\r\n'
        'Content-Type: audio/mpeg\r\n'
        'Content-Length: ${fullBytes.length}\r\n'
        'Connection: close\r\n\r\n',
      );
      sock.add(fullBytes.sublist(0, 8192));
      await sock.flush();
      sock.destroy();
    });

    String? receivedRange;
    newUpstream.listen((req) async {
      receivedRange = req.headers.value('range');
      final match = RegExp(r'bytes=(\d+)-').firstMatch(receivedRange ?? '');
      final start = match != null ? int.parse(match.group(1)!) : 0;
      final tail = fullBytes.sublist(start);
      req.response.statusCode = 206;
      req.response.headers.set('content-type', 'audio/mpeg');
      req.response.headers.set('content-length', '${tail.length}');
      req.response.headers.set(
        'content-range',
        'bytes $start-${fullBytes.length - 1}/${fullBytes.length}',
      );
      req.response.add(tail);
      await req.response.close();
    });

    final tmpDir = await Directory.systemTemp.createTemp('prismaura_single_stream_');
    addTearDown(() async {
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });
    final diskCache = AudioDiskCache(directoryProvider: () async => tmpDir);
    addTearDown(diskCache.dispose);

    final proxy = LocalAudioStreamProxy();
    addTearDown(proxy.stop);

    final oldUrl = 'http://127.0.0.1:${oldUpstream.port}/track.mp3';
    final newUrl = 'http://127.0.0.1:${newUpstream.port}/track_fresh.mp3';
    var refreshCalls = 0;
    final proxyUrl = await proxy.register(
      targetUrl: oldUrl,
      trackKey: 'plg:song1',
      preferredQuality: 'high',
      actualQuality: 'high',
      diskCache: diskCache,
      onRefreshSource: (_) async {
        refreshCalls++;
        return MediaSource(url: newUrl, quality: 'high');
      },
    );

    final resp = await Dio().get<List<int>>(
      proxyUrl,
      options: Options(responseType: ResponseType.bytes),
    );
    expect(resp.statusCode, 200);
    expect(resp.data, equals(fullBytes));
    expect(refreshCalls, 1);
    expect(receivedRange, 'bytes=8192-');

    // Verify the single stream was atomically committed to AudioDiskCache!
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final hit = await diskCache.getCachedAudio('plg:song1', 'high');
    expect(hit, isNotNull);
    expect(await File(hit!.path).readAsBytes(), equals(fullBytes));
  });
}
