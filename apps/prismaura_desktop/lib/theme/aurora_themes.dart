import 'dart:io';

import 'package:flutter/material.dart';

/// Three strictly cohesive, Apple-inspired desktop themes (zero garish gradients):
/// - [daybreak]: Pure crisp `#FFFFFF` white with Apple blue accent & charcoal active chips
/// - [frosted]: Apple macOS-style Light Frosted White Glass over a bright soft pastel mist
/// - [dark]: Pure neutral obsidian dark mode with Apple dark blue accent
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

/// Custom design tokens for PrismAura Desktop.
class PrismPalette extends ThemeExtension<PrismPalette> {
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

  static PrismPalette of(BuildContext context) =>
      Theme.of(context).extension<PrismPalette>() ??
      forId(AuroraThemeId.daybreak);

  static PrismPalette forId(AuroraThemeId id) => switch (id) {
        // Pure crisp white — airy two-tone neutral hierarchy + soft champagne brand accent
        AuroraThemeId.daybreak => const PrismPalette(
            isDark: false,
            isFrosted: false,
            bg: Color(0xFFFFFFFF),
            sidebarBg: Color(0xFFFAFAFB),
            dockBg: Color(0xFFFCFCFD),
            surface: Color(0xFFF5F5F7),
            surfaceHover: Color(0xFFECECEF),
            dialogBg: Color(0xFFFFFFFF),
            border: Color(0x0F000000),
            borderHover: Color(0x1C000000),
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
        // Airy neutral silver-white frosted glass + soft champagne brand accent
        AuroraThemeId.frosted => const PrismPalette(
            isDark: false,
            isFrosted: true,
            bg: Color(0xFFF1F2F5),
            sidebarBg: Color(0x88FFFFFF),
            dockBg: Color(0xA6FFFFFF),
            surface: Color(0xB8FFFFFF),
            surfaceHover: Color(0xE6FFFFFF),
            dialogBg: Color(0xF5F8F9FB),
            border: Color(0x0E000000),
            borderHover: Color(0x1A000000),
            accent: Color(0xFFB6863E),
            accentSecondary: Color(0xFF8C6220),
            progressTrack: Color(0xFFB6863E),
            playBtnBg: Color(0x1EC69749),
            playBtnFg: Color(0xFF8C6220),
            chipActiveBg: Color(0x1EC69749),
            chipActiveFg: Color(0xFF8C6220),
            textPrimary: Color(0xFF1D1D1F),
            textSecondary: Color(0xFF4E4E53),
            textMuted: Color(0xFF86868B),
          ),
        // Unified deep obsidian dark mode — warm champagne gold accent (zero harsh white blocks)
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

  @override
  PrismPalette copyWith() => this;

  @override
  PrismPalette lerp(ThemeExtension<PrismPalette>? other, double t) =>
      other is PrismPalette ? (t < 0.5 ? this : other) : this;
}

class AuroraThemes {
  static const String _primaryFont = 'Noto Sans SC';
  static const List<String> _fontFallback = [
    'Source Han Sans SC',
    'Noto Sans CJK SC',
    'PingFang SC',
    'Microsoft YaHei UI',
  ];

  static ThemeData build(AuroraThemeId id) {
    final p = PrismPalette.forId(id);

    final isMac = Platform.isMacOS;

    return ThemeData(
      useMaterial3: true,
      brightness: p.isDark ? Brightness.dark : Brightness.light,
      fontFamily: isMac ? null : _primaryFont,
      fontFamilyFallback:
          isMac ? const ['PingFang SC', 'Hiragino Sans GB'] : _fontFallback,
      scaffoldBackgroundColor: p.bg,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      colorScheme: ColorScheme(
        brightness: p.isDark ? Brightness.dark : Brightness.light,
        primary: p.accent,
        onPrimary: Colors.white,
        secondary: p.accentSecondary,
        onSecondary: Colors.white,
        error: const Color(0xFFFF3B30),
        onError: Colors.white,
        surface: p.dialogBg,
        onSurface: p.textPrimary,
      ),
      textTheme: TextTheme(
        bodyLarge: TextStyle(color: p.textPrimary, fontSize: 14),
        bodyMedium: TextStyle(color: p.textPrimary, fontSize: 13.5),
        bodySmall: TextStyle(color: p.textSecondary, fontSize: 12),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.dialogBg,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: p.isDark
                ? Colors.white.withValues(alpha: 0.12)
                : Colors.black.withValues(alpha: 0.08),
          ),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: p.dialogBg,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: p.isDark
                ? Colors.white.withValues(alpha: 0.12)
                : Colors.black.withValues(alpha: 0.08),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.isDark ? const Color(0xFF26262E) : const Color(0xFF1D1D1F),
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      dividerTheme: DividerThemeData(
        color: p.isDark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.black.withValues(alpha: 0.07),
        thickness: 1,
        space: 1,
      ),
      extensions: [p],
    );
  }
}
