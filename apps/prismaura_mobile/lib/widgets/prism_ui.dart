import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/physics.dart';

import '../theme/aurora_themes.dart';

const int kImageCacheEntries = 120;
const int kImageCacheBytes = 32 * 1024 * 1024;
const Duration kArtworkFadeDuration = Duration(milliseconds: 180);
const Duration kSeekShimmerDuration = Duration(milliseconds: 1100);
const Duration kQueueSlideDuration = Duration(milliseconds: 220);
const Duration kQueueScrimDuration = Duration(milliseconds: 200);
const int kDiscoverFreshTtlMs = 30 * 60 * 1000;
const int kDiscoverTagCacheLimit = 8;
const int kHotSearchFreshTtlMs = 30 * 60 * 1000;

/// Strip the doubled `Bad state:` / `Exception:` prefixes that JS and
/// [StateError.toString] both add, so the UI shows the actual message.
String prismErrorText(Object? error) {
  var text = error?.toString() ?? '';
  text = text.replaceFirst(RegExp(r'^Exception:\s*'), '');
  const prefix = 'Bad state: ';
  while (text.startsWith(prefix)) {
    text = text.substring(prefix.length);
  }
  return text;
}

/// Desktop [PrismPillTabs] spring. Underdamped, so the pill overshoots.
const SpringDescription kPrismPillSpring = SpringDescription(
  mass: 1.0,
  stiffness: 420.0,
  damping: 29.5,
);

double prismPillStretchX(double velocity) =>
    1.0 + (velocity.abs() * 0.0025).clamp(0.0, 0.015);

String friendlySourceLabel(String raw) {
  return switch (raw.trim().toLowerCase()) {
    'qq' || 'qqmusic' || 'tx' => 'QQ',
    'netease' || 'wy' || 'cloudmusic' => '网易云',
    'kugou' || 'kg' => '酷狗',
    'kuwo' || 'kw' => '酷我',
    'migu' || 'mg' => '咪咕',
    'qishui' => '汽水',
    'bilibili' || 'bili' => 'B站',
    'ximalaya' => '喜马拉雅',
    'qianqian' => '千千',
    _ => raw,
  };
}

class PrismPillTabs extends StatefulWidget {
  const PrismPillTabs({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.onChanged,
    this.expanded = false,
    this.showTrack = true,
  });

  final List<String> tabs;
  final int selectedIndex;
  final ValueChanged<int> onChanged;
  final bool expanded;
  final bool showTrack;

  @override
  State<PrismPillTabs> createState() => _PrismPillTabsState();
}

class _PrismPillTabsState extends State<PrismPillTabs>
    with SingleTickerProviderStateMixin {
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
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _measureAndMove(animate: false));
  }

  @override
  void didUpdateWidget(covariant PrismPillTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    final lengthChanged = oldWidget.tabs.length != widget.tabs.length;
    if (lengthChanged) _syncKeys();
    final labelsChanged = !lengthChanged &&
        List.generate(
          widget.tabs.length,
          (i) => widget.tabs[i] != oldWidget.tabs[i],
        ).any((changed) => changed);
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
    if (rowBox == null ||
        itemBox == null ||
        !rowBox.hasSize ||
        !itemBox.hasSize) {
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

    _ctrl.animateWith(SpringSimulation(kPrismPillSpring, 0.0, 1.0, 0.0));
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
        ? const Color(0x0FFFFFFF)
        : (p.isFrosted ? const Color(0x0E000000) : const Color(0xFFF2F2F4));
    final activeBg = p.isDark ? const Color(0xFF2B2B32) : const Color(0xFFFFFFFF);

    final row = Stack(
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
              final stretchX = prismPillStretchX(_ctrl.velocity);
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
                    color: const Color(0xFF000000)
                        .withValues(alpha: p.isDark ? 0.28 : 0.07),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
            ),
          ),
        Row(
          key: _rowKey,
          mainAxisSize: widget.expanded ? MainAxisSize.max : MainAxisSize.min,
          children: [
            for (var i = 0; i < widget.tabs.length; i++)
              widget.expanded
                  ? Expanded(
                      child: Center(
                        child: _PillTabItem(
                          key: _itemKeys[i],
                          label: widget.tabs[i],
                          selected: i == widget.selectedIndex,
                          onTap: () => widget.onChanged(i),
                        ),
                      ),
                    )
                  : _PillTabItem(
                      key: _itemKeys[i],
                      label: widget.tabs[i],
                      selected: i == widget.selectedIndex,
                      onTap: () => widget.onChanged(i),
                    ),
          ],
        ),
      ],
    );

    if (!widget.showTrack) return row;

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: row,
    );
  }
}

