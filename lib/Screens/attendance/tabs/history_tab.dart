import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/ExportReportDialog.dart';
import '../../../Widgets/TimeUtils.dart';
import '../../../services/staff/hr_safety.dart';
import '../../../services/staff/staff_service.dart';
import '../components/attendance_state_view.dart';
import '../components/attendance_table.dart';
import '../helpers/attendance_helpers.dart';

/// History tab displaying historical attendance records with date range filters,
/// status filtering, CSV export, PDF reporting, and pagination support.
class HistoryTab extends StatefulWidget {
  final Color primaryColor;
  final StaffService staffService;
  final String userEmail;
  final DateTime startDate, endDate;
  final String? statusFilter;
  final void Function(DateTime, DateTime) onDatesChanged;
  final void Function(String?) onStatusFilterChanged;
  final List<String> branchIds;
  final bool isSuperAdmin;
  final Stream<QuerySnapshot> historyStream;
  final QuerySnapshot? initialHistorySnapshot;
  final double horizontalPadding;

  const HistoryTab({
    super.key,
    required this.historyStream,
    this.initialHistorySnapshot,
    required this.primaryColor,
    required this.staffService,
    required this.userEmail,
    required this.startDate,
    required this.endDate,
    required this.statusFilter,
    required this.onDatesChanged,
    required this.onStatusFilterChanged,
    required this.branchIds,
    required this.isSuperAdmin,
    this.horizontalPadding = 32,
  });

  @override
  State<HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends State<HistoryTab> {
  static const int _kHistoryPageSize = 200;
  bool _exportingCsv = false;
  bool _showingAll = false;

  @override
  void didUpdateWidget(covariant HistoryTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.startDate != widget.startDate ||
        oldWidget.endDate != widget.endDate ||
        oldWidget.statusFilter != widget.statusFilter) {
      _showingAll = false;
    }
  }

