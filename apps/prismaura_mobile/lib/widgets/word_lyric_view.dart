import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:prismaura_core/prismaura_core.dart';

import '../theme/aurora_themes.dart';

const double kLyricFeather = 0.24;
const Duration kLyricScrollDuration = Duration(milliseconds: 520);

/// PrismAura TV-grade lyric view ported to Flutter Desktop:
/// - 60fps Ticker-interpolated playhead (0% CPU when paused)
/// - Soft-feathered karaoke word sweep (`0.24 * fontSize`) + luminous halo glow
///   + musical lead anticipation (`lyricWordProgress`)
/// - Depth-scaled rolling rows (`1.0 / 0.84 / 0.78`) & distance opacity curves
/// - Instrumental / intro 3-dot breathing waiting animation (`LyricGapCue`)
/// - Top & bottom soft alpha edge fade mask
class WordLyricView extends StatefulWidget {
  const WordLyricView({
    super.key,
    required this.lines,
    required this.positionMs,
    required this.offsetMs,
    required this.loading,
    required this.onSeek,
    this.isPlaying = true,
  });

  final List<LyricLine> lines;
  final int positionMs;
  final int offsetMs;
  final bool loading;
  final ValueChanged<Duration> onSeek;
  final bool isPlaying;

  @override
  State<WordLyricView> createState() => _WordLyricViewState();
}

