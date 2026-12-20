import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

class WeeklyScheduleGrid extends StatelessWidget {
  final Map<String, List<Map<String, dynamic>>>
      schedule; // Day -> List of shifts
  final Map<String, bool> dayStatus; // Day -> IsOpen
  final ValueChanged<String> onAddShift; // Day
  final Function(String, int) onDeleteShift; // Day, index
  final Function(String, int, Map<String, dynamic>)
      onUpdateShift; // Day, index, data
  final Function(String, bool) onToggleDay; // Day, isOpen
  final ValueChanged<String>? onResetDay; // Day
  final String? currentDayName; // Branch-timezone weekday e.g. 'Monday'

  const WeeklyScheduleGrid({
    super.key,
    required this.schedule,
    required this.dayStatus,
    required this.onAddShift,
    required this.onDeleteShift,
    required this.onUpdateShift,
    required this.onToggleDay,
    this.onResetDay,
    this.currentDayName,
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

    final days = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday'
    ];

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(context, primary, isDark),
          _buildGridHeader(context, innerBoxBg, glassBorder),
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: days.length,
            separatorBuilder: (context, index) =>
                Divider(height: 1, color: glassBorder),
            itemBuilder: (context, index) =>
                _buildDayRow(context, days[index], primary, isDark),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, Color primary, bool isDark) {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Wrap(
        spacing: 16,
        runSpacing: 12,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: primary.withValues(alpha: isDark ? 0.2 : 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.calendar_today, color: primary, size: 20),
              ),
              const SizedBox(width: 16),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'WEEKLY SCHEDULE',
                      style: textTheme.titleMedium?.copyWith(
                        color: theme.textTheme.bodyLarge?.color,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      'Define operational shifts and staffing',
                      style:
                          textTheme.bodySmall?.copyWith(color: theme.hintColor),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 14,
            runSpacing: 8,
            children: [
              _buildLegendItem(context, 'STAFFED', primary),
              _buildLegendItem(
                  context, 'UNDERSTAFFED', const Color(0xFFef4444)),
              _buildLegendItem(context, 'OVERLAP', const Color(0xFFf59e0b)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLegendItem(BuildContext context, String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.5,
              ),
        ),
      ],
    );
  }

