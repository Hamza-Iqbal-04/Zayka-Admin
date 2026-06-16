import 'package:flutter/material.dart';

import '../theme/app_theme_tokens.dart';
import 'AppErrorDialog.dart';

class LargeScreenErrorState extends StatefulWidget {
  const LargeScreenErrorState({
    super.key,
    required this.title,
    required this.message,
    required this.source,
    this.error,
    this.icon = Icons.warning_amber_rounded,
    this.onRetry,
    this.actionLabel = 'Retry',
    this.compact = false,
  });

  final String title;
  final String message;
  final String source;
  final Object? error;
  final IconData icon;
  final VoidCallback? onRetry;
  final String actionLabel;
  final bool compact;

  static String safeMessage(
    Object? error, {
    required String fallback,
  }) {
    final friendly = AppErrorDialog.friendlyMessage(error);
    final normalized = friendly.toLowerCase();
    final looksTechnical = normalized.contains('exception') ||
        normalized.contains('cloud_firestore') ||
        normalized.contains('firebase') ||
        normalized.contains('package:') ||
        normalized.contains('stack trace') ||
        normalized.contains('null check') ||
        normalized.contains('type ') ||
        normalized.contains('index out of range') ||
        normalized.contains('assertion failed') ||
        normalized.contains('dart:') ||
        normalized.contains('[');

    if (friendly.trim().isEmpty || looksTechnical) return fallback;
    return friendly;
  }

  static void logTechnical(String source, Object? error, [StackTrace? stack]) {
    if (error == null) return;
    debugPrint('[LargeScreenErrorState][$source] $error');
    if (stack != null) {
      debugPrint('[LargeScreenErrorState][$source] $stack');
    }
  }

  @override
  State<LargeScreenErrorState> createState() => _LargeScreenErrorStateState();
}

class _LargeScreenErrorStateState extends State<LargeScreenErrorState> {
  Object? _lastLoggedError;

  @override
  void initState() {
    super.initState();
    _logIfNeeded();
  }

  @override
  void didUpdateWidget(covariant LargeScreenErrorState oldWidget) {
    super.didUpdateWidget(oldWidget);
    _logIfNeeded();
  }

  void _logIfNeeded() {
    if (widget.error == null || identical(widget.error, _lastLoggedError)) {
      return;
    }
    _lastLoggedError = widget.error;
    LargeScreenErrorState.logTechnical(widget.source, widget.error);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    final iconSize = widget.compact ? 24.0 : 42.0;
    final padding = widget.compact ? 14.0 : 24.0;

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.compact ? 360 : 540),
        child: Container(
          margin: EdgeInsets.all(widget.compact ? 8 : 20),
          padding: EdgeInsets.all(padding),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(widget.compact ? 16 : 24),
            border: Border.all(color: colors.border),
            boxShadow: colors.panelShadow(blur: widget.compact ? 14 : 22),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: iconSize + (widget.compact ? 18 : 22),
                height: iconSize + (widget.compact ? 18 : 22),
                decoration: BoxDecoration(
                  color: colors.danger.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  widget.icon,
                  color: colors.danger,
                  size: iconSize,
                ),
              ),
              SizedBox(height: widget.compact ? 10 : 18),
              Text(
                widget.title,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge?.copyWith(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w800,
                  fontSize: widget.compact ? 15 : null,
                ),
              ),
              SizedBox(height: widget.compact ? 6 : 8),
              Text(
                widget.message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.textSecondary,
                  fontSize: widget.compact ? 12 : null,
                  height: 1.35,
                ),
              ),
              if (widget.onRetry != null) ...[
                SizedBox(height: widget.compact ? 16 : 22),
                FilledButton.icon(
                  onPressed: widget.onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(widget.actionLabel),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
