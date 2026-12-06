import 'package:flutter/cupertino.dart';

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
  final VoidCallback? onPlayTap;
  final bool circular;

  @override
  State<PrismMediaCard> createState() => _PrismMediaCardState();
}

class _PrismMediaCardState extends State<PrismMediaCard> {
  bool _pressed = false;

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
                      right: 8,
                      bottom: 8,
                      child: GestureDetector(
                        onTap: widget.onPlayTap,
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 150),
                          opacity: _pressed ? 1 : 0.94,
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: p.isDark
                                  ? const Color(0xCC1C1C1E)
                                  : const Color(0xEBFFFFFF),
                              border: Border.all(color: p.border),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x26000000),
                                  blurRadius: 8,
                                  offset: Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Icon(
                              CupertinoIcons.play_fill,
                              size: 14,
                              color: p.accent,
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