class _PillTabItem extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final base = DefaultTextStyle.of(context).style;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: selected ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 140),
          style: base.copyWith(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: selected ? p.textPrimary : p.textSecondary,
          ),
          child: Text(label),
        ),
      ),
    );
  }
}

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
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final disabled = widget.onPressed == null;
    final hPad = widget.compact ? 12.0 : 16.0;
    final vPad = widget.compact ? 7.0 : 9.0;
    return GestureDetector(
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
          opacity: disabled ? 0.45 : 1.0,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(9),
                color: widget.primary ? p.accent : p.surface,
                border: widget.primary
                    ? null
                    : Border.all(color: p.border),
              ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.icon != null) ...[
                  Icon(
                    widget.icon,
                    size: widget.compact ? 15 : 16,
                    color: widget.primary
                        ? (p.isDark
                            ? const Color(0xFF141416)
                            : const Color(0xFFFFFFFF))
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
                        ? (p.isDark
                            ? const Color(0xFF141416)
                            : const Color(0xFFFFFFFF))
                        : p.textPrimary,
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

class PrismIconButton extends StatefulWidget {
  const PrismIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.size = 18,
    this.color,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final double size;
  final Color? color;

  @override
  State<PrismIconButton> createState() => _PrismIconButtonState();
}

class _PrismIconButtonState extends State<PrismIconButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown:
          widget.onPressed == null ? null : (_) => setState(() => _pressed = true),
      onTapUp: widget.onPressed == null
          ? null
          : (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onPressed,
      child: AnimatedScale(
        scale: _pressed ? 0.96 : 1.0,
        duration: const Duration(milliseconds: 95),
        curve: Curves.easeOutCubic,
        child: SizedBox(
          width: 32,
          height: 32,
          child: Icon(
            widget.icon,
            size: widget.size,
            color: widget.color ?? p.textSecondary,
          ),
        ),
      ),
    );
  }
}

class PrismTagPill extends StatefulWidget {
  const PrismTagPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<PrismTagPill> createState() => _PrismTagPillState();
}

class _PrismTagPillState extends State<PrismTagPill> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final idleBg = p.isFrosted
        ? const Color(0x9EFFFFFF)
        : (p.isDark ? const Color(0x0DFFFFFF) : p.surface);
    return GestureDetector(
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
          constraints: const BoxConstraints(minHeight: 32),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: widget.selected ? p.chipActiveBg : idleBg,
          ),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Text(
              widget.label,
              maxLines: 1,
              softWrap: false,
              textHeightBehavior: const TextHeightBehavior(
                applyHeightToFirstAscent: false,
                applyHeightToLastDescent: false,
              ),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.15,
                fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
                color: widget.selected ? p.chipActiveFg : p.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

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
        : (p.isDark ? const Color(0x24FFFFFF) : const Color(0x1F000000));
    return GestureDetector(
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
                color: const Color(0xFFFFFFFF),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF000000).withValues(alpha: 0.18),
                    blurRadius: 3,
                    offset: const Offset(0, 1),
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
        right: onClear != null ? 6 : 4,
      ),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.border),
      ),
      child: Row(
        children: [
          if (prefixIcon != null) ...[
            Icon(prefixIcon, size: 17, color: p.textMuted),
            const SizedBox(width: 9),
          ],
          Expanded(
            child: CupertinoTextField(
              controller: controller,
              obscureText: obscureText,
              textInputAction: onSubmitted != null
                  ? TextInputAction.search
                  : TextInputAction.done,
              onSubmitted: onSubmitted,
              onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
              padding: EdgeInsets.zero,
              decoration: const BoxDecoration(),
              style: TextStyle(fontSize: 13.5, color: p.textPrimary),
              placeholder: hintText,
              placeholderStyle: TextStyle(fontSize: 13, color: p.textMuted),
            ),
          ),
          if (onClear != null)
            PrismIconButton(
              icon: CupertinoIcons.xmark,
              size: 14,
              color: p.textMuted,
              onPressed: onClear,
            ),
        ],
      ),
    );
  }
}

class PrismSurface extends StatelessWidget {
  const PrismSurface({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = 12,
  });

  final Widget child;
  final EdgeInsets padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: p.border),
      ),
      child: child,
    );
  }
}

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
          CupertinoActivityIndicator(color: p.accent),
          if (label != null) ...[
            const SizedBox(height: 10),
            Text(label!, style: TextStyle(fontSize: 12.5, color: p.textMuted)),
          ],
        ],
      ),
    );
  }
}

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

