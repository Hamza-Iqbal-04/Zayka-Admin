import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/TimeUtils.dart';
import '../../../utils/spreadsheet_security.dart';
import '../../../Widgets/large_kpi_card.dart';
import '../../../services/staff/hr_safety.dart';
import '../../../services/staff/staff_service.dart';
import '../components/attendance_state_view.dart';
import '../components/attendance_table.dart';
import '../helpers/attendance_helpers.dart';
import '../../../theme/app_theme_tokens.dart';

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

class _HistoryTabState extends State<HistoryTab>
    with AutomaticKeepAliveClientMixin {
  static const int _kHistoryPageSize = 50;
  bool _exportingCsv = false;
  bool _rangeLoaded = false;
  int _loadedCount = _kHistoryPageSize;
  List<Map<String, dynamic>>? _latestFilteredRecords;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _rangeLoaded = widget.initialHistorySnapshot != null;
  }

  @override
  void didUpdateWidget(covariant HistoryTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final rangeChanged = oldWidget.startDate != widget.startDate ||
        oldWidget.endDate != widget.endDate ||
        !sameBranchScope(oldWidget.branchIds, widget.branchIds);
    if (rangeChanged || oldWidget.statusFilter != widget.statusFilter) {
      _loadedCount = _kHistoryPageSize;
    }
    if (rangeChanged) {
      _latestFilteredRecords = null;
      _rangeLoaded = widget.initialHistorySnapshot != null;
    }
  }

  Stream<QuerySnapshot> get _effectiveStream => widget.historyStream;
  List<String> get _effectiveFilterBranchIds => widget.branchIds;

  @override
  Widget build(BuildContext context) {
    super.build(context);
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
                  onChanged: (s, e) {
                    setState(() => _loadedCount = _kHistoryPageSize);
                    widget.onDatesChanged(s, e);
                  },
                ),
                const SizedBox(width: 12),
                StatusFilterChip(
                  selected: widget.statusFilter,
                  primaryColor: widget.primaryColor,
                  onChanged: (s) {
                    setState(() => _loadedCount = _kHistoryPageSize);
                    widget.onStatusFilterChanged(s);
                  },
                ),
              ];
              final canExport = !_exportingCsv && _rangeLoaded;
              final exportControls = Tooltip(
                message: _rangeLoaded
                    ? 'Download Attendance Report (CSV)'
                    : 'Waiting for selected date range to load…',
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: canExport ? _downloadCsv : null,
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: widget.primaryColor
                            .withValues(alpha: canExport ? 0.1 : 0.04),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: widget.primaryColor
                              .withValues(alpha: canExport ? 0.3 : 0.15),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _exportingCsv
                              ? SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: widget.primaryColor,
                                  ),
                                )
                              : Icon(
                                  Icons.download_rounded,
                                  color: widget.primaryColor
                                      .withValues(alpha: canExport ? 1.0 : 0.45),
                                  size: 20,
                                ),
                          const SizedBox(width: 8),
                          Text(
                            'Download Report',
                            style: TextStyle(
                              color: widget.primaryColor
                                  .withValues(alpha: canExport ? 1.0 : 0.45),
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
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
            key: ValueKey(
              '${widget.startDate.toIso8601String()}_${widget.endDate.toIso8601String()}_${widget.branchIds.join(',')}',
            ),
            stream: _effectiveStream,
            initialData: widget.initialHistorySnapshot,
            builder: (context, snap) {
              if (snap.hasError) {
                if (_rangeLoaded) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && _rangeLoaded) {
                      setState(() => _rangeLoaded = false);
                    }
                  });
                }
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
              if (!_rangeLoaded) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && !_rangeLoaded) {
                    setState(() => _rangeLoaded = true);
                  }
                });
              }
              var records = recordsFromAttendanceSnapshot(
                snap.data!,
                _effectiveFilterBranchIds,
                isSuperAdmin: widget.isSuperAdmin,
              );

              if (widget.statusFilter != null) {
                records = records
                    .where((r) => r['status'] == widget.statusFilter)
                    .toList();
              }

              _latestFilteredRecords = records;

              final displayedRecords = records.length <= _loadedCount
                  ? records
                  : records.sublist(0, _loadedCount);
              final hasMore = records.length > _loadedCount;

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Summary KPI Row
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      widget.horizontalPadding,
                      0,
                      widget.horizontalPadding,
                      16,
                    ),
                    child: HistoryKpiRow(
                      records: records,
                      primaryColor: widget.primaryColor,
                      statusFilter: widget.statusFilter,
                      onStatusFilterChanged: (status) {
                        setState(() => _loadedCount = _kHistoryPageSize);
                        widget.onStatusFilterChanged(status);
                      },
                    ),
                  ),
                  Expanded(
                    child: RefreshIndicator(
                      color: widget.primaryColor,
                      onRefresh: () async {
                        setState(() {
                          _loadedCount = _kHistoryPageSize;
                        });
                        await Future.delayed(const Duration(milliseconds: 300));
                      },
                      child: SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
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
                            if (hasMore)
                              Padding(
                                padding: const EdgeInsets.only(top: 16),
                                child: Center(
                                  child: Wrap(
                                    spacing: 12,
                                    runSpacing: 8,
                                    alignment: WrapAlignment.center,
                                    children: [
                                      OutlinedButton.icon(
                                        icon: const Icon(Icons.expand_more_rounded),
                                        label: Text('Load next 50 records (showing ${displayedRecords.length} of ${records.length})'),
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
                                        onPressed: () => setState(() => _loadedCount += _kHistoryPageSize),
                                      ),
                                      if (records.length - _loadedCount > _kHistoryPageSize)
                                        TextButton(
                                          onPressed: () => setState(() => _loadedCount = records.length),
                                          style: TextButton.styleFrom(
                                            foregroundColor: widget.primaryColor,
                                          ),
                                          child: Text('Load all (${records.length})'),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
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
      List<Map<String, dynamic>> records;
      if (_latestFilteredRecords != null && _latestFilteredRecords!.isNotEmpty) {
        records = List.from(_latestFilteredRecords!);
      } else {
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

        records = recordsFromAttendanceSnapshot(
          snap,
          _effectiveFilterBranchIds,
          isSuperAdmin: widget.isSuperAdmin,
        );
        if (widget.statusFilter != null) {
          records.removeWhere((r) => r['status'] != widget.statusFilter);
        }
      }

      if (records.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('No attendance records match the selected status filter.'),
            ),
          );
        }
        return;
      }

      final rows = <List<dynamic>>[
        ['# All times in Qatar Standard Time (UTC+3) - Generated by Chowking Admin (Powered by QORE ERP)'],
        [
          'Staff Name',
          'Email',
          'Date',
          'Scheduled Start',
          'Scheduled End',
          'Clock In (QST)',
          'Clock Out (QST)',
          'Status',
          'Total Hours',
          'Break Minutes',
          'Late Minutes',
          'Overtime Minutes'
        ],
      ];

      for (final r in records) {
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
      final startStr = '${widget.startDate.year}-${widget.startDate.month.toString().padLeft(2, '0')}-${widget.startDate.day.toString().padLeft(2, '0')}';
      final endStr = '${widget.endDate.year}-${widget.endDate.month.toString().padLeft(2, '0')}-${widget.endDate.day.toString().padLeft(2, '0')}';
      final fileName = 'attendance_report_${startStr}_to_$endStr.csv';

      await FileSaver.instance.saveFile(
        name: fileName,
        bytes: bytes,
        mimeType: MimeType.csv,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Attendance report downloaded ($fileName).'),
            backgroundColor: const Color(0xFF22C55E),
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
        final now = TimeUtils.nowQatar();
        final yesterday = DateTime(now.year, now.month, now.day)
            .subtract(const Duration(days: 1));
        final initialStart = start.isAfter(yesterday) ? yesterday : start;
        final initialEnd = end.isAfter(yesterday)
            ? yesterday
            : (end.isBefore(initialStart) ? initialStart : end);

        final range = await showDateRangePicker(
          context: context,
          firstDate: DateTime(2020),
          lastDate: yesterday,
          initialDateRange: DateTimeRange(start: initialStart, end: initialEnd),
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

class HistoryKpiRow extends StatelessWidget {
  final List<Map<String, dynamic>> records;
  final Color primaryColor;
  final String? statusFilter;
  final ValueChanged<String?>? onStatusFilterChanged;

  const HistoryKpiRow({
    super.key,
    required this.records,
    required this.primaryColor,
    this.statusFilter,
    this.onStatusFilterChanged,
  });

  @override
  Widget build(BuildContext context) {
    double totalHours = 0.0;
    int lateCount = 0;
    double overtimeHours = 0.0;
    int totalBreakMinutes = 0;

    for (final r in records) {
      final ci = HrSafety.date(r['clockIn']);
      final co = HrSafety.date(r['clockOut']);
      final double h = calculateAttendanceHours(
        storedHours: r['totalHoursWorked'],
        clockIn: ci,
        clockOut: co,
      );
      totalHours += h;

      final status = r['status'] as String? ?? '';
      if (status == 'late' || status == 'very_late') {
        lateCount++;
      }

      final otMin = (r['overtimeMinutes'] as num?)?.toInt() ?? 0;
      if (otMin > 0) {
        overtimeHours += otMin / 60.0;
      }

      totalBreakMinutes += extractAttendanceBreakMinutes(r);
    }

    final colors = context.appColors;

    final metrics = [
      LargeKpiMetric(
        label: 'Records in Scope',
        value: records.length.toString(),
        trend: statusFilter != null ? 'Filtered subset' : 'All logs',
        icon: Icons.list_alt_rounded,
        color: primaryColor,
        progress: 1.0,
        isSelected: statusFilter == null,
        onTap: onStatusFilterChanged != null ? () => onStatusFilterChanged!(null) : null,
        tooltip: 'Total attendance records in selected scope',
      ),
      LargeKpiMetric(
        label: 'Total Hours Worked',
        value: totalHours > 0 ? '${totalHours.toStringAsFixed(1)} hrs' : '0 hrs',
        trend: records.isNotEmpty ? 'Avg ${(totalHours / records.length).toStringAsFixed(1)}h/shift' : '0h/shift',
        icon: Icons.access_time_filled_rounded,
        color: const Color(0xFF22C55E),
        progress: 1.0,
        tooltip: 'Total payroll-aligned working hours',
      ),
      LargeKpiMetric(
        label: 'Total Breaks',
        value: totalBreakMinutes > 0 ? formatBreakDuration(totalBreakMinutes) : '0m',
        trend: 'Logged break time',
        icon: Icons.coffee_rounded,
        color: const Color(0xFFF97316),
        tooltip: 'Cumulative staff rest durations',
      ),
      LargeKpiMetric(
        label: 'Late Occurrences',
        value: lateCount.toString(),
        trend: lateCount == 0 ? 'Punctual' : 'Late arrivals',
        icon: Icons.timer_off_rounded,
        color: const Color(0xFFF59E0B),
        progress: records.isNotEmpty ? (lateCount / records.length).clamp(0.0, 1.0) : 0.0,
        isSelected: statusFilter == 'late',
        onTap: onStatusFilterChanged != null
            ? () => onStatusFilterChanged!(statusFilter == 'late' ? null : 'late')
            : null,
        tooltip: 'Arrivals flagged past rostered start',
      ),
      LargeKpiMetric(
        label: 'Overtime Logged',
        value: overtimeHours > 0 ? '${overtimeHours.toStringAsFixed(1)} hrs' : '0 hrs',
        trend: overtimeHours > 0 ? 'Extra duty' : 'Standard roster',
        icon: Icons.more_time_rounded,
        color: const Color(0xFF8B5CF6),
        progress: records.isNotEmpty ? (overtimeHours > 0 ? 1.0 : 0.0) : 0.0,
        isSelected: statusFilter == 'overtime',
        onTap: onStatusFilterChanged != null
            ? () => onStatusFilterChanged!(statusFilter == 'overtime' ? null : 'overtime')
            : null,
        tooltip: 'Total recorded overtime hours',
      ),
    ];

    return LargeKpiGrid(
      cardBg: colors.surface,
      glassBorder: colors.border,
      premiumShadow: colors.panelShadow(blur: 32, y: 12),
      appTextVariant: colors.textMuted,
      appText: colors.textPrimary,
      metrics: metrics,
    );
  }
}