  Stream<QuerySnapshot> get _effectiveStream => widget.historyStream;
  List<String> get _effectiveFilterBranchIds => widget.branchIds;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Filters bar
        Padding(
          padding: EdgeInsets.fromLTRB(
            widget.horizontalPadding,
            0,
            widget.horizontalPadding,
            16,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final filterControls = <Widget>[
                DateRangeButton(
                  start: widget.startDate,
                  end: widget.endDate,
                  primaryColor: widget.primaryColor,
                  onChanged: widget.onDatesChanged,
                ),
                const SizedBox(width: 12),
                StatusFilterChip(
                  selected: widget.statusFilter,
                  primaryColor: widget.primaryColor,
                  onChanged: (s) {
                    setState(() => _showingAll = false);
                    widget.onStatusFilterChanged(s);
                  },
                ),
              ];
              final exportControls = Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  IconButton(
                    icon: _exportingCsv
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download, color: Colors.green),
                    tooltip: 'Download CSV',
                    onPressed: _exportingCsv ? null : _downloadCsv,
                  ),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.picture_as_pdf, size: 16),
                    label: const Text('Export Report'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: widget.primaryColor,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () {
                      showDialog(
                        context: context,
                        builder: (_) => const ExportReportDialog(
                          preSelectedSections: {
                            'staff_summary',
                            'payroll_summary',
                          },
                        ),
                      );
                    },
                  ),
                ],
              );

              if (constraints.maxWidth < 760) {
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ...filterControls.where((w) => w is! SizedBox),
                    exportControls,
                  ],
                );
              }

              return Row(
                children: [
                  ...filterControls,
                  const Spacer(),
                  exportControls,
                ],
              );
            },
          ),
        ),
        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: _effectiveStream,
            initialData: widget.initialHistorySnapshot,
            builder: (context, snap) {
              if (snap.hasError) {
                return const AttendanceStateView(
                  icon: Icons.error_outline,
                  title: 'Unable to load attendance history',
                  message:
                      'The selected attendance history could not be loaded. Please retry or refresh the page.',
                );
              }
              if (!snap.hasData) {
                return const AttendanceStateView(
                  icon: Icons.history_rounded,
                  title: 'Loading attendance history',
                  message:
                      'Bringing in the selected date range and status filters.',
                  showLoader: true,
                );
              }
              var records = recordsFromAttendanceSnapshot(
                snap.data!,
                _effectiveFilterBranchIds,
              );

              if (widget.statusFilter != null) {
                records = records
                    .where((r) => r['status'] == widget.statusFilter)
                    .toList();
              }

              final displayedRecords =
                  _showingAll || records.length <= _kHistoryPageSize
                      ? records
                      : records.sublist(0, _kHistoryPageSize);
              final truncated =
                  !_showingAll && records.length > _kHistoryPageSize;

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Summary bar
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      widget.horizontalPadding,
                      0,
                      widget.horizontalPadding,
                      12,
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _summaryChip(
                          context,
                          '${records.length} records',
                          Icons.list_alt_rounded,
                          widget.primaryColor,
                        ),
                        _summaryChip(
                          context,
                          '${records.where((r) => r['status'] == 'late' || r['status'] == 'very_late').length} late',
                          Icons.timer_off_rounded,
                          const Color(0xFFF59E0B),
                        ),
                        _summaryChip(
                          context,
                          '${records.where((r) => r['status'] == 'absent').length} absent',
                          Icons.person_off_rounded,
                          const Color(0xFFEF4444),
                        ),
                        _summaryChip(
                          context,
                          '${records.where((r) => r['status'] == 'approved_leave' || r['status'] == 'unpaid_leave').length} on leave',
                          Icons.event_note_rounded,
                          const Color(0xFF0EA5E9),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                        widget.horizontalPadding,
                        0,
                        widget.horizontalPadding,
                        32,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AttendanceTable(
                            records: displayedRecords,
                            primaryColor: widget.primaryColor,
                            staffService: widget.staffService,
                            managerEmail: widget.userEmail,
                            allowedBranchIds: _effectiveFilterBranchIds,
                            showDate: true,
                          ),
                          if (truncated)
                            Padding(
                              padding: const EdgeInsets.only(top: 16),
                              child: Center(
                                child: OutlinedButton.icon(
                                  icon: const Icon(Icons.expand_more_rounded),
                                  label: Text('Show all ${records.length} records'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: widget.primaryColor,
                                    side: BorderSide(
                                      color: widget.primaryColor.withValues(alpha: 0.4),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 20,
                                      vertical: 12,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  onPressed: () => setState(() => _showingAll = true),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Future<void> _downloadCsv() async {
    if (_exportingCsv) return;
    setState(() => _exportingCsv = true);
    try {
      final snap = await widget.historyStream.first.timeout(
        const Duration(seconds: 15),
      );
      if (snap.docs.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No attendance records to export.')),
          );
        }
        return;
      }

      final records = recordsFromAttendanceSnapshot(snap, _effectiveFilterBranchIds);
      if (widget.statusFilter != null) {
        records.removeWhere((r) => r['status'] != widget.statusFilter);
      }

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
          'Late Minutes',
          'Overtime Minutes'
        ],
      ];

      for (final r in records) {
        final ci = HrSafety.date(r['clockIn']);
        final co = HrSafety.date(r['clockOut']);
        double calcHours = 0.0;
        if (ci != null && co != null) {
          calcHours = co.difference(ci).inSeconds / 3600.0;
          if (calcHours < 0) calcHours = 0.0;
        }

        rows.add([
          HrSafety.text(r['staffName']),
          HrSafety.text(r['staffEmail']),
          HrSafety.text(r['date']),
          HrSafety.text(r['scheduledStart']),
          HrSafety.text(r['scheduledEnd']),
          ci != null ? fmtAttendanceTime(TimeUtils.getRestaurantTime(ci)) : '',
          co != null ? fmtAttendanceTime(TimeUtils.getRestaurantTime(co)) : '',
          HrSafety.text(r['status']),
          (r['totalHoursWorked'] as num?)?.toDouble() ?? calcHours,
          HrSafety.integer(r['lateMinutes']),
          HrSafety.integer(r['overtimeMinutes']),
        ]);
      }

      final csvData = const ListToCsvConverter().convert(rows);
      final bytes = Uint8List.fromList(utf8.encode(csvData));
      await FileSaver.instance.saveFile(
        name:
            'attendance_history_${TimeUtils.nowQatar().millisecondsSinceEpoch}.csv',
        bytes: bytes,
        mimeType: MimeType.csv,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Attendance CSV is ready.'),
            backgroundColor: Color(0xFF22C55E),
          ),
        );
      }
    } on TimeoutException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Export timed out. Check your connection and retry.'),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
      }
    } catch (e) {
      debugPrint('Attendance CSV export failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Attendance CSV could not be exported. Please retry.'),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingCsv = false);
    }
  }

  Widget _summaryChip(
    BuildContext context,
    String label,
    IconData icon,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 5),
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
    );
  }
}

