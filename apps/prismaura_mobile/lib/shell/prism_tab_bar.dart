import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';

import '../theme/aurora_themes.dart';

/// Bottom navigation: Apple-style frosted glass capsule that glides then settles
/// with a luminous frosted-glass specular rim and crisp accent icons + labels.
class PrismTabBar extends StatefulWidget {
  const PrismTabBar({
    super.key,
    required this.index,
    required this.onChanged,
  });

  static const labels = ['发现', '搜索', '曲库', '云端', '设置'];
  static const _icons = [
    (CupertinoIcons.compass, CupertinoIcons.compass_fill),
    (CupertinoIcons.search, CupertinoIcons.search),
    (CupertinoIcons.music_albums, CupertinoIcons.music_albums_fill),
    (CupertinoIcons.cloud, CupertinoIcons.cloud_fill),
    (CupertinoIcons.gear, CupertinoIcons.gear_solid),
  ];

  static const barHeight = 60.0;
  static const pillHeight = 46.0;
  static const moveDuration = Duration(milliseconds: 300);
  static const shakeDuration = Duration(milliseconds: 200);

  final int index;
  final ValueChanged<int> onChanged;

  @override
  State<PrismTabBar> createState() => _PrismTabBarState();
}

class _PrismTabBarState extends State<PrismTabBar>
    with TickerProviderStateMixin {
  late final AnimationController _moveCtrl;
  late final AnimationController _shakeCtrl;
  late Animation<double> _leftAnim;
  late final Animation<double> _shakeAnim;

  double _fromLeft = 0;
  double _toLeft = 0;
  double _barWidth = 0;

  @override
  void initState() {
    super.initState();
    _moveCtrl = AnimationController(vsync: this, duration: PrismTabBar.moveDuration);
    _shakeCtrl =
        AnimationController(vsync: this, duration: PrismTabBar.shakeDuration);
    _leftAnim = const AlwaysStoppedAnimation(0);
    _shakeAnim = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0, end: 3.0), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 3.0, end: -2.0), weight: 1),
      TweenSequenceItem(tween: Tween(begin: -2.0, end: 1.0), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 0), weight: 1),
    ]).animate(CurvedAnimation(parent: _shakeCtrl, curve: Curves.easeOut));
    _moveCtrl.addStatusListener(_onMoveStatus);
  }

  @override
  void didUpdateWidget(covariant PrismTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index && _barWidth > 0) {
      _animateTo(widget.index);
    }
  }

  @override
  void dispose() {
    _moveCtrl.removeStatusListener(_onMoveStatus);
    _moveCtrl.dispose();
    _shakeCtrl.dispose();
    super.dispose();
  }

  double get _slotWidth {
    final n = PrismTabBar.labels.length;
    if (n == 0 || _barWidth <= 0) return 0;
    return _barWidth / n;
  }

  double get _pillW {
    if (_slotWidth <= 0) return 68;
    return (_slotWidth - 8).clamp(58.0, 84.0);
  }

  double _leftForIndex(int index) {
    final slot = _slotWidth;
    return index * slot + (slot - _pillW) / 2;
  }

  double get _currentLeft {
    if (_moveCtrl.isAnimating) return _leftAnim.value;
    return _toLeft;
  }

  void _onMoveStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _shakeCtrl.forward(from: 0);
    }
  }

  void _animateTo(int index) {
    _shakeCtrl.stop();
    _shakeCtrl.reset();
    _fromLeft = _currentLeft;
    _toLeft = _leftForIndex(index);
    _leftAnim = Tween<double>(begin: _fromLeft, end: _toLeft).animate(
      CurvedAnimation(parent: _moveCtrl, curve: Curves.easeOutCubic),
    );
    _moveCtrl.forward(from: 0);
  }

  void _ensureLayout(double width) {
    if ((width - _barWidth).abs() < 0.5) return;
    _barWidth = width;
    _toLeft = _leftForIndex(widget.index);
    _fromLeft = _toLeft;
    _leftAnim = AlwaysStoppedAnimation(_toLeft);
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final glassTop = p.isDark
        ? const Color(0x2BFFFFFF)
        : const Color(0xEBFFFFFF);
    final glassBottom = p.isDark
        ? const Color(0x12FFFFFF)
        : const Color(0xB8F5F3EE);
    final glassRim = p.isDark
        ? const Color(0x36FFFFFF)
        : const Color(0xFFFFFFFF);
    final glassShadow = p.isDark
        ? const Color(0x52000000)
        : const Color(0x18000000);

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: p.border.withValues(alpha: p.isDark ? 0.10 : 0.12),
            width: 0.5,
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: PrismTabBar.barHeight,
          child: LayoutBuilder(
            builder: (context, constraints) {
              _ensureLayout(constraints.maxWidth);
              final pillW = _pillW;
              return AnimatedBuilder(
                animation: Listenable.merge([_moveCtrl, _shakeCtrl]),
                builder: (context, _) {
                  final left =
                      _moveCtrl.isAnimating ? _leftAnim.value : _toLeft;
                  final shakeX =
                      _shakeCtrl.isAnimating ? _shakeAnim.value : 0.0;
                  return Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      Positioned(
                        left: left + shakeX,
                        top: (PrismTabBar.barHeight - PrismTabBar.pillHeight) /
                            2,
                        child: Container(
                          width: pillW,
                          height: PrismTabBar.pillHeight,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(23),
                            boxShadow: [
                              BoxShadow(
                                color: glassShadow,
                                blurRadius: 14,
                                offset: const Offset(0, 3),
                              ),
                              BoxShadow(
                                color: p.accent.withValues(
                                  alpha: p.isDark ? 0.12 : 0.08,
                                ),
                                blurRadius: 10,
                                spreadRadius: -2,
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(23),
                            child: BackdropFilter(
                              filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(23),
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [glassTop, glassBottom],
                                  ),
                                  border: Border.all(
                                    color: glassRim,
                                    width: 0.85,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          for (var i = 0; i < PrismTabBar.labels.length; i++)
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  if (i == widget.index) return;
                                  HapticFeedback.selectionClick();
                                  widget.onChanged(i);
                                },
                                child: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      AnimatedScale(
                                        scale: i == widget.index ? 1.0 : 0.92,
                                        duration:
                                            const Duration(milliseconds: 180),
                                        curve: Curves.easeOutCubic,
                                        child: Icon(
                                          i == widget.index
                                              ? PrismTabBar._icons[i].$2
                                              : PrismTabBar._icons[i].$1,
                                          size: 21,
                                          color: i == widget.index
                                              ? p.accent
                                              : p.textMuted,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        PrismTabBar.labels[i],
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          letterSpacing: 0.1,
                                          fontWeight: i == widget.index
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                          color: i == widget.index
                                              ? p.accent
                                              : p.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}
