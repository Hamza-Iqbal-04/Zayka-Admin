import 'package:flutter/material.dart';

class TimingKpiRow extends StatelessWidget {
  final String projectedLaborCost;
  final String laborEfficiency;
  final int shiftConflicts;
  final int scheduleCoverage;
  final String? laborCostSubtitle;
  final String? efficiencySubtitle;
  final String? conflictsSubtitle;
  final String? coverageSubtitle;
  final String currency;

  const TimingKpiRow({
    super.key,
    required this.projectedLaborCost,
    required this.laborEfficiency,
    required this.shiftConflicts,
    required this.scheduleCoverage,
    this.laborCostSubtitle,
    this.efficiencySubtitle,
    this.conflictsSubtitle,
    this.coverageSubtitle,
    this.currency = 'QAR',
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    final efficiencyVal = int.tryParse(laborEfficiency) ?? 100;

    final Color efficiencyColor;
    final IconData efficiencyIcon;
    if (efficiencyVal >= 95 && efficiencyVal <= 105) {
      efficiencyColor = Colors.green;
      efficiencyIcon = Icons.check_circle_outline_rounded;
    } else if (efficiencyVal < 80) {
      efficiencyColor = Colors.redAccent;
      efficiencyIcon = Icons.warning_amber_rounded;
    } else if (efficiencyVal < 95) {
      efficiencyColor = Colors.orange;
      efficiencyIcon = Icons.trending_down_rounded;
    } else {
      // Overstaffed (> 105%)
      efficiencyColor = Colors.blue;
      efficiencyIcon = Icons.group_add_rounded;
    }

    final Color coverageColor = scheduleCoverage >= 85 ? Colors.teal : Colors.orange;

    return Row(
      children: [
        _buildKpiCard(
          context: context,
          title: 'Projected Labor Cost',
          value: '$currency $projectedLaborCost',
          subtitle: laborCostSubtitle ?? 'Estimated today',
          icon: Icons.payments_rounded,
          color: primary,
        ),
        const SizedBox(width: 24),
        _buildKpiCard(
          context: context,
          title: 'Staffing Fulfillment',
          value: '$laborEfficiency%',
          subtitle: efficiencySubtitle ?? 'Scheduled vs Required',
          icon: efficiencyIcon,
          color: efficiencyColor,
        ),
        const SizedBox(width: 24),
        _buildKpiCard(
          context: context,
          title: 'Shift Conflicts',
          value: shiftConflicts.toString(),
          subtitle: conflictsSubtitle ??
              (shiftConflicts > 0
                  ? '$shiftConflicts overlap(s) detected'
                  : 'All shifts conflict-free'),
          icon: shiftConflicts > 0
              ? Icons.warning_amber_rounded
              : Icons.check_circle_outline_rounded,
          color: shiftConflicts > 0 ? Colors.redAccent : Colors.green,
        ),
        const SizedBox(width: 24),
        _buildKpiCard(
          context: context,
          title: 'Schedule Coverage',
          value: '$scheduleCoverage%',
          subtitle: coverageSubtitle ?? 'Operating days coverage',
          icon: Icons.calendar_today_rounded,
          color: coverageColor,
        ),
      ],
    );
  }

  Widget _buildKpiCard({
    required BuildContext context,
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color color,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.4)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    final textTheme = theme.textTheme;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow,
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: color.withOpacity(isDark ? 0.2 : 0.1),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(icon, color: color, size: 24),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall?.copyWith(
                        color: theme.hintColor, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      value,
                      style: textTheme.headlineSmall?.copyWith(
                        color: theme.textTheme.bodyLarge?.color,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall
                        ?.copyWith(color: theme.hintColor.withOpacity(0.7), fontSize: 10),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
