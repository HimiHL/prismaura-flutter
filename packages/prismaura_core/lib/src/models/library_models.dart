import 'entities.dart';

enum PlaybackOrder { sequential, repeatOne, shuffle }

class LocalPlaylist {
  const LocalPlaylist({
    required this.id,
    required this.title,
    this.artwork,
    this.tracks = const [],
    this.createdAtMs = 0,
    this.updatedAtMs = 0,
  });

  final String id;
  final String title;
  final String? artwork;
  final List<MusicItem> tracks;
  final int createdAtMs;
  final int updatedAtMs;

  LocalPlaylist copyWith({
    String? title,
    String? artwork,
    List<MusicItem>? tracks,
    int? updatedAtMs,
  }) =>
      LocalPlaylist(
        id: id,
        title: title ?? this.title,
        artwork: artwork ?? this.artwork,
        tracks: tracks ?? this.tracks,
        createdAtMs: createdAtMs,
        updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artwork': artwork,
        'tracks': tracks.map((e) => e.toStorageJson()).toList(),
        'createdAtMs': createdAtMs,
        'updatedAtMs': updatedAtMs,
      };

  factory LocalPlaylist.fromJson(Map<String, dynamic> json) => LocalPlaylist(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? '未命名歌单',
        artwork: json['artwork']?.toString(),
        tracks: (json['tracks'] as List?)
                ?.whereType<Map>()
                .map((e) =>
                    MusicItem.fromStorageJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
        createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      );
}

class QueueSnapshot {
  const QueueSnapshot({
    this.tracks = const [],
    this.currentIndex = -1,
    this.positionMs = 0,
    this.order = PlaybackOrder.sequential,
    this.isPersonalRadar = false,
    this.isAuroraRadio = false,
    this.radarPluginId,
    this.radarNextPage = 2,
    this.radarEnded = false,
  });

  final List<MusicItem> tracks;
  final int currentIndex;
  final int positionMs;
  final PlaybackOrder order;
  final bool isPersonalRadar;
  final bool isAuroraRadio;
  final String? radarPluginId;
  final int radarNextPage;
  final bool radarEnded;

  MusicItem? get currentTrack =>
      currentIndex >= 0 && currentIndex < tracks.length
          ? tracks[currentIndex]
          : null;

  Map<String, dynamic> toJson() => {
        'tracks': tracks.map((e) => e.toStorageJson()).toList(),
        'currentIndex': currentIndex,
        'positionMs': positionMs,
        'order': order.name,
        'isPersonalRadar': isPersonalRadar,
        'isAuroraRadio': isAuroraRadio,
        'radarPluginId': radarPluginId,
        'radarNextPage': radarNextPage,
        'radarEnded': radarEnded,
      };

  factory QueueSnapshot.fromJson(Map<String, dynamic> json) => QueueSnapshot(
        tracks: (json['tracks'] as List?)
                ?.whereType<Map>()
                .map((e) =>
                    MusicItem.fromStorageJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
        currentIndex: (json['currentIndex'] as num?)?.toInt() ?? -1,
        positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
        order: PlaybackOrder.values.firstWhere(
          (e) => e.name == json['order'],
          orElse: () => PlaybackOrder.sequential,
        ),
        isPersonalRadar: json['isPersonalRadar'] == true,
        isAuroraRadio: json['isAuroraRadio'] == true,
        radarPluginId: json['radarPluginId']?.toString(),
        radarNextPage: (json['radarNextPage'] as num?)?.toInt() ?? 2,
        radarEnded: json['radarEnded'] == true,
      );
}

class LibraryBackup {
  const LibraryBackup({
    this.schemaVersion = 1,
    this.exportedAtMs = 0,
    this.favorites = const [],
    this.playlists = const [],
    this.history = const [],
    this.searchHistory = const [],
    this.settings = const {},
  });

  final int schemaVersion;
  final int exportedAtMs;
  final List<MusicItem> favorites;
  final List<LocalPlaylist> playlists;
  final List<MusicItem> history;
  final List<String> searchHistory;
  final Map<String, dynamic> settings;

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'exportedAtMs': exportedAtMs,
        'favorites': favorites.map((e) => e.toStorageJson()).toList(),
        'playlists': playlists.map((e) => e.toJson()).toList(),
        'history': history.map((e) => e.toStorageJson()).toList(),
        'searchHistory': searchHistory,
        'settings': settings,
      };

  factory LibraryBackup.fromJson(Map<String, dynamic> json) => LibraryBackup(
        schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
        exportedAtMs: (json['exportedAtMs'] as num?)?.toInt() ?? 0,
        favorites: (json['favorites'] as List?)
                ?.whereType<Map>()
                .map((e) =>
                    MusicItem.fromStorageJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
        playlists: (json['playlists'] as List?)
                ?.whereType<Map>()
                .map(
                    (e) => LocalPlaylist.fromJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
        history: (json['history'] as List?)
                ?.whereType<Map>()
                .map((e) =>
                    MusicItem.fromStorageJson(Map<String, dynamic>.from(e)))
                .toList() ??
            const [],
        searchHistory: (json['searchHistory'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        settings: json['settings'] is Map
            ? Map<String, dynamic>.from(json['settings'] as Map)
            : const {},
      );
}
