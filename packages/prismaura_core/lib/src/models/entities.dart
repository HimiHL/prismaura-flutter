import 'dart:convert';

/// Canonical entity identity: pluginId + id (fallback to raw/title if id missing).
String entityKey(String pluginId, String id, {String? fallback}) {
  final cleanId = id.trim();
  if (cleanId.isNotEmpty) return '$pluginId::$cleanId';
  return '$pluginId::fallback::${(fallback ?? '').trim()}';
}

/// Quality tier constants & ordering per PrismAura PLUGIN_API §4.2.
class QualityRanks {
  static const List<String> defaultQualities = [
    'low',
    'standard',
    'high',
    'super',
  ];

  static const Map<String, int> _standardOrder = {
    'low': 100,
    'standard': 200,
    'high': 300,
    'super': 400,
    'flac': 500,
    'flac24bit': 510,
    'hires': 520,
    'dolby': 530,
    'atmos': 540,
    'atmos_plus': 550,
    'master': 560,
  };

  static final RegExp _kbpsPattern = RegExp(r'^(\d+)k$', caseSensitive: false);

  static int? numericKbps(String quality) {
    final m = _kbpsPattern.firstMatch(quality.trim());
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  static String formatLabel(String quality) {
    final kbps = numericKbps(quality);
    if (kbps != null) return '$kbps kbps';
    return switch (quality.toLowerCase()) {
      'low' => '流畅 (low)',
      'standard' => '标准 (standard)',
      'high' => '高品质 (high)',
      'super' => '无损 (super)',
      'flac' => 'FLAC 无损',
      'flac24bit' => 'FLAC 24-bit',
      'hires' => 'Hi-Res',
      'dolby' => '杜比全景声',
      'atmos' => 'Atmos',
      'atmos_plus' => 'Atmos+',
      'master' => '母带 (Master)',
      _ => quality,
    };
  }

  /// Sorts qualities keeping numeric kbps ascending, standard/hi-res ascending,
  /// and unknown custom keys in original relative order.
  static List<String> sortQualities(List<String> input) {
    final deduped = <String>[];
    for (final q in input) {
      final clean = q.trim();
      if (clean.isNotEmpty && !deduped.contains(clean)) {
        deduped.add(clean);
      }
    }
    if (deduped.isEmpty) return List.of(defaultQualities);

    final indexed = deduped.asMap().entries.toList();
    int rankOf(String q) {
      final lower = q.toLowerCase();
      final std = _standardOrder[lower];
      if (std != null) return std;
      final kbps = numericKbps(lower);
      if (kbps != null) return 50 + kbps.clamp(1, 9999);
      return 100000;
    }

    indexed.sort((a, b) {
      final ra = rankOf(a.value);
      final rb = rankOf(b.value);
      if (ra != rb) return ra.compareTo(rb);
      return a.key.compareTo(b.key);
    });
    return indexed.map((e) => e.value).toList();
  }

  /// Returns ordered fallback candidates for a desired quality preference.
  static List<String> fallbackChain(
    List<String> available,
    String preferred,
  ) {
    final sorted = sortQualities(available);
    if (sorted.isEmpty) return ['standard'];
    final targetIdx = sorted.indexWhere(
      (q) => q.toLowerCase() == preferred.toLowerCase(),
    );
    final result = <String>[];
    if (targetIdx >= 0) {
      for (var i = targetIdx; i >= 0; i--) {
        result.add(sorted[i]);
      }
      for (var i = targetIdx + 1; i < sorted.length; i++) {
        result.add(sorted[i]);
      }
    } else {
      // Map preference tier (low/standard/high/super) to position in sorted list.
      final idx = switch (preferred.toLowerCase()) {
        'low' => 0,
        'standard' => (sorted.length * 0.35).floor().clamp(0, sorted.length - 1),
        'high' => (sorted.length * 0.7).floor().clamp(0, sorted.length - 1),
        _ => sorted.length - 1,
      };
      for (var i = idx; i >= 0; i--) {
        result.add(sorted[i]);
      }
      for (var i = idx + 1; i < sorted.length; i++) {
        result.add(sorted[i]);
      }
    }
    if (sorted.contains('standard') && !result.contains('standard')) {
      result.add('standard');
    }
    return result;
  }

  /// Returns the next lower quality strictly below [current] that is not in
  /// [excluded] (case-insensitive), or `null` if already at the lowest tier.
  static String? nextLowerQuality(
    List<String> available,
    String current, {
    Set<String> excluded = const {},
  }) {
    final sorted = sortQualities(available);
    if (sorted.isEmpty) return null;
    final lowerExcluded = excluded.map((e) => e.toLowerCase()).toSet();
    final curLower = current.toLowerCase();
    final curIdx = sorted.indexWhere((q) => q.toLowerCase() == curLower);
    final startIdx = curIdx >= 0 ? curIdx - 1 : sorted.length - 1;
    for (var i = startIdx; i >= 0; i--) {
      final candidate = sorted[i];
      final candLower = candidate.toLowerCase();
      if (candLower != curLower && !lowerExcluded.contains(candLower)) {
        return candidate;
      }
    }
    return null;
  }
}

/// Music track entity preserving all plugin-private fields in [raw].
class MusicItem {
  const MusicItem({
    required this.pluginId,
    required this.id,
    required this.title,
    this.artist = '',
    this.album = '',
    this.artwork,
    this.durationSec,
    this.url,
    this.rawLrc,
    this.lrc,
    this.mvId,
    this.artistId,
    this.albumId,
    this.vip = false,
    this.qualities = const [],
    this.raw = const {},
  });

