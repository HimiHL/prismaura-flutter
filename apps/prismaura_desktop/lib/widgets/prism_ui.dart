import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:window_manager/window_manager.dart';

import '../theme/aurora_themes.dart';
import 'artwork_image.dart';

/// Atmospheric canvas behind the app.
/// - `daybreak` / `dark`: pure clean solid background.
/// - `frosted`: strictly neutral silver-mist monochrome gradient (zero blue/pink blobs)
///   so translucent white frosted glass chrome has crisp architectural depth.
class PrismBackdrop extends StatelessWidget {
  const PrismBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    if (!p.isFrosted) {
      return ColoredBox(color: p.bg, child: child);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: DecoratedBox(
            decoration: const BoxDecoration(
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
                  child: Container(
                    width: 600,
                    height: 600,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          Colors.white.withValues(alpha: 0.72),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: -160,
                  right: -100,
                  child: Container(
                    width: 620,
                    height: 620,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          const Color(0xFFC8CCD4).withValues(alpha: 0.55),
                          Colors.transparent,
                        ],
                      ),
                    ),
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

/// Applies real frosted glass blur ONLY when `PrismPalette.isFrosted` is true.
class PrismFrostLayer extends StatelessWidget {
  const PrismFrostLayer({
    super.key,
    required this.child,
    this.sigma = 24,
  });

  final Widget child;
  final double sigma;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    if (!p.isFrosted) return child;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: child,
      ),
    );
  }
}

/// Custom frameless desktop title bar (draggable + crisp native-feel window buttons).
class PrismWindowTitleBar extends StatefulWidget {
  const PrismWindowTitleBar({
    super.key,
    this.leading,
    this.trailing,
    this.reserveMacTrafficLights = true,
  });

  final Widget? leading;
  final Widget? trailing;
  final bool reserveMacTrafficLights;

  @override
  State<PrismWindowTitleBar> createState() => _PrismWindowTitleBarState();
}

class _PrismWindowTitleBarState extends State<PrismWindowTitleBar> {
  bool _maximized = false;

  Future<void> _toggleMaximize() async {
    final isMax = await windowManager.isMaximized();
    if (isMax) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
    if (mounted) setState(() => _maximized = !isMax);
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return SizedBox(
      height: 46,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (Platform.isMacOS &&
              widget.reserveMacTrafficLights &&
              widget.leading != null)
            const SizedBox(width: 72),
          if (widget.leading != null) widget.leading!,
          Expanded(
            child: DragToMoveArea(
              child: GestureDetector(
                onDoubleTap: _toggleMaximize,
                child: Container(color: Colors.transparent),
              ),
            ),
          ),
          if (widget.trailing != null) widget.trailing!,
          if (Platform.isWindows || Platform.isLinux) ...[
            _WinBtn(
              icon: Icons.remove_rounded,
              onTap: () => windowManager.minimize(),
              color: p.textSecondary,
              hoverBg: p.surfaceHover,
            ),
            _WinBtn(
              icon: _maximized
                  ? Icons.filter_none_rounded
                  : Icons.crop_square_rounded,
              iconSize: 13,
              onTap: _toggleMaximize,
              color: p.textSecondary,
              hoverBg: p.surfaceHover,
            ),
            _WinBtn(
              icon: Icons.close_rounded,
              onTap: () => windowManager.close(),
              color: p.textSecondary,
              hoverBg: const Color(0xFFE11D48),
              hoverIconColor: Colors.white,
            ),
          ],
        ],
      ),
    );
  }
}

class _WinBtn extends StatefulWidget {
  const _WinBtn({
    required this.icon,
    required this.onTap,
    required this.color,
    required this.hoverBg,
    this.hoverIconColor,
    this.iconSize = 15,
  });

  final IconData icon;
  final VoidCallback onTap;
  final Color color;
  final Color hoverBg;
  final Color? hoverIconColor;
  final double iconSize;

  @override
  State<_WinBtn> createState() => _WinBtnState();
}

class _WinBtnState extends State<_WinBtn> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          width: 46,
          height: 46,
          color: _hover ? widget.hoverBg : Colors.transparent,
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: widget.iconSize,
            color: _hover ? (widget.hoverIconColor ?? widget.color) : widget.color,
          ),
        ),
      ),
    );
  }
}

/// Sleek desktop action button (gradient primary or translucent glass outline).
class PrismButton extends StatefulWidget {
  const PrismButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = false,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool primary;
  final bool compact;

  @override
  State<PrismButton> createState() => _PrismButtonState();
}

