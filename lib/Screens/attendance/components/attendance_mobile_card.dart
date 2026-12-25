import 'package:flutter/material.dart';

import '../../../services/staff/hr_safety.dart';
import '../../../services/staff/staff_service.dart';
import '../helpers/attendance_actions.dart';
import '../helpers/attendance_helpers.dart';
import 'regularize_dialog.dart';

/// Compact mobile card view for small viewports (<720px) with full
/// parity with desktop actions and accessibility Semantics.
class AttendanceMobileCard extends StatefulWidget {
  final Map<String, dynamic> record;
  final Color primaryColor;
  final StaffService staffService;
  final String managerEmail;
  final List<String> allowedBranchIds;
  final bool showDate;

  const AttendanceMobileCard({
    super.key,
    required this.record,
    required this.primaryColor,
    required this.staffService,
    required this.managerEmail,
    required this.allowedBranchIds,
    this.showDate = false,
  });

  @override
  State<AttendanceMobileCard> createState() => _AttendanceMobileCardState();
}

class _AttendanceMobileCardState extends State<AttendanceMobileCard> {
  bool _busy = false;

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
    final breakMin = extractAttendanceBreakMinutes(widget.record);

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
      label: 'Attendance record for $name, Status: $label, Total hours: $totalStr',
      container: true,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF303134) : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: widget.primaryColor.withValues(alpha: isDark ? 0.2 : 0.08),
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
                        style: TextStyle(fontSize: 10, color: theme.hintColor),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: widget.record['isOnBreak'] == true
                            ? Colors.amber.withValues(alpha: 0.15)
                            : color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: widget.record['isOnBreak'] == true
                              ? Colors.amber.withValues(alpha: 0.5)
                              : color.withValues(alpha: 0.3),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            widget.record['isOnBreak'] == true
                                ? Icons.coffee
                                : icon,
                            size: 11,
                            color: widget.record['isOnBreak'] == true
                                ? Colors.amber[800]
                                : color,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            widget.record['isOnBreak'] == true
                                ? 'ON BREAK'
                                : label,
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w900,
                              color: widget.record['isOnBreak'] == true
                                  ? Colors.amber[800]
                                  : color,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Builder(
                      builder: (_) {
                        final rawSessions = widget.record['sessions'];
                        final shiftCount =
                            rawSessions is List ? rawSessions.length : 0;
                        final isSplit =
                            widget.record['isSplitShift'] == true ||
                                shiftCount > 1;
                        if (!isSplit) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            shiftCount > 1 ? '$shiftCount shifts' : 'Split shift',
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              color: theme.hintColor,
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 10),
            Wrap(
              spacing: 16,
              runSpacing: 8,
              children: [
                if (widget.showDate)
                  _infoCell(theme, 'DATE', widget.record['date'] as String? ?? '—'),
                _infoCell(
                  theme,
                  'SHIFT',
                  scheduledStart.isNotEmpty && scheduledEnd.isNotEmpty && scheduledEnd != '—'
                      ? '$scheduledStart → $scheduledEnd'
                      : scheduledStart,
                ),
                _infoCell(
                  theme,
                  'CLOCK IN',
                  clockInStr,
                  extra: lateMin > 0 ? '+$lateMin m late' : null,
                  extraColor: const Color(0xFFF59E0B),
                  valueColor: clockIn != null ? const Color(0xFF22C55E) : null,
                ),
                _infoCell(
                  theme,
                  'CLOCK OUT',
                  clockOutStr,
                  extra: earlyMin > 0
                      ? '-$earlyMin m early'
                      : (overtimeMin > 0 ? '+$overtimeMin m OT' : null),
                  extraColor: earlyMin > 0
                      ? const Color(0xFFF97316)
                      : const Color(0xFF8B5CF6),
                  valueColor: clockOut != null ? const Color(0xFFEF4444) : null,
                ),
                _infoCell(
                  theme,
                  'TOTAL HOURS',
                  totalStr,
                  extra: breakMin > 0 ? '(${breakMin}m break)' : null,
                  extraColor: const Color(0xFFF59E0B),
                ),
              ],
            ),
            if (docId.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Divider(height: 1),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_busy)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else ...[
                    if (widget.record['clockIn'] != null &&
                        widget.record['clockOut'] == null &&
                        status != 'absent') ...[
                      if (widget.record['isOnBreak'] == true)
                        _actionChip(
                          icon: Icons.play_arrow_rounded,
                          color: const Color(0xFFF59E0B),
                          label: 'End Break',
                          onTap: () async {
                            setState(() => _busy = true);
                            await AttendanceActions.endBreak(
                              context: context,
                              staffService: widget.staffService,
                              docId: docId,
                              staffName: name,
                              allowedBranchIds: widget.allowedBranchIds,
                            );
                            if (mounted) setState(() => _busy = false);
                          },
                        )
                      else
                        _actionChip(
                          icon: Icons.coffee,
                          color: const Color(0xFFF59E0B),
                          label: 'Take Break',
                          onTap: () async {
                            setState(() => _busy = true);
                            await AttendanceActions.startBreak(
                              context: context,
                              staffService: widget.staffService,
                              docId: docId,
                              staffName: name,
                              allowedBranchIds: widget.allowedBranchIds,
                            );
                            if (mounted) setState(() => _busy = false);
                          },
                        ),
                      _actionChip(
                        icon: Icons.logout_rounded,
                        color: Colors.red,
                        label: 'Clock Out',
                        onTap: () async {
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
                    ],
                    if (widget.record['clockIn'] == null ||
                        (widget.record['clockIn'] != null &&
                            widget.record['clockOut'] != null &&
                            status != 'rejected' &&
                            status != 'approved_leave' &&
                            status != 'unpaid_leave'))
                      _actionChip(
                        icon: Icons.login_rounded,
                        color: const Color(0xFF22C55E),
                        label: widget.record['clockIn'] == null
                            ? 'Clock In'
                            : 'Next Shift',
                        onTap: () async {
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
                        !HrSafety.isPayrollLocked(widget.record))
                      _actionChip(
                        icon: Icons.edit_note,
                        color: Colors.teal,
                        label: 'Regularize',
                        onTap: () => RegularizeDialog.show(
                          context,
                          docId,
                          widget.record,
                          widget.staffService,
                          widget.managerEmail,
                          widget.allowedBranchIds,
                        ),
                      ),
                    if (status == 'suspicious' || status == 'auto_closed')
                      _actionChip(
                        icon: Icons.check_circle_outline,
                        color: const Color(0xFF22C55E),
                        label: 'Approve',
                        onTap: () async {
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
                    if (status == 'unscheduled_present') ...[
                      _actionChip(
                        icon: Icons.check_circle_rounded,
                        color: const Color(0xFF22C55E),
                        label: 'Approve',
                        onTap: () async {
                          setState(() => _busy = true);
                          await AttendanceActions.approveUnscheduled(
                            context: context,
                            staffService: widget.staffService,
                            docId: docId,
                            managerEmail: widget.managerEmail,
                            allowedBranchIds: widget.allowedBranchIds,
                          );
                          if (mounted) setState(() => _busy = false);
                        },
                      ),
                      _actionChip(
                        icon: Icons.cancel_rounded,
                        color: Colors.red,
                        label: 'Reject',
                        onTap: () async {
                          setState(() => _busy = true);
                          await AttendanceActions.rejectUnscheduled(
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
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoCell(
    ThemeData theme,
    String label,
    String value, {
    String? extra,
    Color? extraColor,
    Color? valueColor,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w800,
            color: theme.hintColor,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: valueColor ?? theme.textTheme.bodyLarge?.color,
              ),
            ),
            if (extra != null) ...[
              const SizedBox(width: 4),
              Text(
                extra,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: extraColor,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _actionChip({
    required IconData icon,
    required Color color,
    required String label,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Semantics(
        button: true,
        label: label,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: color.withValues(alpha: 0.25)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 14, color: color),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