class PrismSkeletonBox extends StatelessWidget {
  const PrismSkeletonBox({super.key, this.width, required this.height, this.radius = 8});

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
        color: p.isDark ? const Color(0x14FFFFFF) : const Color(0x12000000),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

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
              child: PrismSkeletonBox(height: 180, radius: circular ? 999 : 12),
            ),
            const SizedBox(height: 10),
            const PrismSkeletonBox(width: 130, height: 13, radius: 4),
            const SizedBox(height: 6),
            const PrismSkeletonBox(width: 82, height: 11, radius: 4),
          ],
        ),
      ),
    );
  }
}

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
              PrismSkeletonBox(width: 22, height: 12, radius: 4),
              SizedBox(width: 12),
              PrismSkeletonBox(width: 42, height: 42, radius: 7),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    PrismSkeletonBox(width: 210, height: 13, radius: 4),
                    SizedBox(height: 6),
                    PrismSkeletonBox(width: 130, height: 11, radius: 4),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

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
    _loadCtrl = AnimationController(vsync: this, duration: kSeekShimmerDuration);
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

  void _updateDrag(double dx, double width) {
    final totalMs = widget.duration.inMilliseconds.clamp(1, 1 << 30).toDouble();
    final t = (dx / width).clamp(0.0, 1.0);
    setState(() => _dragMs = t * totalMs);
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final totalMs = widget.duration.inMilliseconds.clamp(1, 1 << 30).toDouble();
    final rawPosMs = (_dragMs ?? widget.position.inMilliseconds.toDouble())
        .clamp(0.0, totalMs);
    final bufferedMs =
        widget.buffered.inMilliseconds.toDouble().clamp(rawPosMs, totalMs);
    final displayPos = Duration(milliseconds: rawPosMs.round());

    final slider = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: widget.enabled
              ? (d) => _updateDrag(d.localPosition.dx, width)
              : null,
          onHorizontalDragUpdate: widget.enabled
              ? (d) => _updateDrag(d.localPosition.dx, width)
              : null,
          onHorizontalDragEnd: widget.enabled
              ? (_) {
                  final ms = _dragMs;
                  setState(() => _dragMs = null);
                  if (ms != null) {
                    widget.onSeek(Duration(milliseconds: ms.round()));
                  }
                }
              : null,
          onTapDown: widget.enabled
              ? (d) {
                  _updateDrag(d.localPosition.dx, width);
                  final ms = _dragMs ?? 0;
                  setState(() => _dragMs = null);
                  widget.onSeek(Duration(milliseconds: ms.round()));
                }
              : null,
          child: SizedBox(
            height: mathMax(widget.thumbRadius * 2 + 8, 22),
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Container(
                  height: widget.trackHeight,
                  decoration: BoxDecoration(
                    color: p.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                FractionallySizedBox(
                  widthFactor: (bufferedMs / totalMs).clamp(0.0, 1.0),
                  child: Container(
                    height: widget.trackHeight,
                    decoration: BoxDecoration(
                      color: p.progressTrack.withValues(alpha: 0.28),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                FractionallySizedBox(
                  widthFactor: (rawPosMs / totalMs).clamp(0.0, 1.0),
                  child: Container(
                    height: widget.trackHeight,
                    decoration: BoxDecoration(
                      color: p.progressTrack,
                      borderRadius: BorderRadius.circular(2),
                    ),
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
                              alignment:
                                  Alignment(-1.4 + 2.8 * _loadCtrl.value, 0),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(2),
                                  gradient: LinearGradient(
                                    colors: [
                                      const Color(0x00000000),
                                      p.progressTrack.withValues(alpha: 0.85),
                                      p.progressTrack,
                                      const Color(0x00000000),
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
                Positioned(
                  left: ((rawPosMs / totalMs) * width - widget.thumbRadius)
                      .clamp(0.0, width - widget.thumbRadius * 2),
                  child: Container(
                    width: widget.thumbRadius * 2,
                    height: widget.thumbRadius * 2,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: p.progressTrack,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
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

double mathMax(double a, double b) => a > b ? a : b;

class PrismMenuEntry<T> {
  const PrismMenuEntry.item({
    required this.value,
    required this.label,
    this.selected = false,
  }) : isDivider = false;

  const PrismMenuEntry.divider()
      : isDivider = true,
        value = null,
        label = '',
        selected = false;

  final bool isDivider;
  final T? value;
  final String label;
  final bool selected;
}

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
      ? (anchor.top - clampedHeight - 6)
          .clamp(12.0, screen.height - clampedHeight - 12)
      : (anchor.bottom + 6).clamp(12.0, screen.height - clampedHeight - 12);
  final left = (anchor.right - width).clamp(12.0, screen.width - width - 12);

  return showGeneralDialog<T>(
    context: anchorContext,
    barrierDismissible: true,
    barrierLabel: '关闭菜单',
    barrierColor: const Color(0x00000000),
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
            child: Container(
              constraints: BoxConstraints(maxHeight: maxMenuHeight),
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: p.dialogBg,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: p.isDark
                      ? const Color(0x1FFFFFFF)
                      : const Color(0x14000000),
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF000000)
                        .withValues(alpha: p.isDark ? 0.45 : 0.12),
                    blurRadius: 22,
                    offset: const Offset(0, 8),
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
                          child: Container(height: 0.5, color: p.border),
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
        ],
      );
    },
  );
}

class _PrismMenuRow<T> extends StatefulWidget {
  const _PrismMenuRow({required this.entry, required this.onSelected});

  final PrismMenuEntry<T> entry;
  final ValueChanged<T?> onSelected;

  @override
  State<_PrismMenuRow<T>> createState() => _PrismMenuRowState<T>();
}

class _PrismMenuRowState<T> extends State<_PrismMenuRow<T>> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final e = widget.entry;
    return GestureDetector(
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
            color: e.selected ? p.chipActiveBg : const Color(0x00000000),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  e.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: e.selected ? FontWeight.w600 : FontWeight.w500,
                    color: e.selected ? p.chipActiveFg : p.textPrimary,
                  ),
                ),
              ),
              if (e.selected)
                Icon(CupertinoIcons.check_mark, size: 14, color: p.chipActiveFg),
            ],
          ),
        ),
      ),
    );
  }
}

