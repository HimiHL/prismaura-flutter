import 'package:flutter/cupertino.dart';

import '../theme/aurora_themes.dart';
import 'prism_ui.dart';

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

/// Mobile source switcher that stays crisp from 1..5 plugins (inline tabs)
/// up to 55+ plugins (pinned top N + active source + searchable bottom sheet).
class PrismSourceSwitcher extends StatelessWidget {
  const PrismSourceSwitcher({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
    this.maxVisible = 4,
  });

  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onChanged;
  final int maxVisible;

  Future<void> _openPicker(BuildContext context) async {
    final chosen = await showCupertinoModalPopup<int>(
      context: context,
      builder: (ctx) => _MobileSourcePickerSheet(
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
      return PrismTabs(
        tabs: labels,
        selectedIndex: safeSelected,
        onChanged: onChanged,
      );
    }

    final visibleIndices = <int>[
      for (var i = 0; i < maxVisible; i++) i,
      if (safeSelected >= maxVisible) safeSelected,
    ];
    final localSelected = visibleIndices.indexOf(safeSelected);
    final p = PrismPalette.of(context);

    return Row(
      children: [
        Expanded(
          child: PrismTabs(
            tabs: [for (final idx in visibleIndices) labels[idx]],
            selectedIndex: localSelected.clamp(0, visibleIndices.length - 1),
            onChanged: (localIdx) => onChanged(visibleIndices[localIdx]),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openPicker(context),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: p.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '全部(${labels.length})',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: p.textSecondary,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  CupertinoIcons.chevron_down,
                  size: 12,
                  color: p.textMuted,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _MobileSourcePickerSheet extends StatefulWidget {
  const _MobileSourcePickerSheet({
    required this.labels,
    required this.selectedIndex,
  });

  final List<String> labels;
  final int selectedIndex;

  @override
  State<_MobileSourcePickerSheet> createState() =>
      _MobileSourcePickerSheetState();
}

class _MobileSourcePickerSheetState extends State<_MobileSourcePickerSheet> {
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
    final maxH = MediaQuery.sizeOf(context).height * 0.65;
    return Container(
      constraints: BoxConstraints(maxHeight: maxH),
      decoration: BoxDecoration(
        color: p.dialogBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(top: BorderSide(color: p.border, width: 0.5)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: p.textMuted.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '选择音源 (${widget.labels.length})',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: p.textPrimary,
                  decoration: TextDecoration.none,
                ),
              ),
              const SizedBox(height: 12),
              PrismTextField(
                controller: _ctrl,
                prefixIcon: CupertinoIcons.search,
                hintText: '筛选音源名称…',
                onClear: _filter.isEmpty ? null : () => _ctrl.clear(),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: matched.isEmpty
                    ? Center(
                        child: Text(
                          '未找到匹配的音源',
                          style: TextStyle(
                            fontSize: 13.5,
                            color: p.textMuted,
                            decoration: TextDecoration.none,
                          ),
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
      ),
    );
  }
}
