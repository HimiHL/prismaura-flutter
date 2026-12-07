import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';

import '../services/artwork_disk_cache.dart';
import '../theme/aurora_themes.dart';
import 'prism_ui.dart';

/// Normalizes artwork URLs across platforms to avoid watermarked/oversized originals
/// that waste weak-network bandwidth.
String cleanArtworkUrl(String? url) {
  var clean = url?.trim() ?? '';
  if (clean.startsWith('//')) clean = 'https:$clean';
  if (clean.isEmpty) return clean;

  // NetEase: reject watermarked `imageView` and cap huge originals to 400x400.
  if (clean.contains('music.126.net/')) {
    final qIdx = clean.indexOf('?');
    if (clean.contains('imageView=') || qIdx < 0) {
      final base = qIdx > 0 ? clean.substring(0, qIdx) : clean;
      clean = '$base?param=400y400';
    }
  } else if (clean.contains('y.gtimg.cn/music/photo_new/')) {
    // QQ Music: downsize 800/1200 originals to crisp 500x500 (~4x smaller).
    clean = clean
        .replaceAll('T002R1200x1200M000', 'T002R500x500M000')
        .replaceAll('T002R800x800M000', 'T002R500x500M000');
  } else if (clean.contains('hdslb.com/') && !clean.contains('@')) {
    // Bilibili: request 400x400 webp thumbnail instead of multi-MB PNG/JPG.
    clean = '$clean@400w_400h_1c.webp';
  }
  return clean;
}

Map<String, String>? artworkRequestHeaders(String url) {
  if (url.contains('126.net') || url.contains('163.com')) {
    return const {'Referer': 'https://music.163.com/'};
  }
  return null;
}

class ArtworkImage extends StatefulWidget {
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
  State<ArtworkImage> createState() => _ArtworkImageState();
}

class _ArtworkImageState extends State<ArtworkImage> {
  String _cleanUrl = '';
  File? _file;

  @override
  void initState() {
    super.initState();
    _resolve(widget.url);
  }

  @override
  void didUpdateWidget(covariant ArtworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _resolve(widget.url);
    }
  }

  void _resolve(String? rawUrl) {
    final clean = cleanArtworkUrl(rawUrl);
    if (clean == _cleanUrl && _file != null) return;
    _cleanUrl = clean;
    if (!clean.startsWith('http')) {
      _file = null;
      return;
    }
    final syncHit = ArtworkDiskCache.instance.getCachedFileSync(clean);
    if (syncHit != null) {
      _file = syncHit;
      return;
    }
    _file = null;
    final targetUrl = clean;
    unawaited(
      ArtworkDiskCache.instance.getOrFetch(targetUrl).then((file) {
        if (!mounted || _cleanUrl != targetUrl || file == null) return;
        setState(() => _file = file);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = PrismPalette.of(context);
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.5);
    final decodePx = (widget.size * dpr).round().clamp(48, 800);
    final file = _file;

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: file != null
            ? Image.file(
                file,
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
          size: widget.size * 0.42,
          color: p.textPrimary.withValues(alpha: 0.45),
        ),
      );
}

/// Low-resolution blurred artwork background that reuses [ArtworkDiskCache]
/// instead of firing a duplicate network request.
class CachedArtworkBackdrop extends StatefulWidget {
  const CachedArtworkBackdrop({super.key, required this.url});

  final String? url;

  @override
  State<CachedArtworkBackdrop> createState() => _CachedArtworkBackdropState();
}

class _CachedArtworkBackdropState extends State<CachedArtworkBackdrop> {
  String _cleanUrl = '';
  File? _file;

  @override
  void initState() {
    super.initState();
    _resolve(widget.url);
  }

  @override
  void didUpdateWidget(covariant CachedArtworkBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _resolve(widget.url);
    }
  }

  void _resolve(String? rawUrl) {
    final clean = cleanArtworkUrl(rawUrl);
    if (clean == _cleanUrl && _file != null) return;
    _cleanUrl = clean;
    if (!clean.startsWith('http')) {
      _file = null;
      return;
    }
    final syncHit = ArtworkDiskCache.instance.getCachedFileSync(clean);
    if (syncHit != null) {
      _file = syncHit;
      return;
    }
    _file = null;
    final targetUrl = clean;
    unawaited(
      ArtworkDiskCache.instance.getOrFetch(targetUrl).then((file) {
        if (!mounted || _cleanUrl != targetUrl || file == null) return;
        setState(() => _file = file);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final file = _file;
    if (file == null) return const SizedBox.shrink();
    return Image.file(
      file,
      cacheWidth: 160,
      gaplessPlayback: true,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
    );
  }
}
