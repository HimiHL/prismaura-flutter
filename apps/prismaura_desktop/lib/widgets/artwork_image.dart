import 'package:flutter/material.dart';

/// Memory-efficient cover art widget that downsamples decoded bitmaps to
/// `size * devicePixelRatio` (up to 90x less RAM for list thumbnails)
/// with gapless playback and smooth first-frame fade-in.
class ArtworkImage extends StatelessWidget {
  const ArtworkImage({
    super.key,
    required this.url,
    this.size = 48,
    this.radius = 8,
    this.icon = Icons.music_note_rounded,
  });

  final String? url;
  final double size;
  final double radius;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    var clean = url?.trim() ?? '';
    if (clean.startsWith('//')) clean = 'https:$clean';
    if (clean.contains('music.126.net/') && clean.contains('imageView=')) {
      final qIdx = clean.indexOf('?');
      if (qIdx > 0) clean = '${clean.substring(0, qIdx)}?param=400y400';
    }
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.5);
    final decodePx = (size * dpr).round().clamp(48, 800);
    final headers = (clean.contains('126.net') || clean.contains('163.com'))
        ? const {'Referer': 'https://music.163.com/'}
        : null;

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: clean.startsWith('http')
            ? Image.network(
                clean,
                headers: headers,
                fit: BoxFit.cover,
                cacheWidth: decodePx,
                gaplessPlayback: true,
                filterQuality: FilterQuality.medium,
                frameBuilder: (context, child, frame, wasSync) {
                  if (wasSync) return child;
                  return AnimatedOpacity(
                    opacity: frame == null ? 0 : 1,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    child: child,
                  );
                },
                errorBuilder: (_, err, __) {
                  debugPrint('[PrismAura Artwork] failed url=$clean err=$err');
                  return _placeholder(cs);
                },
              )
            : _placeholder(cs),
      ),
    );
  }

  Widget _placeholder(ColorScheme cs) => Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              cs.primary.withValues(alpha: 0.28),
              cs.secondary.withValues(alpha: 0.18),
            ],
          ),
        ),
        child: Icon(
          icon,
          size: size * 0.42,
          color: cs.onSurface.withValues(alpha: 0.45),
        ),
      );
}
