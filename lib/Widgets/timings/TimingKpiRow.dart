import 'package:flutter/material.dart';

class TimingKpiRow extends StatelessWidget {
  final String projectedLaborCost;
  final String laborEfficiency;
  final int shiftConflicts;
  final int scheduleCoverage;

  const TimingKpiRow({
    super.key,
    required this.projectedLaborCost,
    required this.laborEfficiency,
    required this.shiftConflicts,
    required this.scheduleCoverage,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return Row(
      children: [
        _buildKpiCard(
          context: context,
          title: 'Projected Labor Cost',
          value: 'QAR $projectedLaborCost',
          subtitle: 'Estimated today',
          icon: Icons.payments,
          color: primary,
        ),
        const SizedBox(width: 24),
        _buildKpiCard(
          context: context,
          title: 'Labor Efficiency',
          value: '$laborEfficiency%',
          subtitle: 'Revenue vs Cost',
          icon: Icons.trending_up,
          color: Colors.blue,
        ),
        const SizedBox(width: 24),
        _buildKpiCard(
          context: context,
          title: 'Shift Conflicts',
          value: shiftConflicts.toString(),
          subtitle: 'Overlaps detected',
          icon: Icons.warning_amber_rounded,
          color: shiftConflicts > 0 ? Colors.orange : theme.hintColor,
        ),
        const SizedBox(width: 24),
        _buildKpiCard(
          context: context,
          title: 'Schedule Coverage',
          value: '$scheduleCoverage%',
          subtitle: 'Operational uptime',
          icon: Icons.verified_user,
          color: scheduleCoverage > 80 ? primary : Colors.orange,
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
                    style: textTheme.labelSmall?.copyWith(
                        color: theme.hintColor, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    value,
                    style: textTheme.headlineSmall?.copyWith(
                      color: theme.textTheme.bodyLarge?.color,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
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
