import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:prismaura_storage/prismaura_storage.dart';

/// Controls the native Windows (Win32 + GDI+) / macOS (`NSPanel`) floating
/// desktop lyrics window over `MethodChannel('prismaura/desktop_lyrics')`.
class DesktopLyricsService {
  DesktopLyricsService({
    required PrismauraStorage storage,
    required this.onPrev,
    required this.onTogglePlayPause,
    required this.onNext,
    required this.onStateChanged,
  }) : _storage = storage;

  static const MethodChannel _channel =
      MethodChannel('prismaura/desktop_lyrics');

  static const _kvVisible = 'desktop_lyrics_visible';
  static const _kvLocked = 'desktop_lyrics_locked';
  static const _kvFontSize = 'desktop_lyrics_font_size';
  static const _kvPosX = 'desktop_lyrics_pos_x';
  static const _kvPosY = 'desktop_lyrics_pos_y';

  final PrismauraStorage _storage;
  final VoidCallback onPrev;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onNext;
  final VoidCallback onStateChanged;

  bool _initialized = false;
  bool _visible = false;
  bool _locked = false;
  double _fontSize = 28.0;
  double? _posX;
  double? _posY;

  String? _lastPrimary;
  String? _lastSecondary;
  bool? _lastIsPlaying;

  bool get isSupported => Platform.isWindows || Platform.isMacOS;
  bool get visible => _visible;
  bool get locked => _locked;
  double get fontSize => _fontSize;

  Future<void> init() async {
    if (_initialized || !isSupported) return;
    _initialized = true;

    _visible = _storage.getKv(_kvVisible) == 'true';
    _locked = _storage.getKv(_kvLocked) == 'true';
    _fontSize =
        (double.tryParse(_storage.getKv(_kvFontSize) ?? '') ?? 28.0)
            .clamp(18.0, 48.0);
    _posX = double.tryParse(_storage.getKv(_kvPosX) ?? '');
    _posY = double.tryParse(_storage.getKv(_kvPosY) ?? '');

    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onAction') return;
      final map = (call.arguments as Map?)?.cast<dynamic, dynamic>() ?? const {};
      final action = map['action']?.toString() ?? '';
      switch (action) {
        case 'prev':
          onPrev();
        case 'toggle_play':
          onTogglePlayPause();
        case 'next':
          onNext();
        case 'font_smaller':
          await setFontSize(_fontSize - 2);
        case 'font_larger':
          await setFontSize(_fontSize + 2);
        case 'lock':
          final nextLocked = map['locked'] == true;
          _locked = nextLocked;
          _storage.setKv(_kvLocked, '$_locked');
          onStateChanged();
        case 'close':
          _visible = false;
          _storage.setKv(_kvVisible, 'false');
          onStateChanged();
        case 'position':
          final x = (map['x'] as num?)?.toDouble();
          final y = (map['y'] as num?)?.toDouble();
          if (x != null && y != null && x.isFinite && y.isFinite) {
            _posX = x;
            _posY = y;
            _storage.setKv(_kvPosX, x.toStringAsFixed(0));
            _storage.setKv(_kvPosY, y.toStringAsFixed(0));
          }
      }
    });

    if (_visible) {
      await _showNative();
    }
  }

  Future<void> toggleVisible() async {
    if (!isSupported) return;
    if (_visible) {
      await hide();
    } else {
      await show();
    }
  }

  Future<void> show() async {
    if (!isSupported) return;
    _visible = true;
    _storage.setKv(_kvVisible, 'true');
    await _showNative();
    onStateChanged();
  }

  Future<void> hide() async {
    if (!isSupported) return;
    _visible = false;
    _storage.setKv(_kvVisible, 'false');
    try {
      await _channel.invokeMethod<void>('hide');
    } catch (e) {
      debugPrint('[PrismAura DesktopLyrics] hide error: $e');
    }
    onStateChanged();
  }

  Future<void> toggleLocked() async {
    await setLocked(!_locked);
  }

  Future<void> setLocked(bool locked) async {
    if (!isSupported) return;
    _locked = locked;
    _storage.setKv(_kvLocked, '$_locked');
    try {
      await _channel.invokeMethod<void>('setLocked', {'locked': _locked});
    } catch (e) {
      debugPrint('[PrismAura DesktopLyrics] setLocked error: $e');
    }
    onStateChanged();
  }

  Future<void> setFontSize(double size) async {
    if (!isSupported) return;
    _fontSize = size.clamp(18.0, 48.0);
    _storage.setKv(_kvFontSize, _fontSize.toStringAsFixed(1));
    try {
      await _channel.invokeMethod<void>('setFontSize', {'fontSize': _fontSize});
    } catch (e) {
      debugPrint('[PrismAura DesktopLyrics] setFontSize error: $e');
    }
    onStateChanged();
  }

  Future<void> _showNative() async {
    try {
      await _channel.invokeMethod<void>('show', {
        if (_posX != null) 'x': _posX,
        if (_posY != null) 'y': _posY,
        'fontSize': _fontSize,
        'locked': _locked,
        'twoLines': true,
      });
      // Push latest cached lyric right after showing.
      if (_lastPrimary != null) {
        await _channel.invokeMethod<void>('updateLyric', {
          'primary': _lastPrimary ?? '',
          'secondary': _lastSecondary ?? '',
          'isPlaying': _lastIsPlaying ?? false,
          'twoLines': true,
        });
      }
    } catch (e) {
      debugPrint('[PrismAura DesktopLyrics] show error: $e');
    }
  }

  /// Syncs the active lyric line from [PlaybackState] to the native overlay.
  /// Deduplicates identical frames so continuous playback does zero IPC work
  /// between lyric line transitions.
  void syncFromPlayback({
    required List<LyricLine> lyrics,
    required Duration position,
    required int lyricOffsetMs,
    required bool isPlaying,
    required MusicItem? currentTrack,
  }) {
    if (!isSupported) return;
    String primary;
    String secondary = '';

    if (currentTrack == null) {
      primary = 'PrismAura 桌面歌词';
      secondary = '';
    } else if (lyrics.isEmpty) {
      primary = currentTrack.title;
      secondary = currentTrack.artist;
    } else {
      final effectiveMs = position.inMilliseconds + lyricOffsetMs;
      final idx = lyricLineIndexAt(lyrics, effectiveMs);
      if (idx < 0) {
        primary = currentTrack.title;
        secondary = lyrics.first.text;
      } else {
        final cur = lyrics[idx];
        primary = cur.text.trim().isNotEmpty ? cur.text.trim() : currentTrack.title;
        final supporting = cur.supportingLines;
        if (supporting.isNotEmpty) {
          secondary = supporting.first;
        } else if (idx + 1 < lyrics.length) {
          secondary = lyrics[idx + 1].text.trim();
        }
      }
    }

    if (primary == _lastPrimary &&
        secondary == _lastSecondary &&
        isPlaying == _lastIsPlaying) {
      return;
    }
    _lastPrimary = primary;
    _lastSecondary = secondary;
    _lastIsPlaying = isPlaying;

    if (!_visible) return;
    unawaited(
      _channel.invokeMethod<void>('updateLyric', {
        'primary': primary,
        'secondary': secondary,
        'isPlaying': isPlaying,
        'twoLines': true,
      }).catchError((_) {}),
    );
  }

  Future<void> dispose() async {
    if (!_initialized) return;
    _initialized = false;
    try {
      await _channel.invokeMethod<void>('hide');
    } catch (_) {}
    _channel.setMethodCallHandler(null);
  }
}