  final String pluginId;
  final String id;
  final String title;
  final String artist;
  final String album;
  final String? artwork;
  final double? durationSec;
  final String? url;
  final String? rawLrc;
  final String? lrc;
  final String? mvId;
  final String? artistId;
  final String? albumId;
  final bool vip;
  final List<String> qualities;
  final Map<String, dynamic> raw;

  String get key => entityKey(pluginId, id, fallback: '$title|$artist|$album');

  Duration? get duration => durationSec == null || durationSec! <= 0
      ? null
      : Duration(milliseconds: (durationSec! * 1000).round());

  bool get hasMv => mvId != null && mvId!.trim().isNotEmpty;

  factory MusicItem.fromPluginJson(
    String pluginId,
    Map<String, dynamic> json,
  ) {
    final rawCopy = Map<String, dynamic>.from(json);
    final rawId = json['id']?.toString() ?? '';
    final title = (json['title'] ?? json['name'] ?? '').toString().trim();
    final artist = (json['artist'] ?? '').toString().trim();
    final album = (json['album'] ?? '').toString().trim();
    final artwork = _firstNonEmpty([
      json['artwork']?.toString(),
      json['coverImg']?.toString(),
    ]);
    final duration = _parseDouble(json['duration']);
    final qualitiesMap = json['qualities'];
    final qualities = <String>[];
    if (qualitiesMap is Map) {
      for (final entry in qualitiesMap.entries) {
        if (entry.value != null && entry.value != false) {
          qualities.add(entry.key.toString());
        }
      }
    }
    return MusicItem(
      pluginId: pluginId,
      id: rawId,
      title: title.isEmpty ? '未知曲目' : title,
      artist: artist,
      album: album,
      artwork: artwork,
      durationSec: duration,
      url: _nonEmpty(json['url']?.toString()),
      rawLrc: _nonEmpty(json['rawLrc']?.toString()),
      lrc: _nonEmpty(json['lrc']?.toString()),
      mvId: _nonEmpty(json['mvId']?.toString()),
      artistId: _nonEmpty(json['artistId']?.toString()),
      albumId: _nonEmpty(json['albumId']?.toString()),
      vip: json['vip'] == true,
      qualities: qualities,
      raw: rawCopy,
    );
  }

  /// Payload passed back into plugin methods with all private fields intact.
  Map<String, dynamic> toPluginPayload() {
    final map = Map<String, dynamic>.from(raw);
    map['id'] = id;
    map['title'] = title;
    if (artist.isNotEmpty) map['artist'] = artist;
    if (album.isNotEmpty) map['album'] = album;
    if (artwork != null) map['artwork'] = artwork;
    if (durationSec != null) map['duration'] = durationSec;
    if (url != null) map['url'] = url;
    if (mvId != null) map['mvId'] = mvId;
    return map;
  }

