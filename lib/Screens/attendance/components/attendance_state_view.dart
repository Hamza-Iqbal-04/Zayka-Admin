import 'package:flutter/material.dart';
import '../../../theme/app_theme_tokens.dart';

/// Reusable state illustration widget for loading, empty, and error views in the attendance screens.
class AttendanceStateView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final bool showLoader;

  const AttendanceStateView({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.showLoader = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Icon(icon, size: 36, color: colors.primary),
              ),
              const SizedBox(height: 20),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.hintColor,
                  height: 1.5,
                ),
              ),
              if (showLoader) ...[
                const SizedBox(height: 20),
                CircularProgressIndicator(color: colors.primary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