class PrismMenuButton<T> extends StatelessWidget {
  const PrismMenuButton({
    super.key,
    required this.entriesBuilder,
    required this.onSelected,
    required this.child,
    this.menuWidth = 188,
    this.preferAbove = false,
  });

  final List<PrismMenuEntry<T>> Function() entriesBuilder;
  final ValueChanged<T> onSelected;
  final Widget child;
  final double menuWidth;
  final bool preferAbove;

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (anchor) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () async {
          final selected = await showPrismMenu<T>(
            anchorContext: anchor,
            entries: entriesBuilder(),
            width: menuWidth,
            preferAbove: preferAbove,
          );
          if (selected != null) onSelected(selected);
        },
        child: child,
      ),
    );
  }
}

/// Dialogs are pushed on the root navigator. Pop that route, not the tab route
/// underneath, or the tab [Navigator] is left with an empty history.
void popPrism<T>(BuildContext context, [T? result]) {
  Navigator.of(context, rootNavigator: true).pop(result);
}

Future<T?> showPrismDialog<T>({
  required BuildContext context,
  required String title,
  required Widget content,
  required List<Widget> actions,
}) {
  return showGeneralDialog<T>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: const Color(0x66000000),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (ctx, _, __) {
      final p = PrismPalette.of(ctx);
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: p.dialogBg,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: p.isDark
                      ? const Color(0x1FFFFFFF)
                      : const Color(0x14000000),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    content,
                    const SizedBox(height: 14),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      runSpacing: 8,
                      children: actions,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

void showPrismNotice(BuildContext context, String message) {
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) return;
  final p = PrismPalette.of(context);
  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (ctx) => Positioned(
      left: 20,
      right: 20,
      bottom: PrismChrome.bottomOf(ctx) + 16,
      child: IgnorePointer(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: p.isDark ? const Color(0xFF26262E) : const Color(0xFF1D1D1F),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Text(
                  message,
                  style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 13),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  unawaited(Future<void>.delayed(const Duration(milliseconds: 2200), () {
    if (entry.mounted) entry.remove();
  }));
}

Future<void> pushFullScreen(BuildContext context, Widget page) {
  FocusManager.instance.primaryFocus?.unfocus();
  return Navigator.of(context, rootNavigator: true).push(
    CupertinoPageRoute(builder: (_) => page),
  );
}

Future<void> pushInTab(BuildContext context, Widget page) {
  FocusManager.instance.primaryFocus?.unfocus();
  return Navigator.of(context).push(
    CupertinoPageRoute(
      builder: (_) => PrismBackdrop(child: page),
    ),
  );
}