  Map<String, dynamic> toStorageJson() => {
        'pluginId': pluginId,
        'id': id,
        'title': title,
        'artist': artist,
        'album': album,
        'artwork': artwork,
        'durationSec': durationSec,
        'url': url,
        'rawLrc': rawLrc,
        'lrc': lrc,
        'mvId': mvId,
        'artistId': artistId,
        'albumId': albumId,
        'vip': vip,
        'qualities': qualities,
        'raw': raw,
      };

  factory MusicItem.fromStorageJson(Map<String, dynamic> json) {
    final raw = json['raw'] is Map
        ? Map<String, dynamic>.from(json['raw'] as Map)
        : <String, dynamic>{};
    return MusicItem(
      pluginId: json['pluginId']?.toString() ?? '',
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      artist: json['artist']?.toString() ?? '',
      album: json['album']?.toString() ?? '',
      artwork: json['artwork']?.toString(),
      durationSec: _parseDouble(json['durationSec']),
      url: json['url']?.toString(),
      rawLrc: json['rawLrc']?.toString(),
      lrc: json['lrc']?.toString(),
      mvId: json['mvId']?.toString(),
      artistId: json['artistId']?.toString(),
      albumId: json['albumId']?.toString(),
      vip: json['vip'] == true,
      qualities: (json['qualities'] as List?)?.map((e) => '$e').toList() ?? const [],
      raw: raw,
    );
  }

  MusicItem copyWith({
    String? pluginId,
    String? id,
    String? title,
    String? artist,
    String? album,
    String? artwork,
    double? durationSec,
    String? url,
    String? rawLrc,
    String? lrc,
    String? mvId,
    String? artistId,
    String? albumId,
    bool? vip,
    List<String>? qualities,
    Map<String, dynamic>? raw,
  }) {
    return MusicItem(
      pluginId: pluginId ?? this.pluginId,
      id: id ?? this.id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      artwork: artwork ?? this.artwork,
      durationSec: durationSec ?? this.durationSec,
      url: url ?? this.url,
      rawLrc: rawLrc ?? this.rawLrc,
      lrc: lrc ?? this.lrc,
      mvId: mvId ?? this.mvId,
      artistId: artistId ?? this.artistId,
      albumId: albumId ?? this.albumId,
      vip: vip ?? this.vip,
      qualities: qualities ?? this.qualities,
      raw: raw ?? this.raw,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is MusicItem && other.key == key);

  @override
  int get hashCode => key.hashCode;
}

/// Generic remote entity (Artist / Album / Playlist / TopList) preserving [raw].
class RemoteEntity {
  const RemoteEntity({
    required this.pluginId,
    required this.id,
    required this.title,
    this.artist,
    this.artwork,
    this.description,
    this.date,
    this.worksNum,
    this.fans,
    this.raw = const {},
  });

  final String pluginId;
  final String id;
  final String title;
  final String? artist;
  final String? artwork;
  final String? description;
  final String? date;
  final int? worksNum;
  final int? fans;
  final Map<String, dynamic> raw;

  String get key => entityKey(pluginId, id, fallback: title);

  factory RemoteEntity.fromPluginJson(
    String pluginId,
    Map<String, dynamic> json,
  ) {
    final rawCopy = Map<String, dynamic>.from(json);
    return RemoteEntity(
      pluginId: pluginId,
      id: json['id']?.toString() ?? '',
      title: _firstNonEmpty([
            json['title']?.toString(),
            json['name']?.toString(),
          ]) ??
          '未命名',
      artist: _nonEmpty(json['artist']?.toString()),
      artwork: _normalizeImageUrl(_firstNonEmpty([
        json['artwork']?.toString(),
        json['coverImg']?.toString(),
        json['coverImgUrl']?.toString(),
        json['picUrl']?.toString(),
        json['pic']?.toString(),
        json['img']?.toString(),
        json['avatar']?.toString(),
      ])),
      description: _nonEmpty(json['description']?.toString()),
      date: _firstNonEmpty([
        json['date']?.toString(),
        json['publishDate']?.toString(),
      ]),
      worksNum: _parseInt(json['worksNum'] ?? json['musicSize']),
      fans: _parseInt(json['fans']),
      raw: rawCopy,
    );
  }

