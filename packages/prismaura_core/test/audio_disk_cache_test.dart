import 'dart:io';
import 'dart:typed_data';

import 'package:prismaura_core/prismaura_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempDir;
  late HttpServer server;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('prismaura_disk_cache_');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });

  tearDown(() async {
    await server.close(force: true);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('caches streamed audio with actual quality + ext, and enforces LRU cap',
      () async {
    final payloadA = Uint8List.fromList(List.generate(300 * 1024, (i) => i % 251));
    final payloadB = Uint8List.fromList(List.generate(300 * 1024, (i) => (i + 7) % 251));

    server.listen((req) async {
      if (req.uri.path == '/a.mp3') {
        req.response.headers.contentType = ContentType('audio', 'mpeg');
        req.response.contentLength = payloadA.length;
        req.response.add(payloadA);
      } else if (req.uri.path == '/b.flac') {
        req.response.headers.contentType = ContentType('audio', 'flac');
        req.response.contentLength = payloadB.length;
        req.response.add(payloadB);
      } else if (req.uri.path == '/html') {
        req.response.headers.contentType = ContentType.html;
        req.response.write('<html>403</html>');
      }
      await req.response.close();
    });

    final baseUrl = 'http://${server.address.address}:${server.port}';
    final cache = AudioDiskCache(
      directoryProvider: () async => tempDir,
      maxBytes: 450 * 1024,
    );

    // 1. HTML error pages are never cached.
    final rejected = await cache.cacheTrack(
      trackKey: 'p1|html',
      preferredQuality: 'flac',
      source: MediaSource(url: '$baseUrl/html', quality: 'flac'),
    );
    expect(rejected, isNull);
    expect(cache.totalBytes, 0);

    // 2. Cache track A (requested flac, resolved high mp3).
    final hitA = await cache.cacheTrack(
      trackKey: 'p1|a',
      preferredQuality: 'flac',
      source: MediaSource(url: '$baseUrl/a.mp3', quality: 'high'),
    );
    expect(hitA, isNotNull);
    expect(hitA!.actualQuality, 'high');
    expect(hitA.path.endsWith('__high.mp3'), isTrue);
    expect(await File(hitA.path).readAsBytes(), payloadA);
    expect(cache.totalBytes, payloadA.length);

    final lookupA = await cache.getCachedAudio('p1|a', 'flac');
    expect(lookupA?.path, hitA.path);
    expect(lookupA?.actualQuality, 'high');

    // 3. Re-hydrating a fresh instance preserves entry + actualQuality.
    final rehydrated = AudioDiskCache(
      directoryProvider: () async => tempDir,
      maxBytes: 450 * 1024,
    );
    final rehydratedHit = await rehydrated.getCachedAudio('p1|a', 'flac');
    expect(rehydratedHit?.path, hitA.path);
    expect(rehydratedHit?.actualQuality, 'high');
    rehydrated.dispose();

    // 4. Cache track B -> triggers LRU eviction of A.
    final hitB = await cache.cacheTrack(
      trackKey: 'p1|b',
      preferredQuality: 'flac',
      source: MediaSource(url: '$baseUrl/b.flac', quality: 'flac'),
    );
    expect(hitB, isNotNull);
    expect(hitB!.path.endsWith('__flac.flac'), isTrue);
    expect(await cache.getCachedAudio('p1|a', 'flac'), isNull);
    expect(await File(hitA.path).exists(), isFalse);
    expect(cache.totalBytes, payloadB.length);

    // 5. Clear removes everything.
    await cache.clear();
    expect(cache.totalBytes, 0);
    expect(cache.entryCount, 0);
    cache.dispose();
  });
}
