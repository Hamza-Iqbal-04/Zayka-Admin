import 'dart:convert';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/TimeUtils.dart';
import '../../../utils/spreadsheet_security.dart';
import '../../../services/staff/attendance_action_guard.dart';
import '../../../services/staff/hr_safety.dart';
import '../../../services/staff/staff_service.dart';
import '../helpers/attendance_actions.dart';
import '../helpers/attendance_helpers.dart';
import 'attendance_mobile_card.dart';
import 'regularize_dialog.dart';

/// Responsive desktop table view for attendance records.
/// Supports multi-selection, bulk approval/export action bar, and dynamic mobile fallback (<720px).
class AttendanceTable extends StatefulWidget {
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
  State<AttendanceTable> createState() => _AttendanceTableState();
}

const double _kActionsColumnWidth = 172.0;

class _AttendanceTableState extends State<AttendanceTable> {
  final Set<String> _selectedDocIds = {};
  bool _bulkProcessing = false;
  bool _exporting = false;

  @override
  void didUpdateWidget(covariant AttendanceTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    final validIds = widget.records
        .map((r) => r['_docId']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet();
    _selectedDocIds.removeWhere((id) => !validIds.contains(id));
  }

  void _toggleSelectAll(bool? selected) {
    setState(() {
      if (selected == true) {
        for (final r in widget.records) {
          final id = r['_docId']?.toString() ?? '';
          if (id.isNotEmpty) _selectedDocIds.add(id);
        }
      } else {
        _selectedDocIds.clear();
      }
    });
  }

  void _toggleSelectRow(String docId) {
    setState(() {
      if (_selectedDocIds.contains(docId)) {
        _selectedDocIds.remove(docId);
      } else {
        _selectedDocIds.add(docId);
      }
    });
  }

  Future<void> _exportSelectedCsv() async {
    if (_selectedDocIds.isEmpty || _exporting) return;
    final selectedRecords = widget.records.where((r) {
      final id = r['_docId']?.toString() ?? '';
      return _selectedDocIds.contains(id);
    }).toList();

    if (selectedRecords.isEmpty) return;

    setState(() => _exporting = true);
    try {
      final rows = <List<dynamic>>[
        [
          'Staff Name',
          'Email',
          'Date',
          'Scheduled Start',
          'Scheduled End',
          'Clock In',
          'Clock Out',
          'Status',
          'Total Hours',
          'Break Minutes',
          'Late Minutes',
          'Overtime Minutes'
        ],
      ];

      for (final r in selectedRecords) {
        final ci = HrSafety.date(r['clockIn']);
        final co = HrSafety.date(r['clockOut']);
        final rawStatus = HrSafety.text(r['status']);
        final statusLabel = attendanceStatusLabel[rawStatus] ?? rawStatus.toUpperCase();

        double calcHours = 0.0;
        if (ci != null && co != null) {
          calcHours = co.difference(ci).inSeconds / 3600.0;
          if (calcHours < 0) calcHours = 0.0;
        }
        final double totalH = (r['totalHoursWorked'] as num?)?.toDouble() ?? calcHours;
        final int breakMin = extractAttendanceBreakMinutes(r);

        rows.add([
          SpreadsheetSecurity.sanitizeCell(HrSafety.text(r['staffName'])),
          SpreadsheetSecurity.sanitizeCell(HrSafety.text(r['staffEmail'])),
          SpreadsheetSecurity.sanitizeCell(HrSafety.text(r['date'])),
          SpreadsheetSecurity.sanitizeCell(HrSafety.text(r['scheduledStart'])),
          SpreadsheetSecurity.sanitizeCell(HrSafety.text(r['scheduledEnd'])),
          SpreadsheetSecurity.sanitizeCell(
            ci != null ? fmtAttendanceTime(TimeUtils.getRestaurantTime(ci)) : '',
          ),
          SpreadsheetSecurity.sanitizeCell(
            co != null ? fmtAttendanceTime(TimeUtils.getRestaurantTime(co)) : '',
          ),
          SpreadsheetSecurity.sanitizeCell(statusLabel),
          totalH > 0 ? totalH.toStringAsFixed(2) : '0.00',
          HrSafety.integer(breakMin),
          HrSafety.integer(r['lateMinutes']),
          HrSafety.integer(r['overtimeMinutes']),
        ]);
      }

      final csvData = const ListToCsvConverter().convert(rows);
      final bytes = Uint8List.fromList(utf8.encode(csvData));
      final fileName = 'selected_attendance_${DateTime.now().millisecondsSinceEpoch}.csv';

      await FileSaver.instance.saveFile(
        name: fileName,
        bytes: bytes,
        mimeType: MimeType.csv,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Exported ${selectedRecords.length} selected record(s) ($fileName).'),
            backgroundColor: const Color(0xFF22C55E),
          ),
        );
      }
    } catch (e) {
      debugPrint('Selected attendance CSV export error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Selected attendance CSV could not be exported. Please retry.'),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _bulkApproveSelected() async {
    if (_selectedDocIds.isEmpty || _bulkProcessing) return;
    if (widget.allowedBranchIds.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please select a specific branch from the header to perform bulk actions.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }
    setState(() => _bulkProcessing = true);
    int approvedCount = 0;
    int skippedCount = 0;
    try {
      final toApprove = widget.records.where((r) {
        final id = r['_docId']?.toString() ?? '';
        final status = r['status']?.toString() ?? '';
        if (!_selectedDocIds.contains(id)) return false;
        if (status != 'unscheduled_present' &&
            status != 'suspicious' &&
            status != 'auto_closed') {
          return false;
        }
        if (widget.allowedBranchIds.isNotEmpty) {
          final rBranches = HrSafety.stringList(r['branchIds']).toSet();
          if (r['branchId'] != null) rBranches.add(r['branchId'].toString());
          if (rBranches.isNotEmpty && !rBranches.any((b) => widget.allowedBranchIds.contains(b))) {
            return false;
          }
        }
        return true;
      }).toList();

      if (toApprove.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('No pending or suspicious records found in current selection.'),
            ),
          );
        }
        return;
      }

