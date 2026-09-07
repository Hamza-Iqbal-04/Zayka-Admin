import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../utils/web_reload.dart';

/// A professional error widget shown by [ErrorWidget.builder] when an uncaught
/// widget build exception occurs.
///
/// Shows a polished card with an icon, title, message, and optional retry
/// button. In production, it auto-schedules a rebuild attempt after a short
/// delay so transient errors (e.g., during account switching or auth token
/// refresh) recover without user interaction.
class ProfessionalErrorWidget extends StatefulWidget {
  final String title;
  final String message;
  final IconData icon;
  final VoidCallback? onRetry;

  const ProfessionalErrorWidget({
    super.key,
    required this.title,
    required this.message,
    this.icon = Icons.error_outline,
    this.onRetry,
  });

  @override
  State<ProfessionalErrorWidget> createState() =>
      _ProfessionalErrorWidgetState();
}

class _ProfessionalErrorWidgetState extends State<ProfessionalErrorWidget> {
  Timer? _autoRetryTimer;
  int _retryCount = 0;
  static const int _maxAutoRetries = 3;
  static const Duration _autoRetryDelay = Duration(seconds: 4);

  @override
  void initState() {
    super.initState();
    _scheduleAutoRetry();
  }

  @override
  void dispose() {
    _autoRetryTimer?.cancel();
    super.dispose();
  }

  void _scheduleAutoRetry() {
    if (_retryCount >= _maxAutoRetries) return;
    _autoRetryTimer?.cancel();
    _autoRetryTimer = Timer(_autoRetryDelay, () {
      if (!mounted) return;
      _retryCount++;
      // Force a rebuild of the parent by calling setState.
      // The ErrorWidget will be replaced if the parent's build now succeeds.
      setState(() {});
    });
  }

  void _forceRebuildAncestors() {
    try {
      int count = 0;
      context.visitAncestorElements((element) {
        element.markNeedsBuild();
        count++;
        return count < 25;
      });
    } catch (_) {}
  }

  void _manualRetry() {
    _retryCount = 0;
    _scheduleAutoRetry();
    widget.onRetry?.call();
    _forceRebuildAncestors();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact =
            constraints.maxWidth < 420 || constraints.maxHeight < 280;
        final iconSize = compact ? 22.0 : 38.0;
        final panelPadding = compact ? 12.0 : 20.0;

        return Container(
          color: compact
              ? Colors.transparent
              : colors.surfaceContainerHighest.withValues(alpha: 0.35),
          alignment: Alignment.center,
          padding: EdgeInsets.all(compact ? 8 : 20),
          child: SingleChildScrollView(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Container(
                padding: EdgeInsets.all(panelPadding),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(compact ? 14 : 20),
                  border: Border.all(
                    color: colors.outlineVariant.withValues(alpha: 0.65),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: colors.shadow.withValues(alpha: 0.12),
                      blurRadius: compact ? 10 : 22,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: iconSize + 18,
                      height: iconSize + 18,
                      decoration: BoxDecoration(
                        color: colors.error.withValues(alpha: 0.10),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        widget.icon,
                        size: iconSize,
                        color: colors.error,
                      ),
                    ),
                    SizedBox(height: compact ? 10 : 16),
                    Text(
                      widget.title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontSize: compact ? 14 : null,
                        fontWeight: FontWeight.w800,
                        color: colors.onSurface,
                      ),
                      maxLines: compact ? 2 : 3,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                    SizedBox(height: compact ? 6 : 10),
                    Text(
                      widget.message,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: compact ? 12 : null,
                        color: colors.onSurfaceVariant,
                        height: 1.35,
                      ),
                      maxLines: compact ? 3 : 5,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                    SizedBox(height: compact ? 12 : 18),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.icon(
                          onPressed: _manualRetry,
                          icon: const Icon(Icons.refresh, size: 17),
                          label: const Text('Refresh'),
                          style: FilledButton.styleFrom(
                            backgroundColor: colors.error,
                            foregroundColor: colors.onError,
                          ),
                        ),
                        if (Navigator.of(context).canPop())
                          OutlinedButton.icon(
                            onPressed: () => Navigator.of(context).maybePop(),
                            icon: const Icon(Icons.close, size: 17),
                            label: const Text('Close'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: colors.onSurface,
                            ),
                          ),
                        if (kIsWeb)
                          TextButton.icon(
                            onPressed: () => reloadWebApp(),
                            icon: const Icon(Icons.sync, size: 16),
                            label: const Text('Reload Page'),
                            style: TextButton.styleFrom(
                              foregroundColor: colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