class _PrismButtonState extends State<PrismButton> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final disabled = widget.onPressed == null;
    final hPad = widget.compact ? 12.0 : 16.0;
    final vPad = widget.compact ? 7.0 : 9.0;

    return MouseRegion(
      cursor: disabled ? SystemMouseCursors.basic : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: disabled ? null : (_) => setState(() => _pressed = true),
        onTapUp: disabled ? null : (_) => setState(() => _pressed = false),
        onTapCancel: disabled ? null : () => setState(() => _pressed = false),
        onTap: widget.onPressed,
        child: AnimatedScale(
          scale: _pressed ? 0.96 : 1.0,
          duration: const Duration(milliseconds: 95),
          curve: Curves.easeOutCubic,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 120),
            opacity: disabled ? 0.45 : (_hover ? 0.92 : 1.0),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(9),
                color: widget.primary
                    ? p.accent
                    : (_hover ? p.surfaceHover : p.surface),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.icon != null) ...[
                    Icon(
                      widget.icon,
                      size: widget.compact ? 15 : 16,
                      color: widget.primary
                          ? (p.isDark ? const Color(0xFF141416) : Colors.white)
                          : p.textPrimary,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: widget.compact ? 12.5 : 13,
                      fontWeight: FontWeight.w600,
                      color: widget.primary
                          ? (p.isDark ? const Color(0xFF141416) : Colors.white)
                          : p.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Sleek macOS-style borderless segmented control with physics-driven sliding
/// pill indicator and subtle spring wobble on arrival.
class PrismPillTabs extends StatefulWidget {
  const PrismPillTabs({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.onChanged,
  });

  final List<String> tabs;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  State<PrismPillTabs> createState() => _PrismPillTabsState();
}

class _PrismPillTabsState extends State<PrismPillTabs>
    with SingleTickerProviderStateMixin {
  static const _spring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 29.5,
  );

  late final AnimationController _ctrl = AnimationController.unbounded(
    vsync: this,
    value: 1.0,
  );

  final GlobalKey _rowKey = GlobalKey();
  List<GlobalKey> _itemKeys = [];

  double _fromLeft = 0;
  double _fromWidth = 0;
  double _toLeft = 0;
  double _toWidth = 0;
  bool _measured = false;

  @override
  void initState() {
    super.initState();
    _syncKeys();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureAndMove(animate: false));
  }

  @override
  void didUpdateWidget(covariant PrismPillTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    final lengthChanged = oldWidget.tabs.length != widget.tabs.length;
    if (lengthChanged) {
      _syncKeys();
    }
    final labelsChanged = !lengthChanged &&
        List.generate(widget.tabs.length, (i) => widget.tabs[i] != oldWidget.tabs[i])
            .any((changed) => changed);
    final indexChanged = oldWidget.selectedIndex != widget.selectedIndex;

    if (indexChanged || lengthChanged || labelsChanged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _measureAndMove(animate: indexChanged && _measured);
      });
    }
  }

  void _syncKeys() {
    _itemKeys = List.generate(widget.tabs.length, (_) => GlobalKey());
  }

  void _measureAndMove({required bool animate}) {
    if (!mounted || widget.tabs.isEmpty) return;
    final idx = widget.selectedIndex.clamp(0, widget.tabs.length - 1);
    final rowBox = _rowKey.currentContext?.findRenderObject() as RenderBox?;
    final itemBox =
        _itemKeys[idx].currentContext?.findRenderObject() as RenderBox?;
    if (rowBox == null || itemBox == null || !rowBox.hasSize || !itemBox.hasSize) {
      return;
    }

    final offset = itemBox.localToGlobal(Offset.zero, ancestor: rowBox);
    final targetLeft = offset.dx;
    final targetWidth = itemBox.size.width;

    if (!animate || !_measured) {
      _ctrl.stop();
      setState(() {
        _fromLeft = targetLeft;
        _fromWidth = targetWidth;
        _toLeft = targetLeft;
        _toWidth = targetWidth;
        _measured = true;
      });
      _ctrl.value = 1.0;
      return;
    }

    final currentT = _ctrl.value;
    final currentLeft = _fromLeft + (_toLeft - _fromLeft) * currentT;
    final currentWidth = _fromWidth + (_toWidth - _fromWidth) * currentT;

    _fromLeft = currentLeft;
    _fromWidth = currentWidth;
    _toLeft = targetLeft;
    _toWidth = targetWidth;

    _ctrl.animateWith(SpringSimulation(_spring, 0.0, 1.0, 0.0));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final trackColor = p.isDark
        ? Colors.white.withValues(alpha: 0.06)
        : (p.isFrosted
            ? Colors.black.withValues(alpha: 0.055)
            : const Color(0xFFF2F2F4));
    final activeBg = p.isDark ? const Color(0xFF2B2B32) : Colors.white;

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (_measured)
            AnimatedBuilder(
              animation: _ctrl,
              builder: (context, child) {
                final t = _ctrl.value;
                final left = _fromLeft + (_toLeft - _fromLeft) * t;
                final width = (_fromWidth + (_toWidth - _fromWidth) * t)
                    .clamp(16.0, double.infinity);
                // Subtle horizontal kinetic stretch while gliding (zero vertical overflow)
                final stretchX =
                    1.0 + (_ctrl.velocity.abs() * 0.0025).clamp(0.0, 0.015);
                return Positioned(
                  left: left,
                  top: 0,
                  bottom: 0,
                  width: width,
                  child: Transform.scale(
                    scaleX: stretchX,
                    scaleY: 1.0,
                    child: child,
                  ),
                );
              },
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(7.5),
                  color: activeBg,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: p.isDark ? 0.28 : 0.07,
                      ),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
              ),
            ),
          Row(
            key: _rowKey,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < widget.tabs.length; i++)
                _PillTabItem(
                  key: _itemKeys[i],
                  label: widget.tabs[i],
                  selected: i == widget.selectedIndex,
                  onTap: () => widget.onChanged(i),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PillTabItem extends StatefulWidget {
  const _PillTabItem({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_PillTabItem> createState() => _PillTabItemState();
}

class _PillTabItemState extends State<_PillTabItem> {
  bool _hover = false;

  @override
  void didUpdateWidget(covariant _PillTabItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected ||
        oldWidget.label != widget.label) {
      _hover = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);

    return MouseRegion(
      cursor: widget.selected
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      onEnter: (_) {
        if (!widget.selected && !_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (_hover) setState(() => _hover = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.selected ? null : widget.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 140),
            style: TextStyle(
              fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: widget.selected
                  ? p.textPrimary
                  : (_hover ? p.textPrimary : p.textSecondary),
            ),
            child: Text(widget.label),
          ),
        ),
      ),
    );
  }
}

/// Maps raw plugin platform codes to concise, consistent Chinese display labels.
String friendlySourceLabel(String raw) => PluginMeta.friendlySourceLabel(raw);

/// Airy borderless tag/source pill (Apple Music / macOS Sonoma style):
/// - Selected: soft brand-tinted fill + rich accent text (no heavy black block)
/// - Idle: whisper-light borderless surface
/// - Hover: clean tonal lift
class PrismTagPill extends StatefulWidget {
  const PrismTagPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.dotColor,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? dotColor;

  @override
  State<PrismTagPill> createState() => _PrismTagPillState();
}

class _PrismTagPillState extends State<PrismTagPill> {
  bool _hover = false;
  bool _pressed = false;

  @override
  void didUpdateWidget(covariant PrismTagPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.label != widget.label) {
      _hover = false;
      _pressed = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final idleBg = p.isFrosted
        ? Colors.white.withValues(alpha: 0.62)
        : (p.isDark
            ? Colors.white.withValues(alpha: 0.05)
            : const Color(0xFFF3F3F5));
    final hoverBg = p.isFrosted
        ? Colors.white.withValues(alpha: 0.92)
        : (p.isDark
            ? Colors.white.withValues(alpha: 0.11)
            : const Color(0xFFE9E9EC));

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.95 : 1.0,
          duration: const Duration(milliseconds: 90),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            curve: Curves.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color:
                  widget.selected ? p.chipActiveBg : (_hover ? hoverBg : idleBg),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.dotColor != null) ...[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: widget.selected ? p.chipActiveFg : widget.dotColor,
                    ),
                  ),
                  const SizedBox(width: 7),
                ],
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight:
                        widget.selected ? FontWeight.w600 : FontWeight.w500,
                    color: widget.selected
                        ? p.chipActiveFg
                        : (_hover ? p.textPrimary : p.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Light tonal container (borderless by default to avoid nested-box clutter).
class PrismSurface extends StatelessWidget {
  const PrismSurface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.radius = 14,
    this.bordered = false,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final double radius;
  final bool bordered;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return Container(
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(radius),
        border: bordered ? Border.all(color: p.border) : null,
      ),
      child: child,
    );
  }
}

