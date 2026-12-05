import 'package:flutter/material.dart';

/// Reusable wrapper widget that constrains content to a sensible max width (default 1440px)
/// and centers it on ultra-wide / 4K monitors to prevent distorted stretched layouts.
class ContentMaxWidth extends StatelessWidget {
  final Widget child;
  final double maxWidth;

  const ContentMaxWidth({
    super.key,
    required this.child,
    this.maxWidth = 1440,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}
