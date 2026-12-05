import 'dart:ui';

import 'package:flutter/cupertino.dart';

/// Same three themes and storage keys as the desktop app.
enum AuroraThemeId {
  daybreak('daybreak_light', '净白', Color(0xFFB6863E), Color(0xFF8C6220)),
  frosted('frosted_glass', '白色磨砂', Color(0xFFB6863E), Color(0xFF8C6220)),
  dark('pure_dark', '暗黑模式', Color(0xFFD4A96A), Color(0xFFE5C087));

  const AuroraThemeId(this.key, this.label, this.primary, this.secondary);
  final String key;
  final String label;
  final Color primary;
  final Color secondary;

  static AuroraThemeId fromKey(String? key) {
    for (final v in AuroraThemeId.values) {
      if (v.key == key) return v;
    }
    if (key == 'polar_cyan' || key == 'twilight_crimson') {
      return AuroraThemeId.frosted;
    }
    if (key == 'aurora_midnight') return AuroraThemeId.dark;
    return AuroraThemeId.daybreak;
  }
}

class PrismPalette {
  const PrismPalette({
    required this.isDark,
    required this.isFrosted,
    required this.bg,
    required this.sidebarBg,
    required this.dockBg,
    required this.surface,
    required this.surfaceHover,
    required this.dialogBg,
    required this.border,
    required this.borderHover,
    required this.accent,
    required this.accentSecondary,
    required this.progressTrack,
    required this.playBtnBg,
    required this.playBtnFg,
    required this.chipActiveBg,
    required this.chipActiveFg,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
  });

  final bool isDark;
  final bool isFrosted;
  final Color bg;
  final Color sidebarBg;
  final Color dockBg;
  final Color surface;
  final Color surfaceHover;
  final Color dialogBg;
  final Color border;
  final Color borderHover;
  final Color accent;
  final Color accentSecondary;
  final Color progressTrack;
  final Color playBtnBg;
  final Color playBtnFg;
  final Color chipActiveBg;
  final Color chipActiveFg;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;

  static PrismPalette of(BuildContext context) => PrismTheme.of(context);

  static PrismPalette forId(AuroraThemeId id) => switch (id) {
        AuroraThemeId.daybreak || AuroraThemeId.frosted => const PrismPalette(
            isDark: false,
            isFrosted: false,
            bg: Color(0xFFFFFFFF),
            sidebarBg: Color(0xFFFFFFFF),
            dockBg: Color(0xFFFFFFFF),
            surface: Color(0xFFF2F2F7),
            surfaceHover: Color(0xFFE5E5EA),
            dialogBg: Color(0xFFFFFFFF),
            border: Color(0x14000000),
            borderHover: Color(0x24000000),
            accent: Color(0xFFB6863E),
            accentSecondary: Color(0xFF8C6220),
            progressTrack: Color(0xFFB6863E),
            playBtnBg: Color(0x1AC69749),
            playBtnFg: Color(0xFF8C6220),
            chipActiveBg: Color(0x1AC69749),
            chipActiveFg: Color(0xFF8C6220),
            textPrimary: Color(0xFF1D1D1F),
            textSecondary: Color(0xFF55555A),
            textMuted: Color(0xFF8E8E93),
          ),
        AuroraThemeId.dark => const PrismPalette(
            isDark: true,
            isFrosted: false,
            bg: Color(0xFF121214),
            sidebarBg: Color(0xFF161619),
            dockBg: Color(0xFF161619),
            surface: Color(0xFF1D1D21),
            surfaceHover: Color(0xFF26262C),
            dialogBg: Color(0xFF1C1C20),
            border: Color(0x0FFFFFFF),
            borderHover: Color(0x1CFFFFFF),
            accent: Color(0xFFD4A96A),
            accentSecondary: Color(0xFFE5C087),
            progressTrack: Color(0xFFC89D5E),
            playBtnBg: Color(0x22D4A96A),
            playBtnFg: Color(0xFFE5C087),
            chipActiveBg: Color(0x22D4A96A),
            chipActiveFg: Color(0xFFE5C087),
            textPrimary: Color(0xFFF4F4F6),
            textSecondary: Color(0xFFA1A1A6),
            textMuted: Color(0xFF6E6E73),
          ),
      };

  CupertinoThemeData get cupertinoTheme => CupertinoThemeData(
        brightness: isDark ? Brightness.dark : Brightness.light,
        primaryColor: accent,
        scaffoldBackgroundColor: bg,
        barBackgroundColor: dockBg,
        textTheme: CupertinoTextThemeData(
          primaryColor: textPrimary,
          textStyle: TextStyle(color: textPrimary, fontSize: 14),
          navTitleTextStyle: TextStyle(
            color: textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
          navLargeTitleTextStyle: TextStyle(
            color: textPrimary,
            fontSize: 28,
            fontWeight: FontWeight.w700,
          ),
        ),
      );

  /// Glass tint. Opaque theme docks are opened up so the blur can sample content.
  Color get glassTint {
    if (dockBg.a < 0.92) return dockBg;
    return dockBg.withValues(alpha: isDark ? 0.72 : 0.78);
  }
}

class PrismTheme extends InheritedWidget {
  const PrismTheme({super.key, required this.palette, required super.child});

  final PrismPalette palette;

  static PrismPalette of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<PrismTheme>();
    return scope?.palette ?? PrismPalette.forId(AuroraThemeId.daybreak);
  }

  @override
  bool updateShouldNotify(PrismTheme oldWidget) => oldWidget.palette != palette;
}

class PrismChrome extends InheritedWidget {
  const PrismChrome({super.key, required this.bottom, required super.child});

  final double bottom;

  static double bottomOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<PrismChrome>()?.bottom ??
        0;
  }

  @override
  bool updateShouldNotify(PrismChrome oldWidget) => oldWidget.bottom != bottom;
}

class PrismBackdrop extends StatelessWidget {
  const PrismBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    if (!p.isFrosted) {
      return ColoredBox(
        color: p.bg,
        child: child,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        const RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFFE3E5E9),
                  Color(0xFFF2F3F5),
                  Color(0xFFDFE2E7),
                ],
              ),
            ),
            child: Stack(
              children: [
                Positioned(
                  top: -140,
                  left: -100,
                  child: _MistBlob(
                    size: 600,
                    color: Color(0xB8FFFFFF),
                  ),
                ),
                Positioned(
                  bottom: -160,
                  right: -100,
                  child: _MistBlob(
                    size: 620,
                    color: Color(0x8CC8CCD4),
                  ),
                ),
              ],
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _MistBlob extends StatelessWidget {
  const _MistBlob({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [color, const Color(0x00000000)],
        ),
      ),
    );
  }
}

/// Bottom chrome is always frosted. Page surfaces still follow [PrismPalette.isFrosted].
class PrismFrostGlass extends StatelessWidget {
  const PrismFrostGlass({
    super.key,
    required this.child,
    this.sigma = 28,
    this.showTopHairline = true,
  });

  final Widget child;
  final double sigma;
  final bool showTopHairline;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: p.glassTint,
            border: showTopHairline
                ? Border(top: BorderSide(color: p.border, width: 0.5))
                : null,
          ),
          child: child,
        ),
      ),
    );
  }
}
