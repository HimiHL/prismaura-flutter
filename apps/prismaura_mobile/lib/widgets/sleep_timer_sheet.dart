import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/sleep_timer_provider.dart';
import '../theme/aurora_themes.dart';
import 'prism_ui.dart';

Future<void> showSleepTimerSheet(BuildContext context) {
  return showCupertinoModalPopup<void>(
    context: context,
    builder: (_) => const _SleepTimerSheet(),
  );
}

class _SleepTimerSheet extends ConsumerStatefulWidget {
  const _SleepTimerSheet();

  @override
  ConsumerState<_SleepTimerSheet> createState() => _SleepTimerSheetState();
}

class _SleepTimerSheetState extends ConsumerState<_SleepTimerSheet> {
  bool _showCustomPicker = false;
  Duration _customDuration = const Duration(minutes: 25);

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final timer = ref.watch(sleepTimerProvider);
    final notifier = ref.read(sleepTimerProvider.notifier);

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.82,
      ),
      decoration: BoxDecoration(
        color: p.dialogBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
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
              const SizedBox(height: 14),
              Row(
                children: [
                  Text(
                    '定时关闭',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                      decoration: TextDecoration.none,
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (timer.isActive)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: p.accent.withValues(alpha: p.isDark ? 0.18 : 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        timer.waitingTrackEnd
                            ? '播完本首后停止'
                            : '剩余 ${SleepTimerState.formatRemaining(timer.remaining)}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: p.accent,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ),
                  const Spacer(),
                  if (timer.isActive)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        notifier.cancel();
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        child: Text(
                          '关闭定时',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: p.textSecondary,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        decoration: BoxDecoration(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: p.border),
                        ),
                        child: Column(
                          children: [
                            _OptionRow(
                              label: '不开启',
                              selected: !timer.isActive,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                notifier.cancel();
                                Navigator.pop(context);
                              },
                            ),
                            _divider(p),
                            _OptionRow(
                              label: '播完当前歌曲',
                              subtitle: '当前曲目播放结束后自动暂停',
                              selected:
                                  timer.mode == SleepTimerMode.afterCurrentTrack,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                notifier.setAfterCurrentTrack();
                                Navigator.pop(context);
                              },
                            ),
                            for (final mins in SleepTimerNotifier.presetMinutes) ...[
                              _divider(p),
                              _OptionRow(
                                label: '$mins 分钟',
                                selected: timer.mode == SleepTimerMode.countdown &&
                                    timer.activePresetMinutes == mins,
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  notifier.setCountdown(
                                    Duration(minutes: mins),
                                    presetMinutes: mins,
                                  );
                                  Navigator.pop(context);
                                },
                              ),
                            ],
                            _divider(p),
                            _OptionRow(
                              label: '自定义时长',
                              trailingText: timer.mode == SleepTimerMode.countdown &&
                                      timer.activePresetMinutes == null
                                  ? SleepTimerState.formatRemaining(timer.remaining)
                                  : null,
                              selected: timer.mode == SleepTimerMode.countdown &&
                                  timer.activePresetMinutes == null,
                              showChevron: true,
                              expanded: _showCustomPicker,
                              onTap: () => setState(
                                () => _showCustomPicker = !_showCustomPicker,
                              ),
                            ),
                            if (_showCustomPicker) ...[
                              _divider(p),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                                child: Column(
                                  children: [
                                    SizedBox(
                                      height: 150,
                                      child: CupertinoTheme(
                                        data: p.cupertinoTheme,
                                        child: CupertinoTimerPicker(
                                          mode: CupertinoTimerPickerMode.hm,
                                          initialTimerDuration: _customDuration,
                                          onTimerDurationChanged: (d) {
                                            _customDuration = d;
                                          },
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    SizedBox(
                                      width: double.infinity,
                                      child: PrismButton(
                                        label: '开始定时',
                                        primary: true,
                                        onPressed: () {
                                          final d = _customDuration <
                                                  const Duration(minutes: 1)
                                              ? const Duration(minutes: 1)
                                              : _customDuration;
                                          HapticFeedback.selectionClick();
                                          notifier.setCountdown(d);
                                          Navigator.pop(context);
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: p.border),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '计时结束后播完当前歌曲再停止',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: p.textPrimary,
                                      decoration: TextDecoration.none,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '避免在副歌高潮处突然中断播放',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w400,
                                      color: p.textMuted,
                                      decoration: TextDecoration.none,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            PrismSwitch(
                              value: timer.finishCurrentTrack,
                              onChanged: notifier.setFinishCurrentTrack,
                            ),
                          ],
                        ),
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

  Widget _divider(PrismPalette p) => Padding(
        padding: const EdgeInsets.only(left: 16),
        child: Container(height: 0.5, color: p.border),
      );
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.label,
    required this.selected,
    required this.onTap,
    this.subtitle,
    this.trailingText,
    this.showChevron = false,
    this.expanded = false,
  });

  final String label;
  final String? subtitle;
  final String? trailingText;
  final bool selected;
  final bool showChevron;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? p.accent : p.textPrimary,
                      decoration: TextDecoration.none,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w400,
                        color: p.textMuted,
                        decoration: TextDecoration.none,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailingText != null) ...[
              Text(
                trailingText!,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: p.accent,
                  decoration: TextDecoration.none,
                ),
              ),
              const SizedBox(width: 6),
            ],
            if (showChevron)
              Icon(
                expanded
                    ? CupertinoIcons.chevron_up
                    : CupertinoIcons.chevron_down,
                size: 14,
                color: p.textMuted,
              )
            else if (selected)
              Icon(CupertinoIcons.check_mark, size: 16, color: p.accent),
          ],
        ),
      ),
    );
  }
}