/// Sleek desktop input box (replaces chunky Material TextField).
class PrismTextField extends StatelessWidget {
  const PrismTextField({
    super.key,
    required this.controller,
    this.hintText,
    this.prefixIcon,
    this.obscureText = false,
    this.onSubmitted,
    this.onClear,
  });

  final TextEditingController controller;
  final String? hintText;
  final IconData? prefixIcon;
  final bool obscureText;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return Container(
      height: 40,
      padding: EdgeInsets.only(
        left: prefixIcon != null ? 13 : 14,
        right: onClear != null ? 6 : 14,
      ),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (prefixIcon != null) ...[
            Icon(prefixIcon, size: 17, color: p.textMuted),
            const SizedBox(width: 9),
          ],
          Expanded(
            child: Center(
              child: Transform.translate(
                // Measured pixel diff on Windows Noto Sans SC: text center is +5.0px below box/icon center.
                offset: Offset(0, Platform.isWindows ? -5.0 : 0.0),
                child: TextField(
                  controller: controller,
                  obscureText: obscureText,
                  onSubmitted: onSubmitted,
                  maxLines: 1,
                  textAlignVertical: TextAlignVertical.center,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: p.textPrimary,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                    border: InputBorder.none,
                    hintText: hintText,
                    hintStyle: TextStyle(
                      fontSize: 13.5,
                      color: p.textMuted,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (onClear != null)
            SizedBox(
              width: 28,
              height: 28,
              child: IconButton(
                padding: EdgeInsets.zero,
                iconSize: 15,
                style: IconButton.styleFrom(
                  minimumSize: const Size(28, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: Icon(Icons.close_rounded, color: p.textMuted),
                onPressed: onClear,
              ),
            ),
        ],
      ),
    );
  }
}

/// Cover art card with smooth hover lift & independent bottom-right play button.
class PrismMediaCard extends StatefulWidget {
  const PrismMediaCard({
    super.key,
    required this.title,
    this.subtitle,
    required this.artwork,
    required this.onTap,
    this.onPlayTap,
    this.circular = false,
  });

  final String title;
  final String? subtitle;
  final String? artwork;
  final VoidCallback onTap;
  final FutureOr<void> Function()? onPlayTap;
  final bool circular;

  @override
  State<PrismMediaCard> createState() => _PrismMediaCardState();
}

class _PrismMediaCardState extends State<PrismMediaCard>
    with SingleTickerProviderStateMixin {
  bool _hover = false;
  bool _playHover = false;
  bool _playPressed = false;
  bool _playLoading = false;
  late final AnimationController _rippleCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 440),
  );

  @override
  void dispose() {
    _rippleCtrl.dispose();
    super.dispose();
  }

  Future<void> _handlePlayTap() async {
    if (_playLoading) return;
    HapticFeedback.lightImpact();
    _rippleCtrl.forward(from: 0);
    final cb = widget.onPlayTap;
    if (cb == null) {
      widget.onTap();
      return;
    }
    final result = cb();
    if (result is Future) {
      if (mounted) setState(() => _playLoading = true);
      try {
        await result;
      } finally {
        if (mounted) setState(() => _playLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _playHover = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Column(
          crossAxisAlignment: widget.circular
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                transform: Matrix4.translationValues(0, _hover ? -3 : 0, 0),
                decoration: BoxDecoration(
                  borderRadius:
                      BorderRadius.circular(widget.circular ? 999 : 12),
                  boxShadow: _hover
                      ? [
                          BoxShadow(
                            color: p.accent.withValues(alpha: 0.22),
                            blurRadius: 20,
                            offset: const Offset(0, 8),
                          ),
                        ]
                      : null,
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ArtworkImage(
                      url: widget.artwork,
                      size: 200,
                      radius: widget.circular ? 999 : 12,
                    ),
                    AnimatedOpacity(
                      duration: const Duration(milliseconds: 150),
                      opacity: (_hover || _playLoading) ? 1 : 0,
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius:
                              BorderRadius.circular(widget.circular ? 999 : 12),
                          color: Colors.black.withValues(alpha: 0.28),
                        ),
                        alignment: Alignment.bottomRight,
                        padding: const EdgeInsets.all(10),
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          onEnter: (_) => setState(() => _playHover = true),
                          onExit: (_) => setState(() => _playHover = false),
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapDown: (_) =>
                                setState(() => _playPressed = true),
                            onTapUp: (_) =>
                                setState(() => _playPressed = false),
                            onTapCancel: () =>
                                setState(() => _playPressed = false),
                            onTap: _handlePlayTap,
                            child: SizedBox(
                              width: 38,
                              height: 38,
                              child: Stack(
                                alignment: Alignment.center,
                                clipBehavior: Clip.none,
                                children: [
                                  AnimatedBuilder(
                                    animation: _rippleCtrl,
                                    builder: (context, _) {
                                      final t = _rippleCtrl.value;
                                      if (t <= 0 || t >= 1) {
                                        return const SizedBox.shrink();
                                      }
                                      final eased =
                                          Curves.easeOutCubic.transform(t);
                                      return Transform.scale(
                                        scale: 1.0 + eased * 0.65,
                                        child: Container(
                                          width: 38,
                                          height: 38,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: p.accent.withValues(
                                                alpha: (1 - eased) * 0.8,
                                              ),
                                              width: 2.2,
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                  AnimatedScale(
                                    duration: const Duration(milliseconds: 140),
                                    curve: Curves.easeOutBack,
                                    scale: _playPressed
                                        ? 0.86
                                        : (_playHover ? 1.12 : 1.0),
                                    child: Container(
                                      width: 38,
                                      height: 38,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: p.accent,
                                        boxShadow: [
                                          BoxShadow(
                                            color: Colors.black
                                                .withValues(alpha: 0.25),
                                            blurRadius: 10,
                                          ),
                                        ],
                                      ),
                                      child: AnimatedSwitcher(
                                        duration:
                                            const Duration(milliseconds: 150),
                                        child: _playLoading
                                            ? SizedBox(
                                                key: const ValueKey('loading'),
                                                width: 16,
                                                height: 16,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                  color: p.isDark
                                                      ? const Color(0xFF141416)
                                                      : Colors.white,
                                                ),
                                              )
                                            : Icon(
                                                Icons.play_arrow_rounded,
                                                key: const ValueKey('play'),
                                                color: p.isDark
                                                    ? const Color(0xFF141416)
                                                    : Colors.white,
                                                size: 22,
                                              ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              widget.title,
              maxLines: (widget.subtitle != null && widget.subtitle!.isNotEmpty)
                  ? 1
                  : 2,
              overflow: TextOverflow.ellipsis,
              textAlign: widget.circular ? TextAlign.center : TextAlign.start,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.25,
                color: p.textPrimary,
              ),
            ),
            if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                widget.subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.2,
                  color: p.textMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Smooth pulsing shimmer skeleton block matching [PrismPalette].
class PrismShimmer extends StatefulWidget {
  const PrismShimmer({super.key, required this.child});

  final Widget child;

  @override
  State<PrismShimmer> createState() => _PrismShimmerState();
}

class _PrismShimmerState extends State<PrismShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, child) => Opacity(
        opacity: 0.45 + 0.45 * _ctrl.value,
        child: child,
      ),
      child: widget.child,
    );
  }
}

class _SkeletonBox extends StatelessWidget {
  const _SkeletonBox({this.width, required this.height, this.radius = 8});

  final double? width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: p.isDark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.black.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// Grid skeleton for playlist / album / chart / artist cards.
class PrismMediaGridSkeleton extends StatelessWidget {
  const PrismMediaGridSkeleton({
    super.key,
    this.count = 10,
    this.circular = false,
    this.shrinkWrap = false,
  });

  final int count;
  final bool circular;
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context) {
    return PrismShimmer(
      child: GridView.builder(
        shrinkWrap: shrinkWrap,
        physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 180,
          childAspectRatio: 0.77,
          crossAxisSpacing: 18,
          mainAxisSpacing: 18,
        ),
        itemCount: count,
        itemBuilder: (_, __) => Column(
          crossAxisAlignment:
              circular ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: _SkeletonBox(
                height: 180,
                radius: circular ? 999 : 12,
              ),
            ),
            const SizedBox(height: 10),
            const _SkeletonBox(width: 130, height: 13, radius: 4),
            const SizedBox(height: 6),
            const _SkeletonBox(width: 82, height: 11, radius: 4),
          ],
        ),
      ),
    );
  }
}

/// List skeleton for track rows.
class PrismTrackListSkeleton extends StatelessWidget {
  const PrismTrackListSkeleton({
    super.key,
    this.count = 10,
    this.shrinkWrap = false,
  });

  final int count;
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context) {
    return PrismShimmer(
      child: ListView.builder(
        shrinkWrap: shrinkWrap,
        physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
        itemCount: count,
        itemBuilder: (_, __) => const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              _SkeletonBox(width: 22, height: 12, radius: 4),
              SizedBox(width: 12),
              _SkeletonBox(width: 42, height: 42, radius: 7),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _SkeletonBox(width: 210, height: 13, radius: 4),
                    SizedBox(height: 6),
                    _SkeletonBox(width: 130, height: 11, radius: 4),
                  ],
                ),
              ),
              SizedBox(width: 16),
              _SkeletonBox(width: 36, height: 12, radius: 4),
            ],
          ),
        ),
      ),
    );
  }
}

/// Smooth desktop seek slider: updates local preview position while dragging
/// (no audio stutter / no fighting positionStream), renders read-ahead buffer,
/// and shows a sleek NetEase-style flowing shimmer on the track while [isLoading].
class PrismSeekSlider extends StatefulWidget {
  const PrismSeekSlider({
    super.key,
    required this.position,
    required this.duration,
    required this.onSeek,
    this.buffered = Duration.zero,
    this.isLoading = false,
    this.enabled = true,
    this.trackHeight = 2.5,
    this.thumbRadius = 4.5,
    this.showTimestamps = false,
  });

  final Duration position;
  final Duration buffered;
  final Duration duration;
  final ValueChanged<Duration> onSeek;
  final bool isLoading;
  final bool enabled;
  final double trackHeight;
  final double thumbRadius;
  final bool showTimestamps;

  @override
  State<PrismSeekSlider> createState() => _PrismSeekSliderState();
}

class _PrismSeekSliderState extends State<PrismSeekSlider>
    with SingleTickerProviderStateMixin {
  double? _dragMs;
  late final AnimationController _loadCtrl;

  @override
  void initState() {
    super.initState();
    _loadCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    if (widget.isLoading) _loadCtrl.repeat();
  }

  @override
  void didUpdateWidget(covariant PrismSeekSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isLoading && !_loadCtrl.isAnimating) {
      _loadCtrl.repeat();
    } else if (!widget.isLoading && _loadCtrl.isAnimating) {
      _loadCtrl.stop();
    }
  }

  @override
  void dispose() {
    _loadCtrl.dispose();
    super.dispose();
  }

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final totalMs = widget.duration.inMilliseconds.clamp(1, 1 << 30);
    final rawPosMs = (_dragMs ?? widget.position.inMilliseconds.toDouble())
        .clamp(0.0, totalMs.toDouble());
    final bufferedMs = widget.buffered.inMilliseconds
        .toDouble()
        .clamp(rawPosMs, totalMs.toDouble());
    final displayPos = Duration(milliseconds: rawPosMs.round());

    final slider = ExcludeSemantics(
      child: Stack(
        alignment: Alignment.center,
        children: [
        SliderTheme(
          data: SliderThemeData(
            trackHeight: widget.trackHeight,
            activeTrackColor: p.progressTrack,
            secondaryActiveTrackColor: p.progressTrack.withValues(alpha: 0.28),
            inactiveTrackColor: p.border,
            thumbColor: p.progressTrack,
            overlayShape: SliderComponentShape.noOverlay,
            thumbShape:
                RoundSliderThumbShape(enabledThumbRadius: widget.thumbRadius),
          ),
          child: Slider(
            value: rawPosMs,
            secondaryTrackValue: bufferedMs,
            max: totalMs.toDouble(),
            onChangeStart:
                widget.enabled ? (v) => setState(() => _dragMs = v) : null,
            onChanged:
                widget.enabled ? (v) => setState(() => _dragMs = v) : null,
            onChangeEnd: widget.enabled
                ? (v) {
                    setState(() => _dragMs = null);
                    widget.onSeek(Duration(milliseconds: v.round()));
                  }
                : null,
          ),
        ),
        if (widget.isLoading)
          Positioned.fill(
            child: IgnorePointer(
              child: Center(
                child: SizedBox(
                  height: widget.trackHeight,
                  child: AnimatedBuilder(
                    animation: _loadCtrl,
                    builder: (_, __) => FractionallySizedBox(
                      widthFactor: 0.28,
                      alignment: Alignment(-1.4 + 2.8 * _loadCtrl.value, 0),
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(2),
                          gradient: LinearGradient(
                            colors: [
                              Colors.transparent,
                              p.progressTrack.withValues(alpha: 0.85),
                              p.progressTrack,
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
      ),
    );

    if (!widget.showTimestamps) return slider;

    return Row(
      children: [
        Text(_fmt(displayPos), style: TextStyle(fontSize: 12, color: p.textMuted)),
        const SizedBox(width: 12),
        Expanded(child: slider),
        const SizedBox(width: 12),
        Text(_fmt(widget.duration),
            style: TextStyle(fontSize: 12, color: p.textMuted)),
      ],
    );
  }
}

/// Minimalist non-Material aurora loading indicator (kept for tiny inline uses).
class PrismLoader extends StatelessWidget {
  const PrismLoader({super.key, this.label});

  final String? label;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2.2,
              color: p.accent,
            ),
          ),
          if (label != null) ...[
            const SizedBox(height: 10),
            Text(label!, style: TextStyle(fontSize: 12.5, color: p.textMuted)),
          ],
        ],
      ),
    );
  }
}

/// Entry for macOS-style [PrismMenuButton] / [showPrismMenu].
class PrismMenuEntry<T> {
  const PrismMenuEntry.item({
    required this.value,
    required this.label,
    this.subtitle,
    this.icon,
    this.selected = false,
  }) : isDivider = false;

  const PrismMenuEntry.divider()
      : isDivider = true,
        value = null,
        label = '',
        subtitle = null,
        icon = null,
        selected = false;

  final bool isDivider;
  final T? value;
  final String label;
  final String? subtitle;
  final IconData? icon;
  final bool selected;
}

/// Shows a lightweight, zero-saveLayer macOS-style popover menu anchored to
/// [anchorContext]. Automatically flips above/below & clamps inside the window.
Future<T?> showPrismMenu<T>({
  required BuildContext anchorContext,
  required List<PrismMenuEntry<T>> entries,
  double width = 188,
  bool preferAbove = false,
}) async {
  final box = anchorContext.findRenderObject() as RenderBox?;
  final overlay = Overlay.maybeOf(anchorContext);
  if (box == null || !box.hasSize || overlay == null) return null;

  final topLeft = box.localToGlobal(Offset.zero);
  final anchor = topLeft & box.size;
  final screen = MediaQuery.sizeOf(anchorContext);

  var estHeight = 10.0;
  for (final e in entries) {
    estHeight += e.isDivider ? 9.0 : 32.0;
  }
  final maxMenuHeight = (screen.height * 0.55).clamp(160.0, 360.0);
  final clampedHeight = estHeight.clamp(40.0, maxMenuHeight);

  final spaceBelow = screen.height - anchor.bottom - 12;
  final spaceAbove = anchor.top - 12;
  final openAbove = preferAbove
      ? (spaceAbove >= clampedHeight || spaceAbove > spaceBelow)
      : (spaceBelow < clampedHeight && spaceAbove > spaceBelow);

  final top = openAbove
      ? (anchor.top - clampedHeight - 6).clamp(12.0, screen.height - clampedHeight - 12)
      : (anchor.bottom + 6).clamp(12.0, screen.height - clampedHeight - 12);

  final left = (anchor.right - width).clamp(12.0, screen.width - width - 12);

  return showGeneralDialog<T>(
    context: anchorContext,
    barrierDismissible: true,
    barrierLabel: '关闭菜单',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 150),
    transitionBuilder: (dialogCtx, anim, _, child) {
      final curved = CurvedAnimation(
        parent: anim,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      final scale = Tween<double>(begin: 0.94, end: 1.0).evaluate(curved);
      final dy = Tween<double>(begin: openAbove ? 6.0 : -6.0, end: 0.0)
          .evaluate(curved);
      return Opacity(
        opacity: curved.value,
        child: Transform.translate(
          offset: Offset(0, dy),
          child: Transform.scale(
            scale: scale,
            alignment: openAbove ? Alignment.bottomRight : Alignment.topRight,
            child: child,
          ),
        ),
      );
    },
    pageBuilder: (dialogCtx, _, __) {
      final p = PrismPalette.of(dialogCtx);
      return Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            width: width,
            child: Material(
              color: Colors.transparent,
              child: Container(
                constraints: BoxConstraints(maxHeight: maxMenuHeight),
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: p.dialogBg,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(
                    color: p.isDark
                        ? Colors.white.withValues(alpha: 0.12)
                        : Colors.black.withValues(alpha: 0.08),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black
                          .withValues(alpha: p.isDark ? 0.45 : 0.12),
                      blurRadius: 22,
                      offset: const Offset(0, 8),
                    ),
                    BoxShadow(
                      color: Colors.black
                          .withValues(alpha: p.isDark ? 0.20 : 0.04),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final entry in entries)
                        if (entry.isDivider)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                                vertical: 4, horizontal: 6),
                            child: Divider(height: 1, color: p.border),
                          )
                        else
                          _PrismMenuRow<T>(
                            entry: entry,
                            onSelected: (v) => Navigator.of(dialogCtx).pop(v),
                          ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

class _PrismMenuRow<T> extends StatefulWidget {
  const _PrismMenuRow({
    required this.entry,
    required this.onSelected,
  });

  final PrismMenuEntry<T> entry;
  final ValueChanged<T?> onSelected;

  @override
  State<_PrismMenuRow<T>> createState() => _PrismMenuRowState<T>();
}

class _PrismMenuRowState<T> extends State<_PrismMenuRow<T>> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final e = widget.entry;
    final bg = e.selected
        ? p.chipActiveBg
        : (_hover ? p.surfaceHover : p.surfaceHover.withValues(alpha: 0.0));
    final fg = e.selected ? p.chipActiveFg : p.textPrimary;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: () => widget.onSelected(e.value),
        child: AnimatedScale(
          scale: _pressed ? 0.97 : 1.0,
          duration: const Duration(milliseconds: 85),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            curve: Curves.easeOut,
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6.5),
              color: bg,
            ),
            child: Row(
              children: [
                if (e.icon != null) ...[
                  Icon(
                    e.icon,
                    size: 14.5,
                    color: e.selected ? p.chipActiveFg : p.textSecondary,
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    e.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: e.selected ? FontWeight.w600 : FontWeight.w500,
                      color: fg,
                    ),
                  ),
                ),
                if (e.subtitle != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    e.subtitle!,
                    style: TextStyle(fontSize: 11, color: p.textMuted),
                  ),
                ],
                if (e.selected) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.check_rounded, size: 14, color: p.chipActiveFg),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Clean macOS-style pill toggle switch (identical thumb size & geometry ON/OFF,
/// smooth glide & tactile press scale, zero Material ripple).
class PrismSwitch extends StatefulWidget {
  const PrismSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  State<PrismSwitch> createState() => _PrismSwitchState();
}

class _PrismSwitchState extends State<PrismSwitch> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final trackColor = widget.value
        ? p.accent
        : (p.isDark
            ? Colors.white.withValues(alpha: 0.14)
            : Colors.black.withValues(alpha: 0.12));

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: () => widget.onChanged(!widget.value),
        child: AnimatedScale(
          scale: _pressed ? 0.94 : 1.0,
          duration: const Duration(milliseconds: 90),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            width: 38,
            height: 22,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(11),
              color: trackColor,
            ),
            child: AnimatedAlign(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment:
                  widget.value ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 3,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Trigger button that opens a macOS-style [showPrismMenu].
class PrismMenuButton<T> extends StatelessWidget {
  const PrismMenuButton({
    super.key,
    required this.entriesBuilder,
    required this.onSelected,
    required this.child,
    this.tooltip,
    this.menuWidth = 188,
    this.preferAbove = false,
  });

  final List<PrismMenuEntry<T>> Function() entriesBuilder;
  final ValueChanged<T> onSelected;
  final Widget child;
  final String? tooltip;
  final double menuWidth;
  final bool preferAbove;

  @override
  Widget build(BuildContext context) {
    Widget trigger = Builder(
      builder: (btnCtx) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () async {
            final entries = entriesBuilder();
            if (entries.isEmpty) return;
            final result = await showPrismMenu<T>(
              anchorContext: btnCtx,
              entries: entries,
              width: menuWidth,
              preferAbove: preferAbove,
            );
            if (result != null) onSelected(result);
          },
          child: child,
        ),
      ),
    );
    if (tooltip != null) {
      trigger = Tooltip(message: tooltip!, child: trigger);
    }
    return trigger;
  }
}


/// Scales gracefully from 1..6 plugins (direct pill tabs) to 55+ plugins
/// (pinned top N + active source + searchable "全部 (N) ▾" picker dialog).
class PrismSourceSwitcher extends StatelessWidget {
  const PrismSourceSwitcher({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
    this.maxVisible = 5,
  });

  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onChanged;
  final int maxVisible;

  Future<void> _openPicker(BuildContext context) async {
    final chosen = await showDialog<int>(
      context: context,
      builder: (ctx) => _PrismSourcePickerDialog(
        labels: labels,
        selectedIndex: selectedIndex,
      ),
    );
    if (chosen != null && chosen != selectedIndex) {
      onChanged(chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (labels.isEmpty) return const SizedBox.shrink();
    final safeSelected = selectedIndex.clamp(0, labels.length - 1);
    if (labels.length <= maxVisible + 1) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: PrismPillTabs(
          tabs: labels,
          selectedIndex: safeSelected,
          onChanged: onChanged,
        ),
      );
    }

    final visibleIndices = <int>[
      for (var i = 0; i < maxVisible; i++) i,
      if (safeSelected >= maxVisible) safeSelected,
    ];
    final localSelected = visibleIndices.indexOf(safeSelected);
    final p = PrismPalette.of(context);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: PrismPillTabs(
              tabs: [for (final idx in visibleIndices) labels[idx]],
              selectedIndex: localSelected.clamp(0, visibleIndices.length - 1),
              onChanged: (localIdx) => onChanged(visibleIndices[localIdx]),
            ),
          ),
        ),
        const SizedBox(width: 8),
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () => _openPicker(context),
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 11),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '全部 (${labels.length})',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: p.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: p.textMuted,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _PrismSourcePickerDialog extends StatefulWidget {
  const _PrismSourcePickerDialog({
    required this.labels,
    required this.selectedIndex,
  });

  final List<String> labels;
  final int selectedIndex;

  @override
  State<_PrismSourcePickerDialog> createState() =>
      _PrismSourcePickerDialogState();
}

class _PrismSourcePickerDialogState extends State<_PrismSourcePickerDialog> {
  final _ctrl = TextEditingController();
  String _filter = '';

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(() {
      final next = _ctrl.text.trim().toLowerCase();
      if (next != _filter) setState(() => _filter = next);
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final matched = <int>[
      for (var i = 0; i < widget.labels.length; i++)
        if (_filter.isEmpty || widget.labels[i].toLowerCase().contains(_filter))
          i,
    ];
    return AlertDialog(
      title: Row(
        children: [
          Text(
            '选择音源 (${widget.labels.length})',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: p.textPrimary,
            ),
          ),
          const Spacer(),
          IconButton(
            icon: Icon(Icons.close_rounded, size: 18, color: p.textMuted),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        height: 380,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PrismTextField(
              controller: _ctrl,
              prefixIcon: Icons.search_rounded,
              hintText: '输入关键词快速筛选音源…',
              onClear: _filter.isEmpty ? null : () => _ctrl.clear(),
            ),
            const SizedBox(height: 14),
            Expanded(
              child: matched.isEmpty
                  ? Center(
                      child: Text(
                        '未找到匹配的音源',
                        style: TextStyle(color: p.textMuted),
                      ),
                    )
                  : SingleChildScrollView(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final idx in matched)
                            PrismTagPill(
                              label: widget.labels[idx],
                              selected: idx == widget.selectedIndex,
                              onTap: () => Navigator.of(context).pop(idx),
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
