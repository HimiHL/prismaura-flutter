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
}
