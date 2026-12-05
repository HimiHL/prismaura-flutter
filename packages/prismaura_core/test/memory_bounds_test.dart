import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

void main() {
  group('AudioHeadCache & Memory Bounds Stress Tests', () {
    test('AudioHeadCache enforces strict 3 MiB / 6-track LRU cap under 50-track churn', () {
      final cache = AudioHeadCache(
        headBytesPerTrack: 512 * 1024,
        maxEntries: 6,
        maxTotalBytes: 3 * 1024 * 1024,
      );

      final rssBefore = ProcessInfo.currentRss;
      for (var i = 0; i < 50; i++) {
        cache.put(CachedAudioHead(
          url: 'https://cdn.example/track_$i.mp3',
          bytes: Uint8List(512 * 1024),
          contentType: 'audio/mpeg',
          totalLength: 4 * 1024 * 1024,
        ));
        expect(cache.length, lessThanOrEqualTo(6));
        expect(cache.totalBytes, lessThanOrEqualTo(3 * 1024 * 1024));
      }
      final rssAfter = ProcessInfo.currentRss;

      expect(cache.length, 6);
      expect(cache.totalBytes, 3 * 1024 * 1024);
      // Oldest 44 tracks evicted; newest 6 retained
      expect(cache.contains('https://cdn.example/track_0.mp3'), isFalse);
      expect(cache.contains('https://cdn.example/track_49.mp3'), isTrue);
      // Verify no unbounded RSS leak (delta well under 32 MiB after 25 MiB churn)
      expect(rssAfter - rssBefore, lessThan(32 * 1024 * 1024));
    });

    test('LocalAudioStreamProxy serves precached head from RAM and stitches upstream tail seamlessly', () async {
      // 1 MiB mock audio file (first 256 KiB precached, remaining 768 KiB streamed via Range)
      final fullAudio = Uint8List.fromList(
        List.generate(1024 * 1024, (i) => (i * 13 + 7) & 0xFF),
      );
      var upstreamHits = 0;
      String? lastUpstreamRange;

      final upstream = await shelf_io.serve((shelf.Request req) {
        upstreamHits++;
        final range = req.headers['range'];
        lastUpstreamRange = range;
        if (range != null && range.startsWith('bytes=')) {
          final parts = range.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = parts[1].isEmpty ? fullAudio.length - 1 : int.parse(parts[1]);
          final slice = fullAudio.sublist(start, end + 1);
          return shelf.Response(
            206,
            body: slice,
            headers: {
              'content-type': 'audio/mpeg',
              'content-length': '${slice.length}',
              'content-range': 'bytes $start-$end/${fullAudio.length}',
              'accept-ranges': 'bytes',
            },
          );
        }
        return shelf.Response.ok(fullAudio, headers: {
          'content-type': 'audio/mpeg',
          'content-length': '${fullAudio.length}',
          'accept-ranges': 'bytes',
        });
      }, InternetAddress.loopbackIPv4, 0);

      final headCache = AudioHeadCache(headBytesPerTrack: 256 * 1024);
      final proxy = LocalAudioStreamProxy(headCache: headCache);

      try {
        final targetUrl = 'http://127.0.0.1:${upstream.port}/song.mp3';
        // Step 1: Prefetch head (~256 KiB)
        final prefetched = await headCache.prefetch(targetUrl);
        expect(prefetched, isTrue);
        expect(upstreamHits, 1);
        expect(headCache.totalBytes, 256 * 1024);

        final proxyUrl = await proxy.register(targetUrl: targetUrl);
        final dio = Dio();

        // Step 2: Request inside precached head (0..100 KiB) => ZERO upstream hits!
        final headOnlyResp = await dio.get<List<int>>(
          proxyUrl,
          options: Options(
            responseType: ResponseType.bytes,
            headers: {'Range': 'bytes=0-102399'},
          ),
        );
        expect(upstreamHits, 1); // Served 100% from RAM!
        expect(headOnlyResp.data, equals(fullAudio.sublist(0, 102400)));

        // Step 3: Full playback request => RAM head + seamless upstream tail from byte 262144
        final fullResp = await dio.get<List<int>>(
          proxyUrl,
          options: Options(responseType: ResponseType.bytes),
        );
        expect(upstreamHits, 2);
        expect(lastUpstreamRange, 'bytes=262144-1048575');
        expect(fullResp.data, equals(fullAudio));
      } finally {
        await proxy.stop();
        await upstream.close(force: true);
      }
    });

    test('MediaSourceCache & QueueController stay bounded under 300-track churn', () {
      final mediaCache = MediaSourceCache();
      for (var i = 0; i < 300; i++) {
        mediaCache.put(
          'k_$i',
          MediaSource(url: 'https://cdn.example/$i.mp3', maxAge: 600),
        );
      }
      expect(mediaCache.length, 128);

      final queue = QueueController();
      queue.setQueue(
        List.generate(
          20,
          (i) => MusicItem(pluginId: 'p1', id: '$i', title: 'S$i'),
        ),
        startIndex: 0,
        isPersonalRadar: true,
        radarPluginId: 'p1',
      );
      for (var step = 0; step < 200; step++) {
        queue.next(userInitiated: true);
        if (queue.needsRadarMore) {
          queue.appendRadarTracks(
            List.generate(
              5,
              (j) => MusicItem(
                pluginId: 'p1',
                id: 'r_${step}_$j',
                title: 'R',
              ),
            ),
            nextPage: queue.radarNextPage + 1,
            isEnd: false,
          );
        }
      }
      expect(queue.tracks.length, lessThanOrEqualTo(25));
    });
  });
}