  Widget _buildGridHeader(
      BuildContext context, Color innerBoxBg, Color glassBorder) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelSmall?.copyWith(
      color: theme.hintColor,
      fontWeight: FontWeight.w900,
      letterSpacing: 1.2,
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      decoration: BoxDecoration(
        color: innerBoxBg,
        border: Border(bottom: BorderSide(color: glassBorder)),
      ),
      child: Row(
        children: [
          Expanded(flex: 3, child: Text('DAY', style: style)),
          Expanded(flex: 2, child: Center(child: Text('STATUS', style: style))),
          Expanded(
              flex: 10,
              child: Padding(
                  padding: const EdgeInsets.only(left: 16),
                  child: Text('ACTIVE SHIFTS & STAFFING', style: style))),
          Expanded(
              flex: 2,
              child: Align(
                  alignment: Alignment.centerRight,
                  child: Text('ACTION', style: style))),
        ],
      ),
    );
  }

  Widget _buildDayRow(BuildContext context, String day, Color primary, bool isDark) {
    final isOpen = dayStatus[day] ?? true;
    final shifts = schedule[day] ?? [];
    final isToday =
        (currentDayName ?? DateFormat('EEEE').format(DateTime.now())) == day;
    final isClosed = !isOpen;
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      decoration: BoxDecoration(
        color: isToday
            ? primary.withOpacity(isDark ? 0.1 : 0.05)
            : (isClosed ? Colors.red.withOpacity(0.05) : Colors.transparent),
        border: isToday
            ? Border(left: BorderSide(color: primary, width: 4))
            : (isClosed
                ? Border(
                    left: BorderSide(
                        color: Colors.red.withOpacity(0.5), width: 4))
                : null),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  day,
                  style: textTheme.titleMedium?.copyWith(
                    color: theme.textTheme.bodyLarge?.color,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                if (isToday)
                  Container(
                    margin: const EdgeInsets.only(top: 4),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                        color: primary.withOpacity(isDark ? 0.2 : 0.1),
                        borderRadius: BorderRadius.circular(4)),
                    child: Text(
                      'TODAY',
                      style: textTheme.labelSmall?.copyWith(
                        color: primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Center(
              child: Switch(
                value: isOpen,
                onChanged: (val) => onToggleDay(day, val),
                activeColor: primary,
                activeTrackColor: primary.withOpacity(isDark ? 0.2 : 0.1),
                inactiveTrackColor: isDark ? Colors.white10 : Colors.grey[200],
                trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
              ),
            ),
          ),
          Expanded(
            flex: 10,
            child: Padding(
              padding: const EdgeInsets.only(left: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!isOpen)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _buildClosedMessage(context),
                    ),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ...shifts
                          .asMap()
                          .entries
                          .map((entry) => Opacity(
                                opacity: isOpen ? 1.0 : 0.5,
                                child: _buildShiftBadge(context, day,
                                    entry.key, entry.value, primary, isDark),
                              ))
                          .toList(),
                      Opacity(
                        opacity: isOpen ? 1.0 : 0.5,
                        child: _buildAddButton(context, day, primary, isDark),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerRight,
              child: onResetDay == null
                  ? const SizedBox.shrink()
                  : IconButton(
                      onPressed: () => onResetDay!(day),
                      icon: Icon(Icons.settings_backup_restore,
                          color: theme.hintColor, size: 18),
                      tooltip: 'Reset to default (09:00 - 22:00)',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClosedMessage(BuildContext context) {
    return Row(
      children: [
        const Icon(Icons.do_not_disturb_on, color: Colors.red, size: 16),
        const SizedBox(width: 8),
        Text(
          'RESTAURANT FULLY CLOSED',
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Colors.red[700],
                fontWeight: FontWeight.w900,
                letterSpacing: 1.0,
              ),
        ),
      ],
    );
  }

  Widget _buildShiftBadge(BuildContext context, String day, int index,
      Map<String, dynamic> shift, Color primary, bool isDark) {
    final startTime = shift['startTime'] as String;
    final endTime = shift['endTime'] as String;
    final staffCount = shift['staffCount'] as int? ?? 0;
    final requiredStaff = shift['requiredStaff'] as int? ?? 4;
    final isUnderstaffed = staffCount < requiredStaff;
    final hasConflict = shift['hasConflict'] as bool? ?? false;
    final theme = Theme.of(context);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: isDark ? Colors.white.withOpacity(0.02) : Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isUnderstaffed
                  ? Colors.red.withOpacity(0.5)
                  : (hasConflict
                      ? Colors.orange.withOpacity(0.5)
                      : glassBorder),
              width: 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: () => onUpdateShift(day, index, shift),
                child: _buildTimeField(context, 'FROM', startTime),
              ),
              Container(
                  width: 1,
                  height: 16,
                  color: glassBorder,
                  margin: const EdgeInsets.symmetric(horizontal: 8)),
              InkWell(
                onTap: () => onUpdateShift(day, index, shift),
                child: _buildTimeField(context, 'TO', endTime),
              ),
              const SizedBox(width: 8),
              InkWell(
                onTap: () => onUpdateShift(day, index, shift),
                child: _buildStaffingBadge(
                    context, staffCount, requiredStaff, isUnderstaffed, primary),
              ),
              IconButton(
                onPressed: () => onDeleteShift(day, index),
                icon: Icon(Icons.close, size: 14, color: theme.hintColor),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
              ),
            ],
          ),
        ),
        if (isUnderstaffed || hasConflict)
          Positioned(
            top: -6,
            right: -6,
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: const BoxDecoration(
                  color: Colors.red, shape: BoxShape.circle),
              child:
                  const Icon(Icons.priority_high, color: Colors.white, size: 8),
            ),
          ),
      ],
    );
  }

  Widget _buildTimeField(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: textTheme.labelSmall?.copyWith(
              color: theme.hintColor,
              fontWeight: FontWeight.bold,
              fontSize: 8),
        ),
        Text(
          value,
          style: textTheme.bodySmall?.copyWith(
              color: theme.textTheme.bodyLarge?.color,
              fontWeight: FontWeight.bold),
        ),
      ],
    );
  }

  Widget _buildStaffingBadge(BuildContext context, int count, int required,
      bool isUnderstaffed, Color primary) {
    final color = isUnderstaffed ? Colors.red : primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Row(
        children: [
          Icon(isUnderstaffed ? Icons.group_off : Icons.badge,
              color: color, size: 10),
          const SizedBox(width: 4),
          Text(
            '${count.toString().padLeft(2, '0')}/${required.toString().padLeft(2, '0')}',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w900,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildAddButton(BuildContext context, String day, Color primary, bool isDark) {
    final theme = Theme.of(context);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    return InkWell(
      onTap: () => onAddShift(day),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: glassBorder, style: BorderStyle.solid),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.add, color: theme.hintColor, size: 16),
            const SizedBox(width: 8),
            Text(
              'ADD SHIFT',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.hintColor,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.0,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
