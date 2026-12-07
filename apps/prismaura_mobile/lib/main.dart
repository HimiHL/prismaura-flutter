import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prismaura_js_engine/prismaura_js_engine.dart';
import 'package:prismaura_player/prismaura_player.dart';
import 'package:prismaura_storage/prismaura_storage.dart';

import 'shell/mobile_shell.dart';
import 'state/app_providers.dart';
import 'theme/aurora_themes.dart';
import 'widgets/prism_splash_overlay.dart';
import 'widgets/prism_ui.dart';

class _PrismHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..userAgent =
          'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148';
  }
}

Future<void> main() async {
  HttpOverrides.global = _PrismHttpOverrides();
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache
    ..maximumSize = kImageCacheEntries
    ..maximumSizeBytes = kImageCacheBytes;
  PrismauraPlayerEngine.ensureInitialized();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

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
  unawaited(jsEngine.ensureInitialized());

  runApp(
    ProviderScope(
      overrides: [
        storageProvider.overrideWithValue(storage),
        jsEngineProvider.overrideWithValue(jsEngine),
      ],
      child: const PrismAuraMobileApp(),
    ),
  );
}

class PrismAuraMobileApp extends ConsumerWidget {
  const PrismAuraMobileApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final palette = PrismPalette.forId(settings.themeId);
    return PrismTheme(
      palette: palette,
      child: CupertinoApp(
        title: 'PrismAura',
        debugShowCheckedModeBanner: false,
        theme: palette.cupertinoTheme,
        builder: (context, child) {
          final overlay = SystemUiOverlayStyle(
            statusBarColor: const Color(0x00000000),
            statusBarIconBrightness:
                palette.isDark ? Brightness.light : Brightness.dark,
            statusBarBrightness:
                palette.isDark ? Brightness.dark : Brightness.light,
            systemNavigationBarColor: const Color(0x00000000),
            systemNavigationBarDividerColor: const Color(0x00000000),
            systemNavigationBarIconBrightness:
                palette.isDark ? Brightness.light : Brightness.dark,
            systemNavigationBarContrastEnforced: false,
          );
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: overlay,
            child: NotificationListener<UserScrollNotification>(
              onNotification: (n) {
                if (n.direction != ScrollDirection.idle) {
                  FocusManager.instance.primaryFocus?.unfocus();
                }
                return false;
              },
              child: ColoredBox(
                color: palette.bg,
                child: child ?? const SizedBox.shrink(),
              ),
            ),
          );
        },
        home: const PrismSplashOverlay(child: MobileShell()),
      ),
    );
  }
}
