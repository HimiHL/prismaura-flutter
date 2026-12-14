import 'dart:math';

import '../models/entities.dart';
import '../models/library_models.dart';

/// Platform-agnostic playback queue manager supporting:
/// - Sequential / RepeatOne / deterministic Fisher-Yates Shuffle deck
/// - Accurate upcoming/previous index prediction for prefetching in ALL modes
/// - Personal Radar endless playback with 15-track played sliding window (PLUGIN_API §4.8)
/// - Resume snapshot serialization
class QueueController {
  QueueController({Random? random}) : _random = random ?? Random();

  static const int radarHistoryWindow = 15;

  final Random _random;
  List<MusicItem> _tracks = [];
  int _currentIndex = -1;
  PlaybackOrder _order = PlaybackOrder.sequential;

  /// Deterministic Fisher-Yates permutation of `0.._tracks.length - 1` used in
  /// [PlaybackOrder.shuffle] so prefetching knows the exact next 3 / prev 2 tracks
  /// and `previous()` returns to the actual previous song played.
  List<int> _shuffleOrder = [];
  int _shufflePos = -1;

  bool _isPersonalRadar = false;
  bool _isAuroraRadio = false;
  String? _radarPluginId;
  int _radarNextPage = 2;
  bool _radarEnded = false;

  List<MusicItem> get tracks => List.unmodifiable(_tracks);
  int get currentIndex => _currentIndex;
  PlaybackOrder get order => _order;
  bool get isPersonalRadar => _isPersonalRadar;
  bool get isAuroraRadio => _isAuroraRadio;
  String? get radarPluginId => _radarPluginId;
  int get radarNextPage => _radarNextPage;
  bool get radarEnded => _radarEnded;
  bool get isEmpty => _tracks.isEmpty;

  MusicItem? get currentTrack =>
      _currentIndex >= 0 && _currentIndex < _tracks.length
          ? _tracks[_currentIndex]
          : null;

  /// True when personal radar queue is near tail and needs more tracks fetched.
  bool get needsRadarMore =>
      _isPersonalRadar &&
      !_radarEnded &&
      _radarPluginId != null &&
      (_tracks.length - 1 - _currentIndex) <= 3;

  /// True when Aurora Radio queue is near tail and should auto-refill.
  bool get needsRadioMore =>
      _isAuroraRadio &&
      _tracks.isNotEmpty &&
      (_tracks.length - 1 - _currentIndex) <= 5;

  void setQueue(
    List<MusicItem> tracks, {
    int startIndex = 0,
    bool isPersonalRadar = false,
    bool isAuroraRadio = false,
    String? radarPluginId,
    int radarNextPage = 2,
    bool radarEnded = false,
  }) {
    _tracks = List<MusicItem>.of(tracks);
    _currentIndex =
        _tracks.isEmpty ? -1 : startIndex.clamp(0, _tracks.length - 1);
    _isPersonalRadar = isPersonalRadar;
    _isAuroraRadio = isAuroraRadio;
    _radarPluginId = radarPluginId;
    _radarNextPage = radarNextPage;
    _radarEnded = radarEnded;
    _rebuildShuffleDeck(pinCurrentAtFront: true);
  }

  void setAuroraRadio(bool enabled) {
    _isAuroraRadio = enabled;
    if (enabled) {
      _isPersonalRadar = false;
    }
  }

  /// Replaces only the upcoming tail after [_currentIndex] while preserving
  /// the currently playing track and its playback progress untouched.
  void replaceUpcoming(
    List<MusicItem> upcoming, {
    bool? isAuroraRadio,
  }) {
    if (isAuroraRadio != null) {
      setAuroraRadio(isAuroraRadio);
    }
    if (_tracks.isEmpty || _currentIndex < 0) {
      setQueue(
        upcoming,
        startIndex: 0,
        isAuroraRadio: _isAuroraRadio,
      );
      return;
    }
    final kept = _tracks.sublist(0, _currentIndex + 1);
    final existingKeys = kept.map((e) => e.key).toSet();
    final filtered = <MusicItem>[
      for (final t in upcoming)
        if (existingKeys.add(t.key)) t,
    ];
    _tracks = [...kept, ...filtered];
    _rebuildShuffleDeck(pinCurrentAtFront: true);
    _trimRadarWindow();
  }

