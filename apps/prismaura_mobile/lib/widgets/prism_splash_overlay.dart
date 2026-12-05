import 'dart:async';

import 'package:flutter/cupertino.dart';

import '../theme/aurora_themes.dart';

/// Apple-style launch reveal overlay: bridges the native launch screen to the
/// first live frame with the PrismAura icon and wordmark, then fades out cleanly
/// and unmounts itself so it consumes zero runtime resources afterward.
class PrismSplashOverlay extends StatefulWidget {
  const PrismSplashOverlay({super.key, required this.child});

  final Widget child;

  @override
  State<PrismSplashOverlay> createState() => _PrismSplashOverlayState();
}

class _PrismSplashOverlayState extends State<PrismSplashOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fadeCtrl;
  late final Animation<double> _opacity;
  late final Animation<double> _scale;
  bool _done = false;
  Timer? _holdTimer;

  @override
  void initState() {
    super.initState();
    _fadeCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
    );
    _opacity = CurvedAnimation(
      parent: _fadeCtrl,
      curve: Curves.easeOutCubic,
    ).drive(Tween(begin: 1.0, end: 0.0));
    _scale = CurvedAnimation(
      parent: _fadeCtrl,
      curve: Curves.easeOutCubic,
    ).drive(Tween(begin: 1.0, end: 1.05));
    _fadeCtrl.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() => _done = true);
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _holdTimer = Timer(const Duration(milliseconds: 560), () {
        if (mounted) _fadeCtrl.forward();
      });
    });
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _fadeCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_done) return widget.child;
    final p = PrismPalette.of(context);
    return Stack(
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            ignoring: _fadeCtrl.isAnimating,
            child: FadeTransition(
              opacity: _opacity,
              child: ScaleTransition(
                scale: _scale,
                child: ColoredBox(
                  color: p.bg,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 96,
                          height: 96,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(24),
                            boxShadow: [
                              BoxShadow(
                                color: p.accent.withValues(
                                  alpha: p.isDark ? 0.24 : 0.18,
                                ),
                                blurRadius: 32,
                                spreadRadius: 2,
                                offset: const Offset(0, 10),
                              ),
                              BoxShadow(
                                color: const Color(0xFF000000).withValues(
                                  alpha: p.isDark ? 0.45 : 0.12,
                                ),
                                blurRadius: 20,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(24),
                            child: Image.asset(
                              'assets/brand/app_icon.png',
                              width: 96,
                              height: 96,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                        const SizedBox(height: 22),
                        Text(
                          'PrismAura',
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.5,
                            color: p.textPrimary,
                            decoration: TextDecoration.none,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Pure Lossless Music',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            letterSpacing: 0.6,
                            color: p.textMuted,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
