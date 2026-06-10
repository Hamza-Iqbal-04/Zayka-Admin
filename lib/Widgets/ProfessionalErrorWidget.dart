import 'package:flutter/material.dart';

class ProfessionalErrorWidget extends StatelessWidget {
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
                        icon,
                        size: iconSize,
                        color: colors.error,
                      ),
                    ),
                    SizedBox(height: compact ? 10 : 16),
                    Text(
                      title,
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
                      message,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: compact ? 12 : null,
                        color: colors.onSurfaceVariant,
                        height: 1.35,
                      ),
                      maxLines: compact ? 3 : 5,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                    if (onRetry != null) ...[
                      SizedBox(height: compact ? 12 : 18),
                      FilledButton.icon(
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh, size: 17),
                        label: const Text('Retry'),
                        style: FilledButton.styleFrom(
                          backgroundColor: colors.error,
                          foregroundColor: colors.onError,
                        ),
                      ),
                    ],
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
