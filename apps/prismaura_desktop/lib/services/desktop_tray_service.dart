import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Manages the native Windows/macOS system tray icon, context menu, and
/// close-to-tray window lifecycle.
class DesktopTrayService with WindowListener {
  DesktopTrayService({
    required this.shouldCloseToTray,
    required this.onTogglePlayPause,
    required this.onPrev,
    required this.onNext,
    required this.onBeforeQuit,
    this.onToggleDesktopLyrics,
    this.onToggleDesktopLyricsLock,
  });

  final bool Function() shouldCloseToTray;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final Future<void> Function() onBeforeQuit;
  final VoidCallback? onToggleDesktopLyrics;
  final VoidCallback? onToggleDesktopLyricsLock;

  TrayIcon? _trayIcon;
  Image? _icon;
  Menu? _menu;
  MenuItem? _nowPlayingItem;
  MenuItem? _playPauseItem;
  MenuItem? _lyricsVisibleItem;
  MenuItem? _lyricsLockItem;
  final List<MenuItem> _managedItems = [];

  bool _initialized = false;
  bool _quitting = false;
  String? _lastTrackSummary;
  bool? _lastPlaying;
  bool? _lastLyricsVisible;
  bool? _lastLyricsLocked;

  Future<void> init() async {
    if (_initialized) return;
    if (!(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) return;
    _initialized = true;

    windowManager.addListener(this);
    await windowManager.setPreventClose(true);

    try {
      if (!TrayManager.instance.isSupported()) {
        debugPrint('[PrismAura Tray] System tray is not supported on this platform.');
        return;
      }

      final trayIcon = TrayIcon.create();
      if (trayIcon == null) {
        debugPrint('[PrismAura Tray] Failed to create native TrayIcon.');
        return;
      }
      _trayIcon = trayIcon;

      final iconPath = Platform.isWindows
          ? 'assets/tray/app_icon.ico'
          : (Platform.isMacOS
              ? 'assets/tray/macos_tray_icon.png'
              : 'assets/tray/app_icon.png');
      Image? img = ImageAsset.fromAsset(iconPath);
      if (img == null) {
        try {
          final byteData = await rootBundle.load(iconPath);
          final b64 = base64Encode(byteData.buffer.asUint8List());
          final mime = iconPath.endsWith('.ico') ? 'image/x-icon' : 'image/png';
          img = Image.fromBase64('data:$mime;base64,$b64');
        } catch (e) {
          debugPrint('[PrismAura Tray] rootBundle icon fallback failed: $e');
        }
      }
      if (img != null) {
        _icon = img;
        trayIcon.icon = img;
      } else {
        debugPrint('[PrismAura Tray] Unable to load tray icon: $iconPath');
      }
      trayIcon.setTooltip('PrismAura');

      final menu = Menu.create();
      if (menu != null) {
        _menu = menu;

        _nowPlayingItem = _addItem(menu, 'PrismAura · 未在播放', enabled: false);
        menu.addSeparator();

        _playPauseItem = _addItem(menu, '播放', onClick: onTogglePlayPause);
        _addItem(menu, '上一首', onClick: onPrev);
        _addItem(menu, '下一首', onClick: onNext);
        if (onToggleDesktopLyrics != null) {
          menu.addSeparator();
          _lyricsVisibleItem = _addItem(
            menu,
            '显示桌面歌词',
            onClick: onToggleDesktopLyrics,
          );
          if (onToggleDesktopLyricsLock != null) {
            _lyricsLockItem = _addItem(
              menu,
              '锁定桌面歌词',
              onClick: onToggleDesktopLyricsLock,
            );
          }
        }
        menu.addSeparator();

        _addItem(
          menu,
          '显示 / 隐藏主窗口',
          onClick: () => unawaited(toggleWindowVisibility()),
        );
        _addItem(
          menu,
          '退出 PrismAura',
          onClick: () => unawaited(quit()),
        );

        trayIcon.setContextMenu(menu);
        // Left-click restores/shows the main window; right-click opens the tray menu.
        trayIcon.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
      }

      trayIcon.addListener((event) {
        if (event is TrayIconClickedEvent ||
            event is TrayIconDoubleClickedEvent) {
          unawaited(showWindow());
        }
      });

      trayIcon.setVisible(true);
    } catch (e) {
      debugPrint('[PrismAura Tray] init error: $e');
    }
  }

  MenuItem? _addItem(
    Menu menu,
    String label, {
    bool enabled = true,
    VoidCallback? onClick,
  }) {
    final item = MenuItem.createWithLabelAndType(label, MenuItemType.normal);
    if (item == null) return null;
    item.isEnabled = enabled;
    if (onClick != null) {
      item.addListener((event) {
        if (event is MenuItemClickedEvent) {
          onClick();
        }
      });
    }
    menu.addItem(item);
    _managedItems.add(item);
    return item;
  }

  void updatePlayback({
    required String? trackTitle,
    required String? artist,
    required bool isPlaying,
  }) {
    final hasTrack = trackTitle != null && trackTitle.trim().isNotEmpty;
    final summary = hasTrack
        ? (artist != null && artist.trim().isNotEmpty
            ? '${trackTitle.trim()} - ${artist.trim()}'
            : trackTitle.trim())
        : 'PrismAura · 未在播放';

    final truncated =
        summary.length > 48 ? '${summary.substring(0, 47)}…' : summary;

    if (_lastTrackSummary != truncated) {
      _lastTrackSummary = truncated;
      _nowPlayingItem?.label = truncated;
      _trayIcon?.setTooltip(hasTrack ? 'PrismAura - $truncated' : 'PrismAura');
    }

    if (_lastPlaying != isPlaying) {
      _lastPlaying = isPlaying;
      _playPauseItem?.label = isPlaying ? '暂停' : '播放';
    }
  }

  void updateDesktopLyrics({
    required bool visible,
    required bool locked,
  }) {
    if (_lastLyricsVisible != visible) {
      _lastLyricsVisible = visible;
      _lyricsVisibleItem?.label = visible ? '隐藏桌面歌词' : '显示桌面歌词';
    }
    if (_lastLyricsLocked != locked) {
      _lastLyricsLocked = locked;
      _lyricsLockItem?.label = locked ? '解锁桌面歌词' : '锁定桌面歌词';
    }
  }

  Future<void> showWindow() async {
    final minimized = await windowManager.isMinimized();
    if (minimized) {
      await windowManager.restore();
    }
    await windowManager.show();
    await windowManager.focus();
  }

  Future<void> toggleWindowVisibility() async {
    final visible = await windowManager.isVisible();
    final minimized = await windowManager.isMinimized();
    if (visible && !minimized) {
      await windowManager.hide();
    } else {
      await showWindow();
    }
  }

  @override
  void onWindowClose() {
    if (_quitting) return;
    if (shouldCloseToTray()) {
      unawaited(_hideToTray());
    } else {
      unawaited(quit());
    }
  }

  Future<void> _hideToTray() async {
    if (Platform.isMacOS) {
      try {
        if (await windowManager.isFullScreen()) {
          await windowManager.setFullScreen(false);
        }
      } catch (_) {}
    }
    await windowManager.hide();
  }

  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    try {
      await onBeforeQuit();
    } catch (_) {}
    disposeTray();
    try {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    } catch (_) {}
    exit(0);
  }

  void disposeTray() {
    if (!_initialized) return;
    _initialized = false;
    windowManager.removeListener(this);
    try {
      _trayIcon?.setVisible(false);
      _trayIcon?.dispose();
    } catch (_) {}
    _trayIcon = null;
    try {
      _menu?.dispose();
    } catch (_) {}
    _menu = null;
    for (final item in _managedItems) {
      try {
        item.dispose();
      } catch (_) {}
    }
    _managedItems.clear();
    _nowPlayingItem = null;
    _playPauseItem = null;
    _lyricsVisibleItem = null;
    _lyricsLockItem = null;
    try {
      _icon?.dispose();
    } catch (_) {}
    _icon = null;
  }
}
