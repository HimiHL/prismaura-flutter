import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_js_engine/prismaura_js_engine.dart';
import 'package:prismaura_player/prismaura_player.dart';
import 'package:prismaura_storage/prismaura_storage.dart';
import 'package:window_manager/window_manager.dart';

import 'state/app_providers.dart';
import 'theme/aurora_themes.dart';
import 'widgets/desktop_shell.dart';

class _PrismHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..userAgent =
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
  }
}

Future<void> main() async {
  HttpOverrides.global = _PrismHttpOverrides();
  WidgetsFlutterBinding.ensureInitialized();
  // Cap Flutter decoded image cache to 32 MiB / 120 covers for lean RAM footprint.
  PaintingBinding.instance.imageCache
    ..maximumSize = 120
    ..maximumSizeBytes = 32 * 1024 * 1024;
  PrismauraPlayerEngine.ensureInitialized();

  await windowManager.ensureInitialized();
  const windowOptions = WindowOptions(
    size: Size(1260, 820),
    minimumSize: Size(980, 660),
    center: true,
    title: 'PrismAura',
    titleBarStyle: TitleBarStyle.hidden,
  );
  await windowManager.waitUntilReadyToShow(windowOptions, () async {
    await windowManager.show();
    await windowManager.focus();
  });

  final storage = await PrismauraStorage.openPersistent();
  Map<String, dynamic>? persistedCookies;
  try {
    final raw = storage.getKv('plugin_cookies_v1');
    if (raw != null && raw.isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        persistedCookies = Map<String, dynamic>.from(decoded);
      }
    }
  } catch (_) {}
  final jsEngine = QuickJsPluginEngine(
    initialCookies: persistedCookies,
    onCookiesChanged: (cookies) {
      try {
        storage.setKv('plugin_cookies_v1', jsonEncode(cookies));
      } catch (_) {}
    },
  );
  // Pre-warm QuickJS + plugin-runtime.js in background Isolate without blocking first frame.
  unawaited(jsEngine.ensureInitialized());

  runApp(
    ProviderScope(
      overrides: [
        storageProvider.overrideWithValue(storage),
        jsEngineProvider.overrideWithValue(jsEngine),
      ],
      child: const PrismAuraDesktopApp(),
    ),
  );
}

class PrismAuraDesktopApp extends ConsumerWidget {
  const PrismAuraDesktopApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    return MaterialApp(
      title: 'PrismAura',
      debugShowCheckedModeBanner: false,
      theme: AuroraThemes.build(settings.themeId),
      // Workaround for Flutter Windows 3.47 accessibility_bridge.cc ui::AXTree
      // corruption & 0xc0000005 crash in flutter_windows.dll.
      builder: (context, child) => Platform.isWindows
          ? ExcludeSemantics(child: child ?? const SizedBox.shrink())
          : (child ?? const SizedBox.shrink()),
      home: const DesktopShell(),
    );
  }
}
