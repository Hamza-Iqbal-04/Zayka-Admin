import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

class HolidayClosuresCard extends StatelessWidget {
  final List<Map<String, dynamic>> holidays;
  final VoidCallback onAddHoliday;
  final ValueChanged<int> onDeleteHoliday;
  final ValueChanged<int> onEditHoliday;
  final VoidCallback? onViewAll;

  const HolidayClosuresCard({
    super.key,
    required this.holidays,
    required this.onAddHoliday,
    required this.onDeleteHoliday,
    required this.onEditHoliday,
    this.onViewAll,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;

    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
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

    // Pre-sort holidays chronologically before building the widget tree
    final sortedHolidays = List<Map<String, dynamic>>.from(holidays);
    sortedHolidays.sort((a, b) {
      final dateA = DateTime.tryParse(a['date']?.toString() ?? '');
      final dateB = DateTime.tryParse(b['date']?.toString() ?? '');
      if (dateA == null && dateB == null) return 0;
      if (dateA == null) return 1;
      if (dateB == null) return -1;
      return dateA.compareTo(dateB);
    });

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Icon(Icons.event_busy, color: primary, size: 20),
                  const SizedBox(width: 12),
                  Text(
                    'HOLIDAY CLOSURES',
                    style: textTheme.labelSmall?.copyWith(
                      color: theme.textTheme.bodyLarge?.color,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2,
                    ),
                  ),
                ],
              ),
              if (onViewAll != null)
                TextButton(
                  onPressed: onViewAll,
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    'View All',
                    style: textTheme.labelSmall?.copyWith(
                      color: primary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 24),
          if (holidays.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text(
                  'No holiday closures scheduled',
                  style: textTheme.bodySmall?.copyWith(color: theme.hintColor),
                ),
              ),
            )
          else
            ...sortedHolidays.map((holiday) {
              final originalIndex = holidays.indexOf(holiday);
              final dateStr = holiday['date']?.toString();
              final date = dateStr != null
                  ? DateTime.tryParse(dateStr) ?? DateTime.now()
                  : DateTime.now();
              final slotList = List<Map<String, dynamic>>.from(
                  holiday['slots'] ?? const []);
              final hoursLabel = holiday['forceOpen'] == true ||
                      holiday['isOpenAllDay'] == true
                  ? 'OPEN ALL DAY'
                  : slotList.isNotEmpty
                      ? '${slotList.first['open']} - ${slotList.first['close']}'
                      : null;

              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: innerBoxBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: glassBorder),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.white.withOpacity(0.05)
                              : Colors.white,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: glassBorder),
                        ),
                        child: Column(
                          children: [
                            Text(
                              DateFormat('MMM').format(date).toUpperCase(),
                              style: textTheme.labelSmall?.copyWith(
                                color: theme.hintColor,
                                fontWeight: FontWeight.bold,
                                fontSize: 8,
                              ),
                            ),
                            Text(
                              DateFormat('dd').format(date),
                              style: textTheme.titleMedium?.copyWith(
                                color: theme.textTheme.bodyLarge?.color,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              holiday['name'] ?? 'Holiday',
                              style: textTheme.bodySmall?.copyWith(
                                color: theme.textTheme.bodyLarge?.color,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              (holiday['type'] ?? 'Fully Closed').toUpperCase(),
                              style: textTheme.labelSmall?.copyWith(
                                color: const Color(0xFFef4444),
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.5,
                              ),
                            ),
                            if (hoursLabel != null)
                              Text(
                                hoursLabel,
                                style: textTheme.labelSmall?.copyWith(
                                  color: theme.hintColor,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => onEditHoliday(originalIndex),
                        icon:
                            Icon(Icons.edit, color: theme.hintColor, size: 14),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        onPressed: () => onDeleteHoliday(originalIndex),
                        icon: const Icon(Icons.delete_outline,
                            color: Color(0xFFef4444), size: 14),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                      ),
                    ],
                  ),
                ),
              );
            }),
          const SizedBox(height: 12),
          InkWell(
            onTap: onAddHoliday,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              height: 52,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color: glassBorder,
                    style: BorderStyle.solid,
                    width: 2),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.add_circle, color: theme.hintColor, size: 16),
                  const SizedBox(width: 8),
                  Text(
                    'ADD EXCEPTION DATE',
                    style: textTheme.labelSmall?.copyWith(
                      color: theme.hintColor,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
