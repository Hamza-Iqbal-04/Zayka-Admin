import 'package:flutter/material.dart';

class SafeNetworkAvatar extends StatelessWidget {
  final String? imageUrl;
  final double radius;
  final IconData icon;
  final Color? iconColor;
  final Color? backgroundColor;
  final String? fallbackText;

  const SafeNetworkAvatar({
    super.key,
    required this.imageUrl,
    required this.radius,
    this.icon = Icons.person,
    this.iconColor,
    this.backgroundColor,
    this.fallbackText,
  });

  @override
  Widget build(BuildContext context) {
    final url = imageUrl?.trim() ?? '';
    final bg = backgroundColor ??
        Theme.of(context).colorScheme.surfaceContainerHighest;
    final initials = (fallbackText ?? '').trim();
    final initialsText =
        initials.runes.take(2).map(String.fromCharCode).join().toUpperCase();
    final fallback = Container(
      width: radius * 2,
      height: radius * 2,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Center(
        child: initialsText.isNotEmpty
            ? Text(
                initialsText,
                style: TextStyle(
                  color: iconColor ?? Theme.of(context).colorScheme.primary,
                  fontSize: radius * 0.62,
                  fontWeight: FontWeight.w800,
                ),
              )
            : Icon(
                icon,
                size: radius * 0.95,
                color: iconColor ?? Theme.of(context).dividerColor,
              ),
      ),
    );

    final uri = Uri.tryParse(url);
    if (url.isEmpty || uri == null || !uri.hasScheme) {
      return fallback;
    }

    return ClipOval(
      child: Image.network(
        url,
        width: radius * 2,
        height: radius * 2,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return fallback;
        },
        errorBuilder: (context, error, stackTrace) => fallback,
      ),
    );
  }
}
