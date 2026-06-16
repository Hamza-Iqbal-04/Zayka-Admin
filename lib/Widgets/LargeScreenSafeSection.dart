import 'package:flutter/material.dart';

import 'LargeScreenErrorState.dart';

/// A safe section wrapper that catches synchronous build-time exceptions
/// and shows a friendly error state with retry capability.
///
/// Unlike a plain try/catch in a StatelessWidget.build(), this StatefulWidget
/// correctly stores the error in state so it can be cleared via retry.
/// It also resets automatically when the [source] identifier changes
/// (e.g., when the user switches dashboard tabs).
class LargeScreenSafeSection extends StatefulWidget {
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
    this.fallbackBuilder,
  });

  final String source;
  final String title;
  final String message;
  final Widget Function() childBuilder;
  final bool compact;
  final String actionLabel;
  final VoidCallback? onRetry;
  final Widget Function(Object error, StackTrace stack)? fallbackBuilder;

  @override
  State<LargeScreenSafeSection> createState() =>
      _LargeScreenSafeSectionState();
}

class _LargeScreenSafeSectionState extends State<LargeScreenSafeSection> {
  bool _hasError = false;
  Object? _capturedError;
  StackTrace? _capturedStack;

  @override
  void didUpdateWidget(covariant LargeScreenSafeSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Automatically reset the error when the section identity changes
    // (e.g., dashboard tab switch, account switch).
    if (oldWidget.source != widget.source && _hasError) {
      _clearError();
    }
  }

  void _clearError() {
    if (!mounted) return;
    setState(() {
      _hasError = false;
      _capturedError = null;
      _capturedStack = null;
    });
  }

  void _handleRetry() {
    _clearError();
    widget.onRetry?.call();
  }

  void _scheduleErrorState(Object error, StackTrace stack) {
    // Must schedule after frame to avoid setState-in-build violations.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_hasError) {
        setState(() {
          _hasError = true;
          _capturedError = error;
          _capturedStack = stack;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    // Show stored error state (can recover via retry)
    if (_hasError) {
      final customFallback = widget.fallbackBuilder;
      final err = _capturedError;
      final stk = _capturedStack;
      if (customFallback != null && err != null && stk != null) {
        return customFallback(err, stk);
      }
      return LargeScreenErrorState(
        title: widget.title,
        message: widget.message,
        source: widget.source,
        error: _capturedError,
        compact: widget.compact,
        actionLabel: widget.actionLabel,
        onRetry: _handleRetry,
      );
    }

    // Attempt to build the child widget
    try {
      return widget.childBuilder();
    } catch (error, stack) {
      LargeScreenErrorState.logTechnical(widget.source, error, stack);
      // Schedule error state update for next frame to avoid setState-in-build
      _scheduleErrorState(error, stack);
      // Return a safe fallback for this frame
      final customFallback = widget.fallbackBuilder;
      if (customFallback != null) {
        return customFallback(error, stack);
      }
      return LargeScreenErrorState(
        title: widget.title,
        message: widget.message,
        source: widget.source,
        error: error,
        compact: widget.compact,
        actionLabel: widget.actionLabel,
        onRetry: _handleRetry,
      );
    }
  }
}
