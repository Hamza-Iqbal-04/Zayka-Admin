import 'package:flutter/material.dart';

/// ─────────────────────────────────────────────────────────────────────────────
/// AppScreenHeader
///
/// The single, canonical page-header for every large-screen admin module.
/// Mirrors the Dashboard reference design exactly:
///   • 4 × 28 px primary-colour accent bar on the left of the title
///   • Title  : 26 px, w800, letterSpacing −0.5
///   • Subtitle: 13 px, secondary colour, left-padded 16 px
///   • Sticky container: card surface, bottom border + shadow
///   • Padding: horizontal 32, vertical 20
/// ─────────────────────────────────────────────────────────────────────────────
class AppScreenHeader extends StatelessWidget {
  const AppScreenHeader({
    super.key,
    required this.title,
    required this.subtitle,
    this.actions = const [],
    this.bottomContent,
  });

  final String title;
  final String subtitle;

  /// Buttons / chips shown on the trailing (right) side of the header.
  final List<Widget> actions;

  /// Optional widget rendered below the title row (e.g. tab-pills).
  final Widget? bottomContent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;

    final Color surface =
        isDark ? const Color(0xFF101010) : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white;
    final Color borderColor =
        isDark ? Colors.white.withOpacity(0.08) : Colors.black.withOpacity(0.07);
    final Color titleColor =
        isDark ? const Color(0xFFE8E6F0) : const Color(0xFF1A1A2E);
    final Color subtitleColor =
        isDark ? const Color(0xFF9E97AE) : const Color(0xFF6B7280);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 20),
      decoration: BoxDecoration(
        color: surface,
        border: Border(
          bottom: BorderSide(color: borderColor, width: 1),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.3 : 0.06),
            blurRadius: 12,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // ── Title row ───────────────────────────────────────────────
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Title + accent bar
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Purple accent bar
                        Container(
                          width: 4,
                          height: 28,
                          decoration: BoxDecoration(
                            color: primary,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            color: titleColor,
                            letterSpacing: -0.5,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Padding(
                      padding: const EdgeInsets.only(left: 16),
                      child: Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 13,
                          color: subtitleColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // ── Action buttons ──────────────────────────────────────
              if (actions.isNotEmpty) ...[
                const SizedBox(width: 16),
                Wrap(
                  spacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ],
            ],
          ),
          // ── Optional bottom slot (e.g. tab bar) ─────────────────────
          if (bottomContent != null) ...[
            const SizedBox(height: 16),
            bottomContent!,
          ],
        ],
      ),
    );
  }
}

/// ─────────────────────────────────────────────────────────────────────────────
/// AppHeaderButton
///
/// Standard outlined action button used in headers across every screen.
/// Outlined (default) or filled (primary) variant.
/// ─────────────────────────────────────────────────────────────────────────────
class AppHeaderButton extends StatelessWidget {
  const AppHeaderButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.filled = false,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// If true, renders with a solid primary background.
  final bool filled;

  /// If true, renders with a red accent (destructive actions).
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = danger ? Colors.redAccent : theme.colorScheme.primary;

    final Color bg = filled
        ? primary
        : (isDark ? Colors.white.withOpacity(0.05) : const Color(0xFFF0EEF8));
    final Color fg = filled ? Colors.white : primary;
    final Color border =
        filled ? Colors.transparent : primary.withOpacity(isDark ? 0.4 : 0.25);

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: border),
            boxShadow: filled
                ? [
                    BoxShadow(
                      color: primary.withOpacity(0.25),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    )
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
