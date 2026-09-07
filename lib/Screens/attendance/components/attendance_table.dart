import 'package:flutter/material.dart';

import '../../../services/staff/hr_safety.dart';
import '../../../services/staff/staff_service.dart';
import '../helpers/attendance_actions.dart';
import '../helpers/attendance_helpers.dart';
import 'attendance_mobile_card.dart';
import 'regularize_dialog.dart';

/// Responsive desktop table view for attendance records.
/// Below 720px, it dynamically delegates to [AttendanceMobileCard].
class AttendanceTable extends StatelessWidget {
  final List<Map<String, dynamic>> records;
  final Color primaryColor;
  final StaffService staffService;
  final String managerEmail;
  final List<String> allowedBranchIds;
  final bool showDate;

  const AttendanceTable({
    super.key,
    required this.records,
    required this.primaryColor,
    required this.staffService,
    required this.managerEmail,
    required this.allowedBranchIds,
    this.showDate = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (records.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(48),
          child: Text(
            'No attendance records found.',
            style: TextStyle(color: theme.hintColor, fontSize: 14),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 720) {
          return Column(
            children: records
                .map(
                  (r) => AttendanceMobileCard(
                    record: r,
                    primaryColor: primaryColor,
                    staffService: staffService,
                    managerEmail: managerEmail,
                    allowedBranchIds: allowedBranchIds,
                    showDate: showDate,
                  ),
                )
                .toList(),
          );
        }

        final minTableWidth = showDate ? 1040.0 : 920.0;
        final tableWidth = constraints.maxWidth < minTableWidth
            ? minTableWidth
            : constraints.maxWidth;

        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: tableWidth,
            child: Container(
              decoration: BoxDecoration(
                color: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF303134)
                    : Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: theme.dividerColor),
              ),
              child: Column(
                children: [
                  TableHeader(showDate: showDate),
                  const Divider(height: 1),
                  ...records.map(
                    (r) => AttendanceRow(
                      record: r,
                      primaryColor: primaryColor,
                      staffService: staffService,
                      managerEmail: managerEmail,
                      allowedBranchIds: allowedBranchIds,
                      showDate: showDate,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class TableHeader extends StatelessWidget {
  final bool showDate;
  const TableHeader({super.key, this.showDate = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hintColor = theme.hintColor.withValues(alpha: 0.6);
    const style = TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w900,
      letterSpacing: 1,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text('EMPLOYEE', style: style.copyWith(color: hintColor)),
          ),
          if (showDate)
            Expanded(
              flex: 2,
              child: Text('DATE', style: style.copyWith(color: hintColor)),
            ),
          Expanded(
            flex: 2,
            child: Text('SHIFT', style: style.copyWith(color: hintColor)),
          ),
          Expanded(
            flex: 2,
            child: Text('CLOCK IN', style: style.copyWith(color: hintColor)),
          ),
          Expanded(
            flex: 2,
            child: Text('CLOCK OUT', style: style.copyWith(color: hintColor)),
          ),
          Expanded(
            flex: 2,
            child: Text('HOURS', style: style.copyWith(color: hintColor)),
          ),
          Expanded(
            flex: 2,
            child: Text('STATUS', style: style.copyWith(color: hintColor)),
          ),
          const SizedBox(width: 80),
        ],
      ),
    );
  }
}

class AttendanceRow extends StatefulWidget {
  final Map<String, dynamic> record;
  final Color primaryColor;
  final StaffService staffService;
  final String managerEmail;
  final List<String> allowedBranchIds;
  final bool showDate;

  const AttendanceRow({
    super.key,
    required this.record,
    required this.primaryColor,
    required this.staffService,
    required this.managerEmail,
    required this.allowedBranchIds,
    this.showDate = false,
  });

  @override
  State<AttendanceRow> createState() => _AttendanceRowState();
}

class _AttendanceRowState extends State<AttendanceRow> {
  bool _busy = false;

  Widget _actionBtn(
    IconData icon,
    Color color,
    String tooltip,
    VoidCallback onTap,
  ) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            padding: const EdgeInsets.all(4),
            child: Icon(icon, size: 18, color: color),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final name = widget.record['staffName'] as String? ?? 'Unknown';
    final email = widget.record['staffEmail'] as String? ?? '';
    final status = widget.record['status'] as String? ?? 'present';
    final clockIn = HrSafety.date(widget.record['clockIn']);
    final clockOut = HrSafety.date(widget.record['clockOut']);
    final scheduledStart = widget.record['scheduledStart'] as String? ?? '—';
    final scheduledEnd = widget.record['scheduledEnd'] as String? ?? '—';
    final lateMin = (widget.record['lateMinutes'] as num?)?.toInt() ?? 0;
    final earlyMin = (widget.record['earlyLeaveMinutes'] as num?)?.toInt() ?? 0;
    final overtimeMin = (widget.record['overtimeMinutes'] as num?)?.toInt() ?? 0;
    final docId = widget.record['_docId'] as String? ?? '';

    final color = attendanceStatusColor[status] ?? Colors.grey;
    final label = attendanceStatusLabel[status] ?? status.toUpperCase();
    final icon = attendanceStatusIcon[status] ?? Icons.circle;

    final clockInStr = clockIn != null ? fmtAttendanceTime(clockIn) : '—';
    final clockOutStr = clockOut != null ? fmtAttendanceTime(clockOut) : '—';

    final totalH = calculateAttendanceHours(
      storedHours: widget.record['totalHoursWorked'],
      clockIn: clockIn,
      clockOut: clockOut,
    );
    final totalStr = totalH > 0
        ? formatAttendanceHours(totalH)
        : clockIn != null
            ? 'Active'
            : '—';

    return Semantics(
      label: 'Attendance row for $name, Status: $label, Hours: $totalStr',
      container: true,
      child: Container(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: theme.dividerColor)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              // Employee
              Expanded(
                flex: 3,
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: widget.primaryColor
                            .withValues(alpha: isDark ? 0.2 : 0.08),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Center(
                        child: Text(
                          name.isNotEmpty ? name[0].toUpperCase() : '?',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: isDark
                                ? widget.primaryColor.withValues(alpha: 0.9)
                                : widget.primaryColor,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                              color: theme.textTheme.bodyLarge?.color,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            email,
                            style: TextStyle(
                              fontSize: 10,
                              color: theme.hintColor,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              // Date column (history tab only)
              if (widget.showDate)
                Expanded(
                  flex: 2,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.record['date'] as String? ?? '—',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: theme.textTheme.bodyLarge?.color,
                        ),
                      ),
                      Text(
                        attendanceDayLabel(widget.record['date'] as String? ?? ''),
                        style: TextStyle(fontSize: 9, color: theme.hintColor),
                      ),
                    ],
                  ),
                ),
              // Shift
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      scheduledStart,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: theme.textTheme.bodyLarge?.color,
                      ),
                    ),
                    if (scheduledEnd.isNotEmpty && scheduledEnd != '—')
                      Text(
                        '→ $scheduledEnd',
                        style: TextStyle(fontSize: 10, color: theme.hintColor),
                      ),
                  ],
                ),
              ),
              // Clock In
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      clockInStr,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: clockIn != null
                            ? const Color(0xFF22C55E)
                            : theme.hintColor,
                      ),
                    ),
                    if (lateMin > 0)
                      Text(
                        '+${lateMin}m late',
                        style: const TextStyle(
                          fontSize: 9,
                          color: Color(0xFFF59E0B),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ),
              // Clock Out
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      clockOutStr,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: clockOut != null
                            ? const Color(0xFFEF4444)
                            : theme.hintColor,
                      ),
                    ),
                    if (earlyMin > 0)
                      Text(
                        '-${earlyMin}m early',
                        style: const TextStyle(
                          fontSize: 9,
                          color: Color(0xFFF97316),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    if (overtimeMin > 0)
                      Text(
                        '+${overtimeMin}m OT',
                        style: const TextStyle(
                          fontSize: 9,
                          color: Color(0xFF8B5CF6),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ),
              // Hours
              Expanded(
                flex: 2,
                child: Text(
                  totalStr,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: theme.textTheme.bodyLarge?.color,
                  ),
                ),
              ),
              // Status badge
              Expanded(
                flex: 2,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: color.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 11, color: color),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                            color: color,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // Actions
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 80),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (_busy)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else if (docId.isNotEmpty) ...[
                      if (widget.record['clockIn'] != null &&
                          widget.record['clockOut'] == null &&
                          status != 'absent')
                        _actionBtn(
                          Icons.logout_rounded,
                          Colors.red,
                          'Clock Out',
                          () async {
                            setState(() => _busy = true);
                            await AttendanceActions.manualClockOut(
                              context: context,
                              staffService: widget.staffService,
                              docId: docId,
                              staffName: name,
                              allowedBranchIds: widget.allowedBranchIds,
                            );
                            if (mounted) setState(() => _busy = false);
                          },
                        ),
                      if (widget.record['clockIn'] == null)
                        _actionBtn(
                          Icons.login_rounded,
                          const Color(0xFF22C55E),
                          'Clock In',
                          () async {
                            setState(() => _busy = true);
                            await AttendanceActions.manualClockIn(
                              context: context,
                              staffService: widget.staffService,
                              record: widget.record,
                              allowedBranchIds: widget.allowedBranchIds,
                            );
                            if (mounted) setState(() => _busy = false);
                          },
                        ),
                      if (status != 'approved_leave' &&
                          status != 'unpaid_leave' &&
                          status != 'auto_closed')
                        _actionBtn(
                          Icons.edit_note,
                          Colors.grey,
                          'Regularize',
                          () => RegularizeDialog.show(
                            context,
                            docId,
                            widget.record,
                            widget.staffService,
                            widget.managerEmail,
                            widget.allowedBranchIds,
                          ),
                        ),
                      if (status == 'suspicious' || status == 'auto_closed')
                        _actionBtn(
                          Icons.check_circle_outline,
                          const Color(0xFF22C55E),
                          'Approve Record',
                          () async {
                            setState(() => _busy = true);
                            await AttendanceActions.approveSuspicious(
                              context: context,
                              staffService: widget.staffService,
                              docId: docId,
                              managerEmail: widget.managerEmail,
                              allowedBranchIds: widget.allowedBranchIds,
                            );
                            if (mounted) setState(() => _busy = false);
                          },
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
