import 'dart:math';

import '../models/entities.dart';

/// Client-side smart continuous mix engine ("极光电台 / Aurora Radio").
///
/// Key design properties (performance-first, O(N) single-pass):
/// - **2:1 interleave**: prioritizes 2 familiar tracks (favorites / history /
///   local playlists) per 1 newly discovered track (online radar / recommend /
///   topLists).
/// - **Batch budgets**: up to [initialBatchSize] (60) tracks on first compose,
///   and up to [refillBatchSize] (30) tracks per automatic tail refill.
/// - **Recent-80 cooldown**: avoids tracks played in the most recent 80 radio
///   spins; when candidates run short, falls back oldest-first without ever
///   duplicating tracks already queued at the tail.
/// - **Cross-source deduplication**: normalizes `title + artist` fingerprints
///   so identical songs from different plugins never play back-to-back.
class AuroraRadioEngine {
  AuroraRadioEngine({Random? random}) : _random = random ?? Random();

  static const int initialBatchSize = 60;
  static const int refillBatchSize = 30;
  static const int recentHistoryLimit = 80;
  static const Duration discoveryNetworkBudget = Duration(seconds: 12);

  final Random _random;

  static final RegExp _bracketedRe =
      RegExp(r'[\(\[（【《][^)\]）】》]{1,24}[\)\]）】》]');
  static final RegExp _nonWordRe =
      RegExp(r'[\s\-_·.,!?;:"\x27/\\&+]+');

  /// Computes a normalized cross-source fingerprint (`title|artist`) so the same
  /// song across different music plugins deduplicates reliably in O(1).
  static String fingerprint(MusicItem item) {
    final title = _normalizePart(item.title);
    final artist = _normalizePart(item.artist);
    if (title.isEmpty) return item.key;
    return '$title|$artist';
  }

  static String _normalizePart(String raw) {
    if (raw.isEmpty) return '';
    var s = raw.toLowerCase().trim();
    s = s.replaceAll(_bracketedRe, '');
    s = s.replaceAll(_nonWordRe, '');
    return s;
  }

  /// Appends [track] to the rolling recent-80 list (most recent at the end),
  /// returning the bounded list ready for persistence.
  static List<String> recordPlayed(
    List<String> existingRecent,
    MusicItem track, {
    int limit = recentHistoryLimit,
  }) {
    final fp = fingerprint(track);
    final next = List<String>.of(existingRecent)..remove(fp)..add(fp);
    if (next.length > limit) {
      return next.sublist(next.length - limit);
    }
    return next;
  }

  /// Composes up to [limit] deduplicated tracks alternating 2 familiar tracks
  /// with 1 discovery track.
  ///
  /// - [familiarPool]: local favorites, recent history, and local playlist tracks.
  /// - [discoveryPool]: online radar / recommend / topList tracks.
  /// - [recentFingerprints]: ordered oldest -> newest (max 80).
  /// - [excludeQueue]: tracks already sitting in the upcoming queue (never duplicated).
  List<MusicItem> composeBatch({
    required List<MusicItem> familiarPool,
    required List<MusicItem> discoveryPool,
    List<String> recentFingerprints = const [],
    List<MusicItem> excludeQueue = const [],
    int limit = initialBatchSize,
  }) {
    if (limit <= 0) return const [];

    final excludedKeys = <String>{};
    final excludedFps = <String>{};
    for (final t in excludeQueue) {
      excludedKeys.add(t.key);
      excludedFps.add(fingerprint(t));
    }

    // Map each recent fingerprint to its recency index (0 = oldest, N-1 = newest).
    final recentRank = <String, int>{};
    for (var i = 0; i < recentFingerprints.length; i++) {
      recentRank[recentFingerprints[i]] = i;
    }

    final famFresh = <MusicItem>[];
    final famOld = <({MusicItem item, int rank})>[];
    final famFps = <String>{};

    void addToFamiliar(MusicItem item) {
      final fp = fingerprint(item);
      if (excludedKeys.contains(item.key) || excludedFps.contains(fp)) return;
      if (!famFps.add(fp)) return;
      final rank = recentRank[fp];
      if (rank == null) {
        famFresh.add(item);
      } else {
        famOld.add((item: item, rank: rank));
      }
    }

    for (final item in familiarPool) {
      addToFamiliar(item);
    }

    final discFresh = <MusicItem>[];
    final discOld = <({MusicItem item, int rank})>[];
    final discFps = <String>{};

    for (final item in discoveryPool) {
      final fp = fingerprint(item);
      if (excludedKeys.contains(item.key) ||
          excludedFps.contains(fp) ||
          famFps.contains(fp)) {
        continue;
      }
      if (!discFps.add(fp)) continue;
      final rank = recentRank[fp];
      if (rank == null) {
        discFresh.add(item);
      } else {
        discOld.add((item: item, rank: rank));
      }
    }

    famFresh.shuffle(_random);
    discFresh.shuffle(_random);
    famOld.sort((a, b) => a.rank.compareTo(b.rank));
    discOld.sort((a, b) => a.rank.compareTo(b.rank));

    final familiarOrdered = <MusicItem>[
      ...famFresh,
      for (final e in famOld) e.item,
    ];
    final discoveryOrdered = <MusicItem>[
      ...discFresh,
      for (final e in discOld) e.item,
    ];

    final out = <MusicItem>[];
    var fi = 0;
    var di = 0;

    // 2:1 interleave: 2 familiar tracks -> 1 discovery track.
    while (out.length < limit &&
        (fi < familiarOrdered.length || di < discoveryOrdered.length)) {
      for (var k = 0; k < 2 && out.length < limit && fi < familiarOrdered.length; k++) {
        out.add(familiarOrdered[fi++]);
      }
      if (out.length < limit && di < discoveryOrdered.length) {
        out.add(discoveryOrdered[di++]);
      }
    }

    return out;
  }
}