      for (final r in toApprove) {
        final id = r['_docId']?.toString() ?? '';
        final status = r['status']?.toString() ?? '';
        if (id.isEmpty) {
          skippedCount++;
          continue;
        }
        final guard = await AttendanceActionGuard.validateLatestRecord(
          db: FirebaseFirestore.instance,
          docId: id,
          actionLabel: status == 'unscheduled_present'
              ? 'approve unscheduled attendance'
              : 'approve suspicious attendance',
          branchIds: widget.allowedBranchIds,
          allowedStatuses: status == 'unscheduled_present'
              ? const {'unscheduled_present'}
              : const {'suspicious', 'auto_closed'},
        );
        if (!guard.allowed) {
          skippedCount++;
          continue;
        }
        try {
          if (status == 'unscheduled_present') {
            await widget.staffService.approveUnscheduledArrival(id, widget.managerEmail);
            approvedCount++;
          } else if (status == 'suspicious' || status == 'auto_closed') {
            await widget.staffService.approveAttendanceRecord(id, approvedBy: widget.managerEmail);
            approvedCount++;
          }
        } catch (e) {
          debugPrint('Bulk approval item error ($id): $e');
          skippedCount++;
        }
      }

      if (mounted) {
        final msg = skippedCount > 0
            ? 'Approved $approvedCount record(s); skipped $skippedCount locked, stale, or invalid record(s).'
            : 'Approved $approvedCount attendance record(s).';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(msg),
            backgroundColor: skippedCount > 0
                ? const Color(0xFFF59E0B)
                : const Color(0xFF22C55E),
          ),
        );
        setState(() => _selectedDocIds.clear());
      }
    } catch (e) {
      debugPrint('Bulk approval error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Some attendance records could not be approved. Please retry.',
            ),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _bulkProcessing = false);
    }
  }

  Widget _buildBulkActionBar(BuildContext context) {
    if (_selectedDocIds.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: widget.primaryColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: widget.primaryColor.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: widget.primaryColor,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '${_selectedDocIds.length} Selected',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w900,
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(width: 16),
          const Spacer(),
          if (_bulkProcessing)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else ...[
            Tooltip(
              message: widget.allowedBranchIds.isEmpty
                  ? 'Select a specific branch from the header to perform bulk actions'
                  : 'Approve selected records',
              child: TextButton.icon(
                onPressed: widget.allowedBranchIds.isEmpty
                    ? null
                    : _bulkApproveSelected,
                icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                label: const Text('Approve Selected'),
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF22C55E),
                  disabledForegroundColor: Colors.grey.withValues(alpha: 0.5),
                  textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: _exporting ? null : _exportSelectedCsv,
              icon: _exporting
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_rounded, size: 16),
              label: const Text('Export Selected CSV'),
              style: TextButton.styleFrom(
                foregroundColor: widget.primaryColor,
                textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Clear Selection',
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () => setState(() => _selectedDocIds.clear()),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (widget.records.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(48),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.event_busy_rounded, size: 54, color: theme.hintColor.withValues(alpha: 0.4)),
              const SizedBox(height: 12),
              Text(
                'No attendance records found.',
                style: TextStyle(color: theme.hintColor, fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      );
    }

    final validDocIds = widget.records
        .map((r) => r['_docId']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet();
    final allSelected = validDocIds.isNotEmpty && validDocIds.every(_selectedDocIds.contains);

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 720) {
          return ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: widget.records.length,
            addRepaintBoundaries: true,
            itemBuilder: (context, index) {
              final r = widget.records[index];
              return AttendanceMobileCard(
                record: r,
                primaryColor: widget.primaryColor,
                staffService: widget.staffService,
                managerEmail: widget.managerEmail,
                allowedBranchIds: widget.allowedBranchIds,
                showDate: widget.showDate,
              );
            },
          );
        }

        final minTableWidth = widget.showDate ? 1200.0 : 1080.0;
        final tableWidth = constraints.maxWidth < minTableWidth
            ? minTableWidth
            : constraints.maxWidth;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildBulkActionBar(context),
            SingleChildScrollView(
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
                      TableHeader(
                        showDate: widget.showDate,
                        allSelected: allSelected,
                        onSelectAll: _toggleSelectAll,
                        primaryColor: widget.primaryColor,
                      ),
                      const Divider(height: 1),
                      ListView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: widget.records.length,
                        addRepaintBoundaries: true,
                        itemBuilder: (context, index) {
                          final r = widget.records[index];
                          final docId = r['_docId']?.toString() ?? '';
                          final isSelected = _selectedDocIds.contains(docId);
                          return AttendanceRow(
                            record: r,
                            primaryColor: widget.primaryColor,
                            staffService: widget.staffService,
                            managerEmail: widget.managerEmail,
                            allowedBranchIds: widget.allowedBranchIds,
                            showDate: widget.showDate,
                            isSelected: isSelected,
                            onSelect: (val) {
                              if (docId.isNotEmpty) _toggleSelectRow(docId);
                            },
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class TableHeader extends StatelessWidget {
  final bool showDate;
  final bool allSelected;
  final ValueChanged<bool?>? onSelectAll;
  final Color primaryColor;

  const TableHeader({
    super.key,
    this.showDate = false,
    this.allSelected = false,
    this.onSelectAll,
    required this.primaryColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final hintColor = theme.hintColor.withValues(alpha: 0.6);
    final headerBg = isDark
        ? const Color(0xFF262729)
        : const Color(0xFFF8FAFC);
    const style = TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w900,
      letterSpacing: 1,
    );

    return Container(
      decoration: BoxDecoration(
        color: headerBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 36,
            child: Checkbox(
              value: allSelected,
              onChanged: onSelectAll,
              activeColor: primaryColor,
              visualDensity: VisualDensity.compact,
            ),
          ),
          const SizedBox(width: 8),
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
          const SizedBox(width: _kActionsColumnWidth),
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
  final bool isSelected;
  final ValueChanged<bool?>? onSelect;

  const AttendanceRow({
    super.key,
    required this.record,
    required this.primaryColor,
    required this.staffService,
    required this.managerEmail,
    required this.allowedBranchIds,
    this.showDate = false,
    this.isSelected = false,
    this.onSelect,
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
    final breakMin = extractAttendanceBreakMinutes(widget.record);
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
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          color: widget.isSelected
              ? widget.primaryColor.withValues(alpha: isDark ? 0.16 : 0.08)
              : null,
          border: Border(bottom: BorderSide(color: theme.dividerColor)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              SizedBox(
                width: 36,
                child: Checkbox(
                  value: widget.isSelected,
                  onChanged: widget.onSelect,
                  activeColor: widget.primaryColor,
                  visualDensity: VisualDensity.compact,
                ),
              ),
              const SizedBox(width: 8),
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      totalStr,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: theme.textTheme.bodyLarge?.color,
                      ),
                    ),
                    if (breakMin > 0)
                      Text(
                        '${breakMin}m break',
                        style: const TextStyle(
                          fontSize: 9,
                          color: Color(0xFFF59E0B),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ),
              // Status badge
              // Status badge
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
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
                          Flexible(
                            child: Text(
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
                              overflow: TextOverflow.ellipsis,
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
                          padding: const EdgeInsets.only(top: 3, left: 2),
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
              ),
              // Actions
              SizedBox(
                width: _kActionsColumnWidth,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 2,
                  runSpacing: 2,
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
                          status != 'absent') ...[
                        if (widget.record['isOnBreak'] == true)
                          _actionBtn(
                            Icons.play_arrow_rounded,
                            const Color(0xFFF59E0B),
                            'End Break',
                            () async {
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
                          _actionBtn(
                            Icons.coffee,
                            const Color(0xFFF59E0B),
                            'Take Break',
                            () async {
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
                      ],
                      if (widget.record['clockIn'] == null ||
                          (widget.record['clockIn'] != null &&
                              widget.record['clockOut'] != null &&
                              status != 'rejected' &&
                              status != 'approved_leave' &&
                              status != 'unpaid_leave'))
                        _actionBtn(
                          Icons.login_rounded,
                          const Color(0xFF22C55E),
                          widget.record['clockIn'] == null
                              ? 'Clock In'
                              : 'Next Shift',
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
                          !HrSafety.isPayrollLocked(widget.record))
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
                      if (status == 'unscheduled_present') ...[
                        _actionBtn(
                          Icons.check_circle_rounded,
                          const Color(0xFF22C55E),
                          'Approve Unscheduled Arrival',
                          () async {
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
                        _actionBtn(
                          Icons.cancel_rounded,
                          Colors.red,
                          'Reject Unscheduled Arrival',
                          () async {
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
              ),
            ],
          ),
        ),
      ),
    );
  }
}