class _WordLyricViewState extends State<WordLyricView>
    with SingleTickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  late final Ticker _ticker;

  List<LyricCue> _cues = const [];
  final Map<int, GlobalKey> _cueKeys = {};
  int _lastCueIndex = -1;

  // 60fps interpolated playhead anchored to last mpv position update
  int _anchorPosMs = 0;
  int _anchorWallMs = 0;
  int _smoothPosMs = 0;

  @override
  void initState() {
    super.initState();
    _cues = buildLyricCues(widget.lines);
    _syncAnchor(widget.positionMs);
    _ticker = createTicker(_onTick);
    _updateTicker();
  }

  @override
  void didUpdateWidget(covariant WordLyricView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.lines, widget.lines)) {
      _cues = buildLyricCues(widget.lines);
      _cueKeys.clear();
      _lastCueIndex = -1;
    }
    if (oldWidget.positionMs != widget.positionMs ||
        oldWidget.isPlaying != widget.isPlaying) {
      _syncAnchor(widget.positionMs);
    }
    _updateTicker();
    _maybeAutoScroll();
  }

  void _syncAnchor(int posMs) {
    _anchorPosMs = posMs;
    _anchorWallMs = DateTime.now().millisecondsSinceEpoch;
    _smoothPosMs = posMs;
  }

  void _updateTicker() {
    final need60fps = widget.isPlaying &&
        widget.lines.isNotEmpty &&
        (widget.lines.any((l) => l.isWordTimed) ||
            _cues.any((c) => c is LyricGapCue));
    if (need60fps && !_ticker.isActive) {
      _ticker.start();
    } else if (!need60fps && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration _) {
    final elapsed = DateTime.now().millisecondsSinceEpoch - _anchorWallMs;
    final next = _anchorPosMs + elapsed.clamp(0, 250);
    if ((next - _smoothPosMs).abs() >= 8) {
      setState(() => _smoothPosMs = next);
      _maybeAutoScroll();
    }
  }

  int _activeCueIndex(int effectiveMs) {
    if (_cues.isEmpty) return -1;
    if (effectiveMs < _cues.first.timeMs) return 0;
    var low = 0;
    var high = _cues.length - 1;
    while (low < high) {
      final mid = (low + high + 1) >> 1;
      if (_cues[mid].timeMs <= effectiveMs) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  void _maybeAutoScroll() {
    final effectiveMs = _smoothPosMs - widget.offsetMs;
    final cueIdx = _activeCueIndex(effectiveMs);
    if (cueIdx != _lastCueIndex && cueIdx >= 0) {
      _lastCueIndex = cueIdx;
      _scrollToCue(cueIdx);
    }
  }

  void _scrollToCue(int index) {
    if (!_scrollController.hasClients) return;
    final key = _cueKeys[index];
    final ctx = key?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.5,
        duration: kLyricScrollDuration,
        curve: Curves.fastOutSlowIn,
      );
      return;
    }
    final viewport = _scrollController.position.viewportDimension;
    final target = (index * 86.0 - viewport * 0.05).clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    _scrollController.animateTo(
      target,
      duration: kLyricScrollDuration,
      curve: Curves.fastOutSlowIn,
    );
  }

  @override
  void dispose() {
    _ticker.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    if (widget.loading) {
      return Center(
        child: Text(
          '歌词加载中…',
          style: TextStyle(fontSize: 16, color: p.textMuted),
        ),
      );
    }
    if (widget.lines.isEmpty) {
      return Center(
        child: Text(
          '暂无歌词',
          style: TextStyle(fontSize: 18, color: p.textMuted),
        ),
      );
    }

    final effectiveMs = _smoothPosMs - widget.offsetMs;
    final activeCueIdx = _activeCueIndex(effectiveMs);
    final playingCue = activeCueIdx >= 0 ? _cues[activeCueIdx] : null;
    final activeLineIdx = lyricLineIndexAt(widget.lines, effectiveMs);
    final inGap = playingCue is LyricGapCue;
    final stageLineIdx = playingCue is LyricLineCue
        ? playingCue.index
        : (activeLineIdx + 1).clamp(0, widget.lines.length - 1);

    // Top & bottom soft alpha edge fade mask (PrismAura TV style)
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: LayoutBuilder(
        builder: (context, constraints) {
          final vPad = (constraints.maxHeight * 0.44).clamp(120.0, 320.0);
          return ShaderMask(
            shaderCallback: (bounds) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0.0, 0.14, 0.86, 1.0],
              colors: [
                Color(0x00000000),
                Color(0xFFFFFFFF),
                Color(0xFFFFFFFF),
                Color(0x00000000),
              ],
            ).createShader(bounds),
            blendMode: BlendMode.dstIn,
            child: ListView.builder(
              controller: _scrollController,
              padding: EdgeInsets.symmetric(vertical: vPad, horizontal: 28),
              itemCount: _cues.length,
              itemBuilder: (context, i) {
                final cue = _cues[i];
                final itemKey = _cueKeys.putIfAbsent(i, GlobalKey.new);
                if (cue is LyricGapCue) {
                  final visible = i == activeCueIdx &&
                      effectiveMs >= cue.timeMs &&
                      effectiveMs < cue.endMs;
                  if (!visible) return SizedBox(key: itemKey);
                  return KeyedSubtree(
                    key: itemKey,
                    child: _LyricWaitingDots(
                      gap: cue,
                      positionMs: effectiveMs,
                      color: p.textPrimary,
                    ),
                  );
                }

                final lineCue = cue as LyricLineCue;
                final line = widget.lines[lineCue.index];
                final isCurrent = !inGap &&
                    activeLineIdx >= 0 &&
                    lineCue.index == stageLineIdx;
                final distance = (lineCue.index - stageLineIdx).abs();
                final isPast = lineCue.index < stageLineIdx;

                final targetScale =
                    isCurrent ? 1.0 : (distance <= 1 ? 0.84 : 0.78);
                final targetOpacity = isCurrent
                    ? 1.0
                    : isPast
                        ? (distance == 1 ? 0.28 : 0.16)
                        : (distance <= 1
                            ? (p.isDark ? 0.38 : 0.56)
                            : (p.isDark ? 0.22 : 0.38));

                final nextLineMs = lineCue.index + 1 < widget.lines.length
                    ? widget.lines[lineCue.index + 1].timeMs
                    : null;

                return MouseRegion(
                  key: itemKey,
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => widget.onSeek(
                      Duration(
                        milliseconds:
                            // +60ms nudge ensures audio-frame rounding lands cleanly on this line, not the previous one.
                            (line.timeMs + widget.offsetMs + 60)
                                .clamp(0, 1 << 30),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: TweenAnimationBuilder<double>(
                        tween: Tween<double>(end: targetScale),
                        duration: const Duration(milliseconds: 560),
                        curve: Curves.fastOutSlowIn,
                        builder: (_, scale, child) => Transform.scale(
                          scale: scale,
                          alignment: Alignment.centerLeft,
                          child: child,
                        ),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 560),
                          curve: Curves.fastOutSlowIn,
                          opacity: targetOpacity,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (isCurrent && line.isWordTimed)
                                _FeatheredKaraokeLine(
                                  line: line,
                                  positionMs: effectiveMs,
                                  nextLineMs: nextLineMs,
                                  foreground: p.textPrimary,
                                  isDark: p.isDark,
                                )
                              else
                                Text(
                                  line.text,
                                  style: TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w700,
                                    height: 1.35,
                                    color: p.textPrimary,
                                    shadows: isCurrent
                                        ? [
                                            Shadow(
                                              color: p.textPrimary
                                                  .withValues(alpha: 0.22),
                                              blurRadius: 12,
                                            ),
                                          ]
                                        : null,
                                  ),
                                ),
                              for (final sub in line.supportingLines.take(3))
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(
                                    sub,
                                    style: TextStyle(
                                      fontSize: 16,
                                      height: 1.35,
                                      fontWeight: FontWeight.w500,
                                      color:
                                          p.textPrimary.withValues(alpha: 0.66),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
      ),
    );
  }
}

/// Soft-feathered word-by-word karaoke sweep with luminous halo glow
/// (faithful port of PrismAura TV `LyricText`).
class _FeatheredKaraokeLine extends StatelessWidget {
  const _FeatheredKaraokeLine({
    required this.line,
    required this.positionMs,
    required this.nextLineMs,
    required this.foreground,
    required this.isDark,
  });

  final LyricLine line;
  final int positionMs;
  final int? nextLineMs;
  final Color foreground;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final words = line.words!;
    final restingAlpha = isDark ? 0.42 : 0.55;
    final restingColor = foreground.withValues(alpha: restingAlpha);

    return Wrap(
      runSpacing: 4,
      children: [
        for (var i = 0; i < words.length; i++)
          _FeatheredWord(
            word: words[i],
            progress: lyricWordProgress(
              words[i],
              nextStartMs: i + 1 < words.length
                  ? words[i + 1].startMs
                  : (line.endMs ?? nextLineMs),
              positionMs: positionMs,
              previousEndMs: i > 0 ? words[i - 1].endMs : null,
            ),
            activeColor: foreground,
            restingColor: restingColor,
          ),
      ],
    );
  }
}

class _FeatheredWord extends StatelessWidget {
  const _FeatheredWord({
    required this.word,
    required this.progress,
    required this.activeColor,
    required this.restingColor,
  });

  final LyricWord word;
  final double progress;
  final Color activeColor;
  final Color restingColor;

  @override
  Widget build(BuildContext context) {
    const fontSize = 28.0;
    final baseStyle = TextStyle(
      fontSize: fontSize,
      fontWeight: FontWeight.w700,
      height: 1.35,
      color: restingColor,
    );

    if (progress <= 0.0) {
      return Text(word.text, style: baseStyle);
    }

    final glowShadows = [
      Shadow(
        color: activeColor.withValues(alpha: 0.20),
        blurRadius: fontSize * 0.22,
      ),
    ];

    if (progress >= 1.0) {
      return Text(
        word.text,
        style: baseStyle.copyWith(color: activeColor, shadows: glowShadows),
      );
    }

    // Soft feathered gradient edge (`feather = 0.24`) instead of a harsh cut.
    const feather = kLyricFeather;
    final low = (progress - feather).clamp(0.0, 1.0);
    final high = (progress + feather).clamp(0.0, 1.0);

    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => LinearGradient(
        stops: [low, high],
        colors: [activeColor, restingColor],
      ).createShader(bounds),
      child: Text(
        word.text,
        style: baseStyle.copyWith(
          color: const Color(0xFFFFFFFF),
          shadows: glowShadows,
        ),
      ),
    );
  }
}

/// 3 breathing & sequentially filling waiting dots for intros / instrumentals
/// (faithful port of PrismAura TV `LyricWaitingDots`).
class _LyricWaitingDots extends StatelessWidget {
  const _LyricWaitingDots({
    required this.gap,
    required this.positionMs,
    required this.color,
  });

  final LyricGapCue gap;
  final int positionMs;
  final Color color;

  static const int _exitMs = 350;
  static const int _collapseMs = 500;
  static const int _breathHalfCycleMs = 4000;

  double _smooth(double t) {
    final x = t.clamp(0.0, 1.0);
    return x * x * (3 - 2 * x);
  }

  @override
  Widget build(BuildContext context) {
    final handoffStart = gap.endMs - _collapseMs;
    final exitStart = handoffStart - _exitMs;
    final exit = ((positionMs - exitStart) / _exitMs).clamp(0.0, 1.0);
    final collapse = _smooth((positionMs - handoffStart) / _collapseMs);
    final fade = _smooth((exit - 0.35) / 0.65);

    double scale;
    if (exit > 0) {
      scale = exit < 0.35
          ? 0.85 + (1.2 - 0.85) * _smooth(exit / 0.35)
          : 1.2 * (1.0 - fade);
    } else {
      final phase = (positionMs - exitStart) % (_breathHalfCycleMs * 2);
      final mix = (1.0 - math.cos(phase * math.pi / _breathHalfCycleMs)) * 0.5;
      scale = 0.85 + (1.12 - 0.85) * mix;
    }

    final span = (exitStart - gap.timeMs).clamp(1, 1 << 30);

    return SizedBox(
      height: (48.0 * (1.0 - collapse)).clamp(0.0, 48.0),
      child: Opacity(
        opacity: (1.0 - fade).clamp(0.0, 1.0),
        child: Transform.scale(
          scale: scale.clamp(0.0, 1.3),
          alignment: Alignment.centerLeft,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var dot = 0; dot < 3; dot++) ...[
                if (dot > 0) const SizedBox(width: 10),
                Container(
                  width: 11,
                  height: 11,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: color.withValues(
                      alpha: 0.25 +
                          0.75 *
                              (((positionMs - gap.timeMs) / span) * 3.0 - dot)
                                  .clamp(0.0, 1.0),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: color.withValues(alpha: 0.25),
                        blurRadius: 8,
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
