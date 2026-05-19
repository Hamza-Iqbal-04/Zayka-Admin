import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

class AppCachedImage extends StatelessWidget {
  final String? imageUrl;
  final double? width;
  final double? height;
  final BoxFit fit;
  final BorderRadius? borderRadius;
  final IconData fallbackIcon;
  final Color? fallbackColor;
  final Color? backgroundColor;
  final double fallbackIconSize;

  const AppCachedImage({
    super.key,
    required this.imageUrl,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.fallbackIcon = Icons.image_not_supported_rounded,
    this.fallbackColor,
    this.backgroundColor,
    this.fallbackIconSize = 22,
  });

  @override
  Widget build(BuildContext context) {
    final url = imageUrl?.trim() ?? '';
    final bg = backgroundColor ??
        Theme.of(context).colorScheme.primary.withValues(alpha: 0.08);
    final iconColor = fallbackColor ?? Theme.of(context).colorScheme.primary;

    Widget child;
    if (url.isEmpty || !_looksLikeNetworkImage(url)) {
      child = _fallback(bg, iconColor);
    } else {
      child = CachedNetworkImage(
        imageUrl: url,
        width: width,
        height: height,
        fit: fit,
        memCacheWidth:
            width == null || !width!.isFinite ? null : (width! * 2).round(),
        memCacheHeight:
            height == null || !height!.isFinite ? null : (height! * 2).round(),
        fadeInDuration: const Duration(milliseconds: 160),
        fadeOutDuration: const Duration(milliseconds: 80),
        placeholder: (_, __) => _placeholder(bg),
        errorWidget: (_, __, ___) => _fallback(bg, iconColor),
      );
    }

    if (borderRadius != null) {
      child = ClipRRect(borderRadius: borderRadius!, child: child);
    }

    return SizedBox(width: width, height: height, child: child);
  }

  bool _looksLikeNetworkImage(String url) {
    final lower = url.toLowerCase();
    if (lower.startsWith('<!doctype') ||
        lower.startsWith('<html') ||
        lower.startsWith('data:text/html')) {
      return false;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return false;
    }
    final path = uri.path.toLowerCase();
    return !path.endsWith('.html') && !path.endsWith('.htm');
  }

  Widget _placeholder(Color bg) {
    return Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      color: bg,
      child: SizedBox(
        width: fallbackIconSize,
        height: fallbackIconSize,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: Colors.white.withValues(alpha: 0.7),
        ),
      ),
    );
  }

  Widget _fallback(Color bg, Color iconColor) {
    return Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      color: bg,
      child: Icon(fallbackIcon, color: iconColor, size: fallbackIconSize),
    );
  }
}
