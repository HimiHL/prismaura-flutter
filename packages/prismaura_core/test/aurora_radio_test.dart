import 'dart:math';

import 'package:prismaura_core/prismaura_core.dart';
import 'package:test/test.dart';

MusicItem _song(String pluginId, String id, String title, String artist) =>
    MusicItem(
      id: id,
      pluginId: pluginId,
      title: title,
      artist: artist,
    );

void main() {
  group('AuroraRadioEngine', () {
    test('interleaves 2 familiar tracks per 1 discovery track and respects batch limit', () {
      final engine = AuroraRadioEngine(random: Random(42));
      final familiar = [
        for (var i = 0; i < 40; i++) _song('wy', 'f$i', 'Familiar $i', 'Artist $i'),
      ];
      final discovery = [
        for (var i = 0; i < 30; i++) _song('qq', 'd$i', 'Discovery $i', 'NewArtist $i'),
      ];

      final batch = engine.composeBatch(
        familiarPool: familiar,
        discoveryPool: discovery,
        limit: 15,
      );

      expect(batch.length, 15);
      // Positions 0,1 = familiar; 2 = discovery; 3,4 = familiar; 5 = discovery ...
      for (var i = 0; i < batch.length; i++) {
        if (i % 3 == 2) {
          expect(batch[i].pluginId, 'qq', reason: 'index $i should be discovery');
        } else {
          expect(batch[i].pluginId, 'wy', reason: 'index $i should be familiar');
        }
      }
    });

    test('deduplicates same song across different plugins via normalized title+artist fingerprint', () {
      final engine = AuroraRadioEngine(random: Random(1));
      final familiar = [
        _song('wy', '101', '稻香', '周杰伦'),
        _song('qq', '202', '稻香 (Live)', '周杰伦'),
      ];
      final discovery = [
        _song('kg', '303', '稻香', '周杰伦'),
        _song('kg', '304', '晴天', '周杰伦'),
      ];

      final batch = engine.composeBatch(
        familiarPool: familiar,
        discoveryPool: discovery,
        limit: 10,
      );

      expect(batch.length, 2);
      final titles = batch.map((e) => e.title).toSet();
      expect(titles.contains('晴天'), isTrue);
    });

    test('avoids recent-80 played tracks first and falls back oldest-first without duplicating tail', () {
      final engine = AuroraRadioEngine(random: Random(7));
      final s1 = _song('wy', '1', 'Oldest', 'A');
      final s2 = _song('wy', '2', 'Middle', 'A');
      final s3 = _song('wy', '3', 'Newest', 'A');
      final s4 = _song('wy', '4', 'Fresh', 'A');
      final queuedTail = _song('wy', '5', 'InQueue', 'A');

      var recent = <String>[];
      recent = AuroraRadioEngine.recordPlayed(recent, s1);
      recent = AuroraRadioEngine.recordPlayed(recent, s2);
      recent = AuroraRadioEngine.recordPlayed(recent, s3);

      final batch = engine.composeBatch(
        familiarPool: [s1, s2, s3, s4, queuedTail],
        discoveryPool: const [],
        recentFingerprints: recent,
        excludeQueue: [queuedTail],
        limit: 10,
      );

      // Fresh must come first, then oldest -> middle -> newest; InQueue must be excluded.
      expect(batch.map((e) => e.title).toList(), ['Fresh', 'Oldest', 'Middle', 'Newest']);
    });

    test('recordPlayed caps history strictly at 80 entries', () {
      var recent = <String>[];
      for (var i = 0; i < 120; i++) {
        recent = AuroraRadioEngine.recordPlayed(
          recent,
          _song('wy', '$i', 'Song $i', 'Artist $i'),
        );
      }
      expect(recent.length, AuroraRadioEngine.recentHistoryLimit);
      expect(
        recent.last,
        AuroraRadioEngine.fingerprint(_song('wy', '119', 'Song 119', 'Artist 119')),
      );
    });
  });

  group('QueueController Aurora Radio integration', () {
    test('replaceUpcoming preserves current track and index while replacing tail', () {
      final qc = QueueController(random: Random(1));
      final t1 = _song('wy', '1', 'Current', 'A');
      final t2 = _song('wy', '2', 'OldNext', 'A');
      final r1 = _song('qq', '3', 'RadioNext1', 'B');
      final r2 = _song('qq', '4', 'RadioNext2', 'B');

      qc.setQueue([t1, t2], startIndex: 0);
      qc.replaceUpcoming([t1, r1, r2], isAuroraRadio: true);

      expect(qc.isAuroraRadio, isTrue);
      expect(qc.currentIndex, 0);
      expect(qc.currentTrack?.id, '1');
      expect(qc.tracks.map((e) => e.id).toList(), ['1', '3', '4']);
    });

    test('QueueSnapshot round-trips isAuroraRadio cleanly', () {
      final qc = QueueController();
      qc.setQueue([_song('wy', '1', 'Song', 'A')], startIndex: 0, isAuroraRadio: true);
      final json = qc.toSnapshot(positionMs: 12345).toJson();
      final restored = QueueSnapshot.fromJson(json);
      expect(restored.isAuroraRadio, isTrue);
      expect(restored.positionMs, 12345);
    });
  });
}
