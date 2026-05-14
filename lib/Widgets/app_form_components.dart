import 'package:flutter/material.dart';

import '../theme/app_theme_tokens.dart';

class AppFormStyles {
  const AppFormStyles._();

  static InputDecoration inputDecoration(
    BuildContext context, {
    required String label,
    String? hint,
    String? helperText,
    IconData? icon,
    Widget? prefixIcon,
    Widget? suffixIcon,
    String? prefixText,
    EdgeInsetsGeometry? contentPadding,
  }) {
    final colors = context.appColors;
    final effectivePrefixIcon = prefixIcon ??
        (icon == null
            ? null
            : Icon(
                icon,
                color: colors.primary.withValues(alpha: 0.72),
                size: 20,
              ));

    return InputDecoration(
      labelText: label,
      hintText: hint,
      helperText: helperText,
      prefixText: prefixText,
      prefixStyle: TextStyle(
        color: colors.textSecondary,
        fontWeight: FontWeight.w700,
      ),
      prefixIcon: effectivePrefixIcon,
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: colors.surfaceSubtle,
      labelStyle: TextStyle(color: colors.textSecondary),
      hintStyle: TextStyle(color: colors.textMuted),
      helperStyle: TextStyle(color: colors.textMuted),
      errorStyle: TextStyle(color: colors.danger),
      contentPadding: contentPadding ??
          const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.primary, width: 1.6),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.danger, width: 1.2),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.danger, width: 1.6),
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border.withValues(alpha: 0.75)),
      ),
    );
  }

  static ButtonStyle primaryButton(BuildContext context) {
    final colors = context.appColors;
    return ElevatedButton.styleFrom(
      backgroundColor: colors.primary,
      foregroundColor: AppThemeColors.readableOn(colors.primary),
      disabledBackgroundColor: colors.surfaceSubtle,
      disabledForegroundColor: colors.textMuted,
      elevation: 0,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  static ButtonStyle dangerButton(BuildContext context) {
    final colors = context.appColors;
    return ElevatedButton.styleFrom(
      backgroundColor: colors.danger,
      foregroundColor: AppThemeColors.readableOn(colors.danger),
      disabledBackgroundColor: colors.surfaceSubtle,
      disabledForegroundColor: colors.textMuted,
      elevation: 0,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  static ButtonStyle warningButton(BuildContext context) {
    final colors = context.appColors;
    return ElevatedButton.styleFrom(
      backgroundColor: colors.warning,
      foregroundColor: AppThemeColors.readableOn(colors.warning),
      disabledBackgroundColor: colors.surfaceSubtle,
      disabledForegroundColor: colors.textMuted,
      elevation: 0,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  static ButtonStyle outlineButton(BuildContext context) {
    final colors = context.appColors;
    return OutlinedButton.styleFrom(
      foregroundColor: colors.textPrimary,
      disabledForegroundColor: colors.textMuted,
      side: BorderSide(color: colors.borderStrong),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }
}

class AppFormDialogScaffold extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget child;
  final List<Widget> actions;
  final bool isBusy;
  final double maxWidth;
  final double maxHeight;
  final VoidCallback? onClose;

  const AppFormDialogScaffold({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    required this.child,
    this.actions = const [],
    this.isBusy = false,
    this.maxWidth = 720,
    this.maxHeight = 820,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final screen = MediaQuery.sizeOf(context);
    final width = screen.width < maxWidth + 48 ? screen.width - 32 : maxWidth;
    final height =
        screen.height < maxHeight + 48 ? screen.height - 32 : maxHeight;

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: colors.border),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: width.clamp(320.0, maxWidth).toDouble(),
          maxHeight: height.clamp(420.0, maxHeight).toDouble(),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: Stack(
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _AppFormHeader(
                    title: title,
                    subtitle: subtitle,
                    icon: icon,
                    onClose: isBusy ? null : onClose,
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: child,
                    ),
                  ),
                  if (actions.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: colors.surfaceRaised,
                        border: Border(top: BorderSide(color: colors.border)),
                      ),
                      child: Row(
                        children: actions,
                      ),
                    ),
                ],
              ),
              if (isBusy)
                Positioned.fill(
                  child: Container(
                    color: colors.surface.withValues(alpha: 0.58),
                    child: Center(
                      child: CircularProgressIndicator(color: colors.primary),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AppFormHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData? icon;
  final VoidCallback? onClose;

  const _AppFormHeader({
    required this.title,
    this.subtitle,
    this.icon,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 20, 16, 18),
      decoration: BoxDecoration(
        color: colors.surfaceRaised,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          if (icon != null) ...[
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
                border:
                    Border.all(color: colors.primary.withValues(alpha: 0.2)),
              ),
              child: Icon(icon, color: colors.primary, size: 24),
            ),
            const SizedBox(width: 14),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w800,
                      ),
                ),
                if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    subtitle!,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded),
            color: colors.textSecondary,
            tooltip: 'Close',
          ),
        ],
      ),
    );
  }
}

class AppFormSectionTitle extends StatelessWidget {
  final String title;
  final IconData? icon;

  const AppFormSectionTitle(this.title, {super.key, this.icon});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Row(
      children: [
        if (icon != null) ...[
          Icon(icon, size: 18, color: colors.primary),
          const SizedBox(width: 8),
        ],
        Text(
          title,
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w800,
            fontSize: 14,
          ),
        ),
      ],
    );
  }
}

class AppFormInfoBanner extends StatelessWidget {
  final String message;
  final IconData icon;
  final Color? color;
  final Widget? action;

  const AppFormInfoBanner({
    super.key,
    required this.message,
    this.icon = Icons.info_outline_rounded,
    this.color,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final accent = color ?? colors.info;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: accent),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          if (action != null) ...[
            const SizedBox(height: 12),
            action!,
          ],
        ],
      ),
    );
  }
}

class AppFormReadonlyTile extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;

  const AppFormReadonlyTile({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: colors.textMuted),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                    color: colors.textMuted,
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