class DateRangeButton extends StatelessWidget {
  final DateTime start, end;
  final Color primaryColor;
  final void Function(DateTime, DateTime) onChanged;

  const DateRangeButton({
    super.key,
    required this.start,
    required this.end,
    required this.primaryColor,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () async {
        final range = await showDateRangePicker(
          context: context,
          firstDate: DateTime(2024),
          lastDate: TimeUtils.nowQatar(),
          initialDateRange: DateTimeRange(start: start, end: end),
          builder: (ctx, child) => Theme(
            data: Theme.of(ctx).copyWith(
              colorScheme:
                  Theme.of(ctx).colorScheme.copyWith(primary: primaryColor),
            ),
            child: child!,
          ),
        );
        if (range != null) onChanged(range.start, range.end);
      },
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(color: theme.dividerColor),
          borderRadius: BorderRadius.circular(10),
          color: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF303134)
              : Colors.white,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.date_range, size: 16, color: primaryColor),
            const SizedBox(width: 8),
            Text(
              '${fmtAttendanceDate(start)} → ${fmtAttendanceDate(end)}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class StatusFilterChip extends StatelessWidget {
  final String? selected;
  final Color primaryColor;
  final void Function(String?) onChanged;

  const StatusFilterChip({
    super.key,
    required this.selected,
    required this.primaryColor,
    required this.onChanged,
  });

  static const _options = [
    'present',
    'early',
    'late',
    'very_late',
    'absent',
    'early_leave',
    'overtime',
    'partial_shift',
    'regularized',
    'unscheduled_present',
    'approved_leave',
    'unpaid_leave',
    'suspicious',
    'auto_closed',
  ];

  static Color _chipBg(String status, Color fallback) {
    final raw = attendanceStatusColor[status] ?? fallback;
    if (status == 'absent' || status == 'rejected') {
      return const Color(0xFF374151);
    }
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopupMenuButton<String?>(
      onSelected: onChanged,
      itemBuilder: (_) => [
        const PopupMenuItem(value: null, child: Text('All Statuses')),
        ..._options.map(
          (s) => PopupMenuItem(
            value: s,
            child: Row(
              children: [
                Icon(
                  attendanceStatusIcon[s] ?? Icons.circle,
                  size: 14,
                  color: attendanceStatusColor[s] ?? Colors.grey,
                ),
                const SizedBox(width: 8),
                Text(attendanceStatusLabel[s] ?? s),
              ],
            ),
          ),
        ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          border: Border.all(
            color: selected != null
                ? _chipBg(selected!, primaryColor)
                : theme.dividerColor,
          ),
          borderRadius: BorderRadius.circular(10),
          color: selected != null
              ? _chipBg(selected!, primaryColor)
              : Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF303134)
                  : Colors.white,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected != null
                  ? (attendanceStatusIcon[selected!] ?? Icons.filter_list)
                  : Icons.filter_list,
              size: 16,
              color: selected != null ? Colors.white : primaryColor,
            ),
            const SizedBox(width: 8),
            Text(
              selected != null
                  ? (attendanceStatusLabel[selected!] ?? selected!)
                  : 'All Statuses',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: selected != null
                    ? Colors.white
                    : Theme.of(context).textTheme.bodyLarge?.color,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.arrow_drop_down,
              size: 16,
              color: selected != null ? Colors.white : Colors.grey,
            ),
          ],
        ),
      ),
    );
  }
}