  /// Appends fresh Aurora Radio tracks to the tail and bounds played history.
  void appendRadioTracks(List<MusicItem> incoming) {
    final existingKeys = _tracks.map((e) => e.key).toSet();
    final addedIndices = <int>[];
    for (final track in incoming) {
      if (existingKeys.add(track.key)) {
        addedIndices.add(_tracks.length);
        _tracks.add(track);
      }
    }
    if (addedIndices.isNotEmpty && _shuffleOrder.isNotEmpty) {
      addedIndices.shuffle(_random);
      _shuffleOrder.addAll(addedIndices);
    }
    _trimRadarWindow();
  }

  void restoreSnapshot(QueueSnapshot snapshot) {
    _order = snapshot.order;
    setQueue(
      snapshot.tracks,
      startIndex: snapshot.currentIndex,
      isPersonalRadar: snapshot.isPersonalRadar,
      isAuroraRadio: snapshot.isAuroraRadio,
      radarPluginId: snapshot.radarPluginId,
      radarNextPage: snapshot.radarNextPage,
      radarEnded: snapshot.radarEnded,
    );
  }

  QueueSnapshot toSnapshot({int positionMs = 0}) => QueueSnapshot(
        tracks: List<MusicItem>.of(_tracks),
        currentIndex: _currentIndex,
        positionMs: positionMs,
        order: _order,
        isPersonalRadar: _isPersonalRadar,
        isAuroraRadio: _isAuroraRadio,
        radarPluginId: _radarPluginId,
        radarNextPage: _radarNextPage,
        radarEnded: _radarEnded,
      );

  void setOrder(PlaybackOrder order) {
    final wasShuffle = _order == PlaybackOrder.shuffle;
    _order = order;
    if (order == PlaybackOrder.shuffle && !wasShuffle) {
      _rebuildShuffleDeck(pinCurrentAtFront: true);
    }
  }

  PlaybackOrder cycleOrder() {
    final nextOrder = switch (_order) {
      PlaybackOrder.sequential => PlaybackOrder.repeatOne,
      PlaybackOrder.repeatOne => PlaybackOrder.shuffle,
      PlaybackOrder.shuffle => PlaybackOrder.sequential,
    };
    setOrder(nextOrder);
    return _order;
  }

  /// Returns exact upcoming [nextCount] and previous [prevCount] track indices
  /// honoring the active playback mode (including Fisher-Yates shuffle deck).
  List<int> adjacentIndices({int nextCount = 3, int prevCount = 2}) {
    final n = _tracks.length;
    if (n <= 1 || _currentIndex < 0) return const [];

    final out = <int>[];
    final seen = <int>{_currentIndex};

    if (_order == PlaybackOrder.shuffle && _shuffleOrder.length == n && _shufflePos >= 0) {
      for (var d = 1; d <= nextCount; d++) {
        final idx = _shuffleOrder[(_shufflePos + d) % n];
        if (seen.add(idx)) out.add(idx);
      }
      for (var d = 1; d <= prevCount; d++) {
        final idx = _shuffleOrder[(_shufflePos - d + n) % n];
        if (seen.add(idx)) out.add(idx);
      }
      return out;
    }

    for (var d = 1; d <= nextCount; d++) {
      final idx = (_currentIndex + d) % n;
      if (seen.add(idx)) out.add(idx);
    }
    for (var d = 1; d <= prevCount; d++) {
      final idx = (_currentIndex - d + n) % n;
      if (seen.add(idx)) out.add(idx);
    }
    return out;
  }

  void appendRadarTracks(
    List<MusicItem> incoming, {
    required int nextPage,
    required bool isEnd,
  }) {
    final existingKeys = _tracks.map((e) => e.key).toSet();
    final addedIndices = <int>[];
    for (final track in incoming) {
      if (existingKeys.add(track.key)) {
        addedIndices.add(_tracks.length);
        _tracks.add(track);
      }
    }
    if (addedIndices.isNotEmpty && _shuffleOrder.isNotEmpty) {
      addedIndices.shuffle(_random);
      _shuffleOrder.addAll(addedIndices);
    }
    _radarNextPage = nextPage;
    _radarEnded = isEnd;
    _trimRadarWindow();
  }