  Map<String, dynamic> toPluginPayload() {
    final map = Map<String, dynamic>.from(raw);
    if (id.isNotEmpty) map['id'] = id;
    map['title'] = title;
    map['name'] ??= title;
    if (artwork != null) map['artwork'] = artwork;
    return map;
  }

  RemoteEntity mergeSupplement(Map<String, dynamic>? primary,
      {Map<String, dynamic>? supplement}) {
    final mergedRaw = Map<String, dynamic>.from(raw);
    if (supplement != null) mergedRaw.addAll(supplement);
    if (primary != null) mergedRaw.addAll(primary);
    // Preserve original non-empty id per PLUGIN_API §3.2.
    if (id.isNotEmpty) mergedRaw['id'] = id;
    return RemoteEntity.fromPluginJson(pluginId, mergedRaw);
  }
}

/// Resolved audio stream from `getMediaSource`.
class MediaSource {
  const MediaSource({
    required this.url,
    this.headers = const {},
    this.userAgent,
    this.maxAge,
    this.ekey,
    this.cek,
    this.quality,
  });

  final String url;
  final Map<String, String> headers;
  final String? userAgent;
  final double? maxAge;
  final String? ekey;
  final String? cek;
  final String? quality;

  bool get hasEncryptionKey =>
      (ekey != null && ekey!.trim().isNotEmpty) ||
      (cek != null && cek!.trim().isNotEmpty);

  Map<String, String> get effectiveHeaders {
    final out = Map<String, String>.from(headers);
    if (userAgent != null &&
        userAgent!.trim().isNotEmpty &&
        !out.keys.any((k) => k.toLowerCase() == 'user-agent')) {
      out['User-Agent'] = userAgent!.trim();
    }
    return out;
  }

  factory MediaSource.fromJson(Map<String, dynamic> json, {String? quality}) {
    final headers = <String, String>{};
    if (json['headers'] is Map) {
      (json['headers'] as Map).forEach((k, v) {
        if (k != null && v != null) headers['$k'] = '$v';
      });
    }
    return MediaSource(
      url: json['url']?.toString().trim() ?? '',
      headers: headers,
      userAgent: _nonEmpty(json['userAgent']?.toString()),
      maxAge: _parseDouble(json['maxAge']),
      ekey: _nonEmpty(json['ekey']?.toString()),
      cek: _nonEmpty(json['cek']?.toString()),
      quality: quality ?? _nonEmpty(json['quality']?.toString()),
    );
  }

  Map<String, dynamic> toCacheJson() => {
        'url': url,
        'headers': headers,
        if (userAgent != null) 'userAgent': userAgent,
        if (maxAge != null) 'maxAge': maxAge,
        if (quality != null) 'quality': quality,
      };

  String toCacheString() => jsonEncode(toCacheJson());
}

/// Resolved MV source from `getMvSource` (Prism extension §4.3).
class MvSource {
  const MvSource({
    required this.url,
    this.audioUrl,
    this.headers = const {},
    this.userAgent,
    this.backupUrls = const [],
    this.backupAudioUrls = const [],
    this.quality,
    this.availableVideoQualities = const [],
  });

  final String url;
  final String? audioUrl;
  final Map<String, String> headers;
  final String? userAgent;
  final List<String> backupUrls;
  final List<String> backupAudioUrls;
  final String? quality;
  final List<String> availableVideoQualities;

  Map<String, String> get effectiveHeaders {
    final out = Map<String, String>.from(headers);
    if (userAgent != null &&
        userAgent!.trim().isNotEmpty &&
        !out.keys.any((k) => k.toLowerCase() == 'user-agent')) {
      out['User-Agent'] = userAgent!.trim();
    }
    return out;
  }

