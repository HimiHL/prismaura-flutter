import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

void main() {
  group('Qmc2Cipher & LocalAudioStreamProxy', () {
    test('Map mode (<= 300B key) round-trip and random-offset range decryption', () {
      final derived = Uint8List.fromList(List.generate(256, (i) => (i * 7 + 13) & 0xFF));
      final cipher = Qmc2Cipher.fromDerivedKey(derived);
      final plain = Uint8List.fromList(List.generate(12000, (i) => (i * 31 + 5) & 0xFF));

      final encrypted = Uint8List.fromList(plain);
      cipher.decrypt(0, encrypted);
      expect(encrypted, isNot(equals(plain)));

      // Full decrypt matches plain
      final full = Uint8List.fromList(encrypted);
      cipher.decrypt(0, full);
      expect(full, equals(plain));

      // Random range slice decrypt matches plain slice
      final slice = Uint8List.fromList(encrypted.sublist(4321, 9876));
      cipher.decrypt(4321, slice);
      expect(slice, equals(plain.sublist(4321, 9876)));
    });

    test('RC4 mode (512B key) round-trip across 128B header and 5120B segments', () {
      final derived = Uint8List.fromList(List.generate(512, (i) => ((i * 19 + 3) % 251) + 1));
      final cipher = Qmc2Cipher.fromDerivedKey(derived);
      final plain = Uint8List.fromList(List.generate(15000, (i) => (i * 17) & 0xFF));

      final encrypted = Uint8List.fromList(plain);
      cipher.decrypt(0, encrypted);
      expect(encrypted, isNot(equals(plain)));

      // Decrypt starting mid-segment across segment boundary
      final slice = Uint8List.fromList(encrypted.sublist(5000, 11000));
      cipher.decrypt(5000, slice);
      expect(slice, equals(plain.sublist(5000, 11000)));
    });

    test('LocalAudioStreamProxy decrypts full and Range HTTP requests', () async {
      final derived = Uint8List.fromList(List.generate(512, (i) => ((i * 11 + 7) % 250) + 1));
      final cipher = Qmc2Cipher.fromDerivedKey(derived);
      final plain = Uint8List.fromList(List.generate(8192, (i) => i & 0xFF));
      final encrypted = Uint8List.fromList(plain);
      cipher.decrypt(0, encrypted);

      // Mock upstream server supporting Range requests
      final upstream = await shelf_io.serve((shelf.Request req) {
        final range = req.headers['range'];
        if (range != null && range.startsWith('bytes=')) {
          final parts = range.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = parts[1].isEmpty ? encrypted.length - 1 : int.parse(parts[1]);
          final sub = encrypted.sublist(start, end + 1);
          return shelf.Response(
            206,
            body: sub,
            headers: {
              'content-type': 'audio/flac',
              'content-length': '${sub.length}',
              'content-range': 'bytes $start-$end/${encrypted.length}',
              'accept-ranges': 'bytes',
            },
          );
        }
        return shelf.Response.ok(
          encrypted,
          headers: {
            'content-type': 'audio/flac',
            'content-length': '${encrypted.length}',
            'accept-ranges': 'bytes',
          },
        );
      }, InternetAddress.loopbackIPv4, 0);

      final proxy = LocalAudioStreamProxy();
      try {
        final proxyUrl = await proxy.register(
          targetUrl: 'http://127.0.0.1:${upstream.port}/track.qmc',
          qmc2Cipher: cipher,
        );
        final dio = Dio();
        // Full fetch
        final fullResp = await dio.get<List<int>>(
          proxyUrl,
          options: Options(responseType: ResponseType.bytes),
        );
        expect(fullResp.data, equals(plain));

        // Range fetch
        final rangeResp = await dio.get<List<int>>(
          proxyUrl,
          options: Options(
            responseType: ResponseType.bytes,
            headers: {'Range': 'bytes=1024-6000'},
          ),
        );
        expect(rangeResp.statusCode, 206);
        expect(rangeResp.data, equals(plain.sublist(1024, 6001)));
      } finally {
        await proxy.stop();
        await upstream.close(force: true);
      }
    });
  });

  group('CencKey', () {
    test('normalizes hex, Base64, and Base64URL identically', () {
      const hex = '00112233445566778899aabbccddeeff';
      final b64Url = CencKey.toBase64Url(hex);
      expect(CencKey.toHex(hex), hex);
      expect(CencKey.toHex(b64Url), hex);
      expect(CencKey.toHex('$b64Url=='.replaceAll('-', '+').replaceAll('_', '/')), hex);
    });

    test('rejects invalid keys', () {
      expect(() => CencKey.toHex('too-short'), throwsArgumentError);
    });
  });

  group('LyricParser', () {
    test('parses plain LRC with bilingual 150ms alignment and filters credits', () {
      const raw = '''
[00:00.50]作词：张三
[00:01.00]Hello world
[00:05.00]Second line
''';
      const trans = '''
[00:01.10]你好世界
[00:05.50]超出150ms不匹配
''';
      final lines = LyricParser.parse(raw, translation: trans);
      expect(lines.length, 2);
      expect(lines[0].text, 'Hello world');
      expect(lines[0].translation, '你好世界');
      expect(lines[1].text, 'Second line');
      expect(lines[1].translation, isNull);
    });

    test('parses Enhanced LRC word tags', () {
      const raw = '[00:01.00]<00:01.00>Hello <00:01.50>world<00:02.00>';
      final lines = LyricParser.parse(raw);
      expect(lines.length, 1);
      expect(lines[0].isWordTimed, isTrue);
      expect(lines[0].words!.length, 2);
      expect(lines[0].words![0].startMs, 1000);
      expect(lines[0].words![0].endMs, 1500);
      expect(lines[0].words![1].text, 'world');
      expect(lines[0].words![1].endMs, 2000);
    });

    test('parses YRC and QRC plaintext word timings', () {
      const yrc = '[1000,1000](1000,500,0)Hello (1500,500,0)world';
      final yrcLines = LyricParser.parse(yrc);
      expect(yrcLines.single.text, 'Hello world');
      expect(yrcLines.single.words!.length, 2);
      expect(yrcLines.single.words![1].startMs, 1500);

      const qrc = '[1000,1000]Hello (1000,500)world(1500,500)';
      final qrcLines = LyricParser.parse(qrc);
      expect(qrcLines.single.text, 'Hello world');
      expect(qrcLines.single.words!.length, 2);
      expect(qrcLines.single.words![0].text, 'Hello ');
    });

    test('parses TTML with word spans and x-translation', () {
      const ttml = '''
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:amll="http://www.example.com/ns/amll">
  <body>
    <div>
      <p begin="00:01.000" end="00:03.000">
        <span begin="00:01.000" end="00:01.500">Hello </span>
        <span begin="00:01.500" end="00:02.500">world</span>
        <span ttm:role="x-translation">你好世界</span>
      </p>
    </div>
  </body>
</tt>
''';
      final lines = LyricParser.parse(ttml);
      expect(lines.length, 1);
      expect(lines[0].text, 'Hello world');
      expect(lines[0].translation, '你好世界');
      expect(lines[0].words!.length, 2);
    });
  });

  group('MediaSourceCache & PluginVersion & QueueController', () {
    test('MediaSourceCache respects maxAge and never caches encrypted keys', () {
      var now = 1000000;
      final cache = MediaSourceCache(clockMs: () => now);
      final k = cache.buildKey(
        pluginId: 'p1',
        sourceHash: 'h1',
        userVariables: {'a': '1'},
        songKey: 'p1::1',
        quality: 'high',
      );

      // Encrypted key must never cache
      cache.put(k, const MediaSource(url: 'https://a.test/1', ekey: 'secret'));
      expect(cache.get(k), isNull);

      // maxAge = 10s
      cache.put(k, const MediaSource(url: 'https://a.test/1', maxAge: 10));
      expect(cache.get(k)?.url, 'https://a.test/1');
      now += 10001;
      expect(cache.get(k), isNull);

      // maxAge = -1 (permanent)
      cache.put(k, const MediaSource(url: 'https://a.test/2', maxAge: -1));
      now += 999999999;
      expect(cache.get(k)?.url, 'https://a.test/2');

      // maxAge = 0 evicts
      cache.put(k, const MediaSource(url: 'https://a.test/3', maxAge: 0));
      expect(cache.get(k), isNull);
    });

    test('PluginVersion blocks downgrade and allows same/higher/custom', () {
      expect(PluginVersion.isUpdateAllowed('1.2.0', '1.2.0'), isTrue);
      expect(PluginVersion.isUpdateAllowed('1.2.0', '1.2.1'), isTrue);
      expect(PluginVersion.isUpdateAllowed('1.2.0', '1.1.9'), isFalse);
      expect(PluginVersion.isUpdateAllowed('1.0.0-alpha.1', '1.0.0'), isTrue);
      expect(PluginVersion.isUpdateAllowed('custom-a', 'custom-b'), isTrue);
    });

    test('QueueController Fisher-Yates shuffle matches predicted adjacentIndices & previous()', () {
      final q = QueueController();
      final tracks = List.generate(
        10,
        (i) => MusicItem(pluginId: 'p1', id: '$i', title: 'Track $i'),
      );
      q.setQueue(tracks, startIndex: 0);
      q.setOrder(PlaybackOrder.shuffle);

      final predicted = q.adjacentIndices(nextCount: 3, prevCount: 2);
      expect(predicted.length, 5);

      // Next 3 tracks MUST match the first 3 predicted prefetch indices!
      final firstNext = q.next(userInitiated: true)!;
      expect(firstNext.id, '${predicted[0]}');
      final secondNext = q.next(userInitiated: true)!;
      expect(secondNext.id, '${predicted[1]}');
      final thirdNext = q.next(userInitiated: true)!;
      expect(thirdNext.id, '${predicted[2]}');

      // Previous goes back to the actual previous song played
      expect(q.previous()!.id, secondNext.id);
      expect(q.previous()!.id, firstNext.id);
    });

    test('QueueController enforces 15-track sliding window on Personal Radar', () {
      final q = QueueController();
      final initial = List.generate(
        25,
        (i) => MusicItem(pluginId: 'p1', id: '$i', title: 'Track $i'),
      );
      q.setQueue(initial, startIndex: 0, isPersonalRadar: true, radarPluginId: 'p1');
      q.selectIndex(20);
      expect(q.currentIndex, 15);
      expect(q.tracks.length, 20);
      expect(q.currentTrack!.id, '20');
    });
  });
}