  void addNext(MusicItem track) {
    if (_tracks.isEmpty) {
      setQueue([track], startIndex: 0);
      return;
    }
    final insertAt = (_currentIndex + 1).clamp(0, _tracks.length);
    _tracks.insert(insertAt, track);
    if (_shuffleOrder.isNotEmpty) {
      for (var i = 0; i < _shuffleOrder.length; i++) {
        if (_shuffleOrder[i] >= insertAt) _shuffleOrder[i]++;
      }
      final deckInsert = (_shufflePos + 1).clamp(0, _shuffleOrder.length);
      _shuffleOrder.insert(deckInsert, insertAt);
    }
  }

  void removeAt(int index) {
    if (index < 0 || index >= _tracks.length) return;
    _tracks.removeAt(index);
    if (_tracks.isEmpty) {
      _currentIndex = -1;
      _shuffleOrder = [];
      _shufflePos = -1;
      return;
    }
    if (index < _currentIndex) {
      _currentIndex--;
    } else if (_currentIndex >= _tracks.length) {
      _currentIndex = _tracks.length - 1;
    }
    _rebuildShuffleDeck(pinCurrentAtFront: true);
  }

  MusicItem? selectIndex(int index) {
    if (index < 0 || index >= _tracks.length) return null;
    _currentIndex = index;
    final posInDeck = _shuffleOrder.indexOf(index);
    if (posInDeck >= 0) {
      _shufflePos = posInDeck;
    } else {
      _rebuildShuffleDeck(pinCurrentAtFront: true);
    }
    _trimRadarWindow();
    return _tracks[_currentIndex];
  }

  MusicItem? next({bool userInitiated = false}) {
    if (_tracks.isEmpty) return null;
    if (!userInitiated && _order == PlaybackOrder.repeatOne) {
      return currentTrack;
    }
    if (_order == PlaybackOrder.shuffle && _tracks.length > 1) {
      if (_shuffleOrder.length != _tracks.length || _shufflePos < 0) {
        _rebuildShuffleDeck(pinCurrentAtFront: true);
      }
      if (_shufflePos + 1 < _shuffleOrder.length) {
        _shufflePos++;
        _currentIndex = _shuffleOrder[_shufflePos];
      } else {
        // Completed full shuffle pass: reshuffle avoiding immediate repeat.
        final lastIdx = _currentIndex;
        _rebuildShuffleDeck(pinCurrentAtFront: false);
        if (_shuffleOrder.length > 1 && _shuffleOrder.first == lastIdx) {
          final swap = _shuffleOrder[1];
          _shuffleOrder[1] = _shuffleOrder[0];
          _shuffleOrder[0] = swap;
        }
        _shufflePos = 0;
        _currentIndex = _shuffleOrder[0];
      }
    } else {
      _currentIndex = (_currentIndex + 1) % _tracks.length;
    }
    _trimRadarWindow();
    return currentTrack;
  }

  MusicItem? previous() {
    if (_tracks.isEmpty) return null;
    if (_order == PlaybackOrder.shuffle &&
        _shuffleOrder.length == _tracks.length &&
        _shufflePos >= 0) {
      _shufflePos = (_shufflePos - 1 + _shuffleOrder.length) % _shuffleOrder.length;
      _currentIndex = _shuffleOrder[_shufflePos];
    } else {
      _currentIndex = (_currentIndex - 1 + _tracks.length) % _tracks.length;
    }
    return currentTrack;
  }

  void _rebuildShuffleDeck({required bool pinCurrentAtFront}) {
    final n = _tracks.length;
    if (n == 0) {
      _shuffleOrder = [];
      _shufflePos = -1;
      return;
    }
    final indices = List<int>.generate(n, (i) => i);
    if (pinCurrentAtFront && _currentIndex >= 0 && _currentIndex < n) {
      indices.remove(_currentIndex);
      indices.shuffle(_random);
      _shuffleOrder = [_currentIndex, ...indices];
      _shufflePos = 0;
    } else {
      indices.shuffle(_random);
      _shuffleOrder = indices;
      _shufflePos = _shuffleOrder.indexOf(_currentIndex);
    }
  }

  void _trimRadarWindow() {
    if (!_isPersonalRadar && !_isAuroraRadio) return;
    if (_currentIndex > radarHistoryWindow) {
      final drop = _currentIndex - radarHistoryWindow;
      _tracks.removeRange(0, drop);
      _currentIndex -= drop;
      _rebuildShuffleDeck(pinCurrentAtFront: true);
    }
  }
}
