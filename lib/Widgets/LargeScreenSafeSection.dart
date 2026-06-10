import 'package:flutter/material.dart';

import 'LargeScreenErrorState.dart';

class LargeScreenSafeSection extends StatelessWidget {
  const LargeScreenSafeSection({
    super.key,
    required this.source,
    required this.title,
    required this.childBuilder,
    this.message =
        'This section could not update safely. Refresh the page to try again.',
    this.compact = true,
    this.actionLabel = 'Retry',
    this.onRetry,
  });

  final String source;
  final String title;
  final String message;
  final Widget Function() childBuilder;
  final bool compact;
  final String actionLabel;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    try {
      return childBuilder();
    } catch (error, stack) {
      LargeScreenErrorState.logTechnical(source, error, stack);
      return LargeScreenErrorState(
        title: title,
        message: message,
        source: source,
        error: error,
        compact: compact,
        actionLabel: actionLabel,
        onRetry: onRetry,
      );
    }
  }
}
