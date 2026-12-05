import 'package:flutter/cupertino.dart';

import '../theme/aurora_themes.dart';

/// In-page choice control: equal slots and a brand capsule.
/// Use it for a short list of settings or filters, not for paging through content.
class PrismCapsuleBar extends StatefulWidget {
  const PrismCapsuleBar({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
  });

  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  State<PrismCapsuleBar> createState() => _PrismCapsuleBarState();
}

class _PrismCapsuleBarState extends State<PrismCapsuleBar>
    with TickerProviderStateMixin {
  static const _barHeight = 36.0;
  static const _moveDuration = Duration(milliseconds: 300);
  static const _shakeDuration = Duration(milliseconds: 200);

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
    _moveCtrl = AnimationController(vsync: this, duration: _moveDuration);
    _shakeCtrl = AnimationController(vsync: this, duration: _shakeDuration);
    _leftAnim = const AlwaysStoppedAnimation(0);
    _shakeAnim = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0, end: 3), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 3, end: -2), weight: 1),
      TweenSequenceItem(tween: Tween(begin: -2, end: 1), weight: 1),
      TweenSequenceItem(tween: Tween(begin: 1, end: 0), weight: 1),
    ]).animate(CurvedAnimation(parent: _shakeCtrl, curve: Curves.easeOut));
    _moveCtrl.addStatusListener((status) {
      if (status == AnimationStatus.completed) _shakeCtrl.forward(from: 0);
    });
  }

  @override
  void didUpdateWidget(covariant PrismCapsuleBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex && _barWidth > 0) {
      _animateTo(widget.selectedIndex);
    } else if (oldWidget.labels.length != widget.labels.length) {
      _barWidth = 0;
    }
  }

  @override
  void dispose() {
    _moveCtrl.dispose();
    _shakeCtrl.dispose();
    super.dispose();
  }

  double get _slotWidth {
    final n = widget.labels.length;
    if (n == 0 || _barWidth <= 0) return 0;
    return _barWidth / n;
  }

  double get _pillW {
    if (_slotWidth <= 0) return 64;
    return (_slotWidth - 4).clamp(24.0, _slotWidth);
  }

  double _leftForIndex(int index) {
    final slot = _slotWidth;
    if (slot <= 0) return 0;
    final i = index.clamp(0, widget.labels.length - 1);
    return i * slot + (slot - _pillW) / 2;
  }

  double get _currentLeft => _moveCtrl.isAnimating ? _leftAnim.value : _toLeft;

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
    _toLeft = _leftForIndex(widget.selectedIndex);
    _fromLeft = _toLeft;
    _leftAnim = AlwaysStoppedAnimation(_toLeft);
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    const pillH = _barHeight - 8;
    return Container(
      height: _barHeight,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(22),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          _ensureLayout(constraints.maxWidth);
          final pillW = _pillW;
          return AnimatedBuilder(
            animation: Listenable.merge([_moveCtrl, _shakeCtrl]),
            builder: (context, _) {
              final left = _moveCtrl.isAnimating ? _leftAnim.value : _toLeft;
              final shakeX = _shakeCtrl.isAnimating ? _shakeAnim.value : 0.0;
              return Stack(
                alignment: Alignment.centerLeft,
                children: [
                  if (widget.labels.isNotEmpty)
                    Positioned(
                      left: left + shakeX,
                      top: (constraints.maxHeight - pillH) / 2,
                      child: Container(
                        width: pillW,
                        height: pillH,
                        decoration: BoxDecoration(
                          color: p.accent,
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      for (var i = 0; i < widget.labels.length; i++)
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (i != widget.selectedIndex) widget.onChanged(i);
                            },
                            child: Center(
                              child: Text(
                                widget.labels[i],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: i == widget.selectedIndex
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: i == widget.selectedIndex
                                      ? const Color(0xFFFFFFFF)
                                      : p.textSecondary,
                                ),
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
    );
  }
}
