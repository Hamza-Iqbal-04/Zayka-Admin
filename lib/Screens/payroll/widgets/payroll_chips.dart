import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../theme/app_theme_tokens.dart';

/// Reusable financial chip for gross, net, base, allowances, deductions.
class PayrollInfoChip extends StatelessWidget {
  final String label;
  final double amount;
  final String cur;
  final bool isNegative;

  static final NumberFormat _formatter = NumberFormat('#,##0.00');

  const PayrollInfoChip(
    this.label,
    this.amount,
    this.cur, {
    super.key,
    this.isNegative = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final accent = isNegative ? colors.danger : colors.info;
    return Container(
      constraints: const BoxConstraints(maxWidth: 220),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      child: Text(
        '$label: ${isNegative ? '-' : '+'}$cur ${_formatter.format(amount.abs())}',
        style: TextStyle(
          fontSize: 10,
          color: accent,
          fontWeight: FontWeight.w500,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// Reusable text chip for status items like late minutes, absent days, leave days.
class PayrollTextInfoChip extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const PayrollTextInfoChip(
    this.label,
    this.value, {
    super.key,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 180),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Text(
        '$label: $value',
        style: TextStyle(
          fontSize: 10,
          color: color,
          fontWeight: FontWeight.w600,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// Reusable status badge used in payroll run control bar and summary footers.
class PayrollRunStatusBadge extends StatelessWidget {
  final IconData? icon;
  final String label;
  final Color color;

  const PayrollRunStatusBadge({
    super.key,
    this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 240),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.22)),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w700,
            fontSize: 11,
          ),
        ),
      ),
    );
  }
}

/// Readiness item descriptor model.
class PayrollReadinessItem {
  final IconData? icon;
  final String label;
  final String value;

  const PayrollReadinessItem({
    this.icon,
    required this.label,
    required this.value,
  });
}

/// Chip displaying readiness property.
class PayrollReadinessChip extends StatelessWidget {
  final PayrollReadinessItem item;
  final AppThemeColors colors;

  const PayrollReadinessChip({
    super.key,
    required this.item,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 260),
      child: RichText(
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        text: TextSpan(
          style: TextStyle(
            color: colors.textMuted,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
          children: [
            TextSpan(text: '${item.label}: '),
            TextSpan(
              text: item.value,
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Readiness strip bar at the bottom of the payroll control panel.
class PayrollReadinessStrip extends StatelessWidget {
  final AppThemeColors colors;
  final String branchLabel;
  final int branchCount;
  final String currency;
  final bool configReady;
  final DateTime? computedAt;

  const PayrollReadinessStrip({
    super.key,
    required this.colors,
    required this.branchLabel,
    required this.branchCount,
    required this.currency,
    required this.configReady,
    required this.computedAt,
  });

  @override
  Widget build(BuildContext context) {
    final items = [
      PayrollReadinessItem(
        icon: Icons.account_tree_rounded,
        label: 'Scope',
        value: branchCount == 0 ? branchLabel : '$branchCount branch scope',
      ),
      PayrollReadinessItem(
        icon: Icons.rule_folder_rounded,
        label: 'Rules',
        value: configReady ? '$currency configured' : 'Checking setup',
      ),
      const PayrollReadinessItem(
        icon: Icons.fact_check_rounded,
        label: 'Attendance',
        value: 'Live records used on compute',
      ),
      PayrollReadinessItem(
        icon: Icons.schedule_rounded,
        label: 'Preview',
        value: computedAt == null
            ? 'Not computed yet'
            : 'Computed ${DateFormat('MMM dd, HH:mm').format(computedAt!)}',
      ),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        children: [
          for (final item in items)
            PayrollReadinessChip(
              item: item,
              colors: colors,
            ),
        ],
      ),
    );
  }
}

/// History pill badge widget.
class PayrollHistoryPill extends StatelessWidget {
  final IconData? icon;
  final String label;
  final Color color;

  const PayrollHistoryPill({
    super.key,
    this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.20)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: colors.textPrimary,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Adjustment info pill widget.
class PayrollAdjustmentInfoPill extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const PayrollAdjustmentInfoPill({
    super.key,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label: ',
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 11,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }
}

/// Rules health pill widget used in settings tab.
class PayrollRulesHealthPill extends StatelessWidget {
  final IconData? icon;
  final String label;
  final String value;
  final Color color;

  const PayrollRulesHealthPill({
    super.key,
    this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: RichText(
        text: TextSpan(
          style: TextStyle(
            color: colors.textMuted,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
          children: [
            TextSpan(text: '$label: '),
            TextSpan(
              text: value,
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Utility function to format staff name into 2-letter initials.
String payrollInitials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  final meaningful = parts
      .where((p) => !RegExp(r'^(dr|mr|ms|mrs|engr|prof)\.?$', caseSensitive: false).hasMatch(p))
      .toList();
  final source = meaningful.isNotEmpty ? meaningful : parts;
  final inits = source.take(2).map((p) => p[0].toUpperCase()).join();
  return inits.isEmpty ? '?' : inits;
}
