import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';

import '../theme/aurora_themes.dart';
import 'artwork_image.dart';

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
  bool _pressed = false;
  bool _playPressed = false;
  bool _playLoading = false;
  late final AnimationController _rippleCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 460),
  );

  @override
  void dispose() {
    _rippleCtrl.dispose();
    super.dispose();
  }

  Future<void> _handlePlayTap() async {
    final cb = widget.onPlayTap;
    if (cb == null || _playLoading) return;
    HapticFeedback.mediumImpact();
    _rippleCtrl.forward(from: 0);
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
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: Column(
        crossAxisAlignment:
            widget.circular ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              transform: Matrix4.translationValues(0, _pressed ? -3 : 0, 0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(widget.circular ? 999 : 12),
                boxShadow: _pressed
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
                  if (widget.onPlayTap != null)
                    Positioned(
                      right: 2,
                      bottom: 2,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (_) => setState(() => _playPressed = true),
                        onTapUp: (_) => setState(() => _playPressed = false),
                        onTapCancel: () => setState(() => _playPressed = false),
                        onTap: _handlePlayTap,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: SizedBox(
                            width: 34,
                            height: 34,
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
                                    final eased = Curves.easeOutCubic.transform(t);
                                    return Transform.scale(
                                      scale: 1.0 + eased * 0.72,
                                      child: Container(
                                        width: 34,
                                        height: 34,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: p.accent.withValues(
                                              alpha: (1 - eased) * 0.75,
                                            ),
                                            width: 2.2,
                                          ),
                                          color: p.accent.withValues(
                                            alpha: (1 - eased) * 0.22,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                                AnimatedScale(
                                  duration: const Duration(milliseconds: 160),
                                  curve: Curves.easeOutBack,
                                  scale: _playPressed ? 0.82 : 1.0,
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 180),
                                    curve: Curves.easeOutCubic,
                                    width: 34,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: _playLoading
                                          ? p.accent
                                          : (p.isDark
                                              ? const Color(0xCC1C1C1E)
                                              : const Color(0xEBFFFFFF)),
                                      border: Border.all(
                                        color: _playLoading ? p.accent : p.border,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: _playLoading
                                              ? p.accent.withValues(alpha: 0.35)
                                              : const Color(0x26000000),
                                          blurRadius: _playLoading ? 12 : 8,
                                          offset: const Offset(0, 2),
                                        ),
                                      ],
                                    ),
                                    child: AnimatedSwitcher(
                                      duration: const Duration(milliseconds: 160),
                                      child: _playLoading
                                          ? CupertinoActivityIndicator(
                                              key: const ValueKey('loading'),
                                              radius: 7.5,
                                              color: p.isDark
                                                  ? const Color(0xFF141416)
                                                  : CupertinoColors.white,
                                            )
                                          : Icon(
                                              CupertinoIcons.play_fill,
                                              key: const ValueKey('play'),
                                              size: 15,
                                              color: p.accent,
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
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            widget.title,
            maxLines:
                (widget.subtitle != null && widget.subtitle!.isNotEmpty) ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            textAlign: widget.circular ? TextAlign.center : TextAlign.start,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: p.textPrimary,
            ),
          ),
          if (widget.subtitle != null && widget.subtitle!.isNotEmpty)
            Text(
              widget.subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: p.textMuted),
            ),
        ],
      ),
    );
  }
}