  factory MvSource.fromJson(Map<String, dynamic> json) {
    final headers = <String, String>{};
    if (json['headers'] is Map) {
      (json['headers'] as Map).forEach((k, v) {
        if (k != null && v != null) headers['$k'] = '$v';
      });
    }
    final qualities = <String>[];
    if (json['availableVideoQualities'] is List) {
      for (final item in json['availableVideoQualities'] as List) {
        if (item is String && item.trim().isNotEmpty) {
          qualities.add(item.trim());
        } else if (item is Map && item['key'] != null) {
          qualities.add(item['key'].toString());
        }
      }
    }
    return MvSource(
      url: json['url']?.toString().trim() ?? '',
      audioUrl: _nonEmpty(json['audioUrl']?.toString()),
      headers: headers,
      userAgent: _nonEmpty(json['userAgent']?.toString()),
      backupUrls: (json['backupUrls'] as List?)
              ?.map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const [],
      backupAudioUrls: (json['backupAudioUrls'] as List?)
              ?.map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const [],
      quality: _nonEmpty(json['quality']?.toString()),
      availableVideoQualities: qualities,
    );
  }
}

class HotSearchItem {
  const HotSearchItem({
    required this.pluginId,
    required this.title,
    String? keyword,
    this.artwork,
    this.subtitle,
  }) : keyword = keyword ?? title;

  final String pluginId;
  final String title;
  final String keyword;
  final String? artwork;
  final String? subtitle;
}

class TagItem {
  const TagItem({required this.id, required this.title});
  final String id;
  final String title;

  Map<String, dynamic> toJson() => {'id': id, 'title': title};
}

class TagGroup {
  const TagGroup({required this.title, required this.data});
  final String title;
  final List<TagItem> data;
}

class RecommendTagsResult {
  const RecommendTagsResult({
    this.pinned = const [],
    this.groups = const [],
  });
  final List<TagItem> pinned;
  final List<TagGroup> groups;
}

class TopListGroup {
  const TopListGroup({required this.title, required this.items});
  final String title;
  final List<RemoteEntity> items;
}

class PagedResult<T> {
  const PagedResult({
    required this.data,
    required this.isEnd,
    this.nextPage,
  });
  final List<T> data;
  final bool isEnd;
  final int? nextPage;
}

class DetailPageResult {
  const DetailPageResult({
    required this.tracks,
    required this.isEnd,
    this.entity,
    this.nextPage,
  });
  final List<MusicItem> tracks;
  final bool isEnd;
  final RemoteEntity? entity;
  final int? nextPage;
}

class ImportPlaylistResult {
  const ImportPlaylistResult({
    required this.tracks,
    this.title,
    this.artwork,
    this.worksNum,
  });
  final List<MusicItem> tracks;
  final String? title;
  final String? artwork;
  final int? worksNum;
}

/// Decodes common HTML entities (`&amp;`, `&#38;`, `&#39;`, `&#x27;`, `&quot;`,
/// `&lt;`, `&gt;`, `&nbsp;`, etc.) returned by music platform APIs like QQ Music.
String decodeHtmlEntities(String input) {
  if (!input.contains('&')) return input;
  var out = input
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&nbsp;', ' ');
  out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    return (code != null && code > 0 && code <= 0x10FFFF)
        ? String.fromCharCode(code)
        : m.group(0)!;
  });
  out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
    final code = int.tryParse(m.group(1)!, radix: 16);
    return (code != null && code > 0 && code <= 0x10FFFF)
        ? String.fromCharCode(code)
        : m.group(0)!;
  });
  return out;
}

String? _normalizeImageUrl(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.isEmpty) return null;
  if (s.startsWith('//')) s = 'https:$s';
  // NetEase NOS chained `?imageView=...%7Cwatermark...` URLs return 403 in Dart HttpClient
  // and add watermarks; replace with clean 400x400 `?param=400y400`.
  if (s.contains('music.126.net/') && s.contains('imageView=')) {
    final qIdx = s.indexOf('?');
    if (qIdx > 0) s = '${s.substring(0, qIdx)}?param=400y400';
  }
  return s;
}

String? _nonEmpty(String? s) {
  if (s == null) return null;
  final t = s.trim();
  return t.isEmpty ? null : t;
}

String? _firstNonEmpty(List<String?> values) {
  for (final v in values) {
    final cleaned = _nonEmpty(v);
    if (cleaned != null) return cleaned;
  }
  return null;
}

double? _parseDouble(dynamic value) {
  if (value is num && value.isFinite) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}

int? _parseInt(dynamic value) {
  if (value is int) return value;
  if (value is num && value.isFinite) return value.round();
  if (value is String) return int.tryParse(value.trim());
  return null;
}
