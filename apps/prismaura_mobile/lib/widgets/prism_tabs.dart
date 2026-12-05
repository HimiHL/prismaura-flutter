import 'package:flutter/cupertino.dart';

import '../theme/aurora_themes.dart';

/// In-page section switch. Text tabs with a single smooth sliding accent bar
/// and auto-scroll into view when switched via swipe or tap.
class PrismTabs extends StatefulWidget {
  const PrismTabs({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.onChanged,
  });

  final List<String> tabs;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  State<PrismTabs> createState() => _PrismTabsState();
}

class _PrismTabsState extends State<PrismTabs> {
  static const double _indicatorWidth = 22.0;

  final GlobalKey _rowKey = GlobalKey();
  final List<GlobalKey> _keys = [];
  double? _indicatorLeft;
  bool _hasPositioned = false;

  void _syncKeys() {
    while (_keys.length < widget.tabs.length) {
      _keys.add(GlobalKey());
    }
    if (_keys.length > widget.tabs.length) {
      _keys.removeRange(widget.tabs.length, _keys.length);
    }
  }

  void _measureIndicator({bool scrollIntoView = false}) {
    if (!mounted) return;
    final idx = widget.selectedIndex;
    if (idx < 0 || idx >= _keys.length) return;
    final itemCtx = _keys[idx].currentContext;
    final rowCtx = _rowKey.currentContext;
    if (itemCtx == null || rowCtx == null) return;

    if (scrollIntoView) {
      Scrollable.ensureVisible(
        itemCtx,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        alignment: 0.5,
      );
    }

    final itemBox = itemCtx.findRenderObject() as RenderBox?;
    final rowBox = rowCtx.findRenderObject() as RenderBox?;
    if (itemBox == null || rowBox == null || !itemBox.hasSize || !rowBox.hasSize) {
      return;
    }
    final offset = itemBox.localToGlobal(Offset.zero, ancestor: rowBox);
    final nextLeft = offset.dx + (itemBox.size.width - _indicatorWidth) / 2;
    if (_indicatorLeft == null || (nextLeft - _indicatorLeft!).abs() > 0.5) {
      setState(() {
        _indicatorLeft = nextLeft;
        _hasPositioned = true;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _syncKeys();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureIndicator());
  }

  @override
  void didUpdateWidget(covariant PrismTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncKeys();
    final changedIndex = oldWidget.selectedIndex != widget.selectedIndex;
    final changedTabs = oldWidget.tabs.length != widget.tabs.length ||
        !_sameLabels(oldWidget.tabs, widget.tabs);
    if (changedIndex || changedTabs) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _measureIndicator(scrollIntoView: changedIndex),
      );
    }
  }

  bool _sameLabels(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    _syncKeys();
    final p = PrismPalette.of(context);
    final base = DefaultTextStyle.of(context).style;
    return SizedBox(
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: p.border, width: 0.5)),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Stack(
            children: [
              Row(
                key: _rowKey,
                children: [
                  for (var i = 0; i < widget.tabs.length; i++)
                    GestureDetector(
                      key: _keys[i],
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        FocusManager.instance.primaryFocus?.unfocus();
                        widget.onChanged(i);
                      },
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 8, 14, 11),
                        child: AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOutCubic,
                          style: base.copyWith(
                            fontSize: 15,
                            fontWeight: i == widget.selectedIndex
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: i == widget.selectedIndex
                                ? p.textPrimary
                                : p.textSecondary,
                          ),
                          child: Text(widget.tabs[i]),
                        ),
                      ),
                    ),
                ],
              ),
              if (_indicatorLeft != null)
                AnimatedPositioned(
                  duration: _hasPositioned
                      ? const Duration(milliseconds: 220)
                      : Duration.zero,
                  curve: Curves.easeOutCubic,
                  left: _indicatorLeft!,
                  bottom: 0,
                  width: _indicatorWidth,
                  height: 2.5,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.accent,
                      borderRadius: BorderRadius.circular(1.5),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

EdgeInsets prismPagePadding(BuildContext context, {double top = 16}) {
  return EdgeInsets.fromLTRB(20, top, 20, 24 + PrismChrome.bottomOf(context));
}
