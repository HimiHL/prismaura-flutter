import 'package:flutter/cupertino.dart';

import '../theme/aurora_themes.dart';
import 'prism_ui.dart';

class ArtworkImage extends StatelessWidget {
  const ArtworkImage({
    super.key,
    required this.url,
    this.size = 48,
    this.radius = 8,
  });

  final String? url;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final clean = url?.trim() ?? '';
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.5);
    final decodePx = (size * dpr).round().clamp(48, 800);

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: clean.startsWith('http')
            ? Image.network(
                clean,
                fit: BoxFit.cover,
                cacheWidth: decodePx,
                gaplessPlayback: true,
                filterQuality: FilterQuality.medium,
                frameBuilder: (context, child, frame, wasSync) {
                  if (wasSync) return child;
                  return AnimatedOpacity(
                    opacity: frame == null ? 0 : 1,
                    duration: kArtworkFadeDuration,
                    curve: Curves.easeOut,
                    child: child,
                  );
                },
                errorBuilder: (_, __, ___) => _placeholder(p),
              )
            : _placeholder(p),
      ),
    );
  }

  Widget _placeholder(PrismPalette p) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              p.accent.withValues(alpha: 0.28),
              p.accentSecondary.withValues(alpha: 0.18),
            ],
          ),
        ),
        child: Icon(
          CupertinoIcons.music_note,
          size: size * 0.42,
          color: p.textPrimary.withValues(alpha: 0.45),
        ),
      );
}
