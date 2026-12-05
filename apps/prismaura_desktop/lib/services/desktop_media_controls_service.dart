import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// Listens to native Win32 global hardware media keys (Play/Pause, Next, Prev,
/// Stop) registered in `windows/runner/flutter_window.cpp` via `RegisterHotKey`
/// and `WM_APPCOMMAND`. Zero external dependencies, works even when minimized
/// to tray or unfocused.
class DesktopMediaControlsService {
  DesktopMediaControlsService({
    required this.onPlay,
    required this.onPause,
    required this.onTogglePlayPause,
    required this.onNext,
    required this.onPrev,
  });

  static const MethodChannel _channel = MethodChannel('prismaura/media_keys');

  final VoidCallback onPlay;
  final VoidCallback onPause;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onNext;
  final VoidCallback onPrev;

  bool _listening = false;

  Future<void> init() async {
    if (!Platform.isWindows || _listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onMediaKey') return;
      final action = call.arguments?.toString();
      switch (action) {
        case 'play_pause':
          onTogglePlayPause();
        case 'play':
          onPlay();
        case 'pause':
        case 'stop':
          onPause();
        case 'next':
          onNext();
        case 'previous':
          onPrev();
      }
    });
  }

  void updatePlayback({
    required String? title,
    required String? artist,
    required String? album,
    required String? artwork,
    required bool isPlaying,
  }) {
    // No-op for pure Win32 hotkey channel (zero background overhead).
  }

  Future<void> dispose() async {
    if (!_listening) return;
    _listening = false;
    _channel.setMethodCallHandler(null);
  }
}
