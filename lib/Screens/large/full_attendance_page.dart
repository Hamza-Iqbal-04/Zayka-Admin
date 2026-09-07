// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'package:web/web.dart' as web;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/LargeScreenSafeSection.dart';
import '../../Widgets/large_kpi_card.dart';
import '../../Widgets/large_segmented_tabs.dart';
import '../../services/staff/attendance_read_model.dart';
import '../../services/staff/hr_safety.dart';
import '../../services/staff/staff_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../Widgets/TimeUtils.dart';

// =============================================================================
// FULL ATTENDANCE PAGE — Industry-grade, shift-driven attendance view
// =============================================================================

// ── Shared safe data model ────────────────────────────────────────────────────
typedef AttendanceRow = AttendanceRowModel;

// ── Status definitions ─────────────────────────────────────────────────────────
const _statusColors = <String, Color>{
  'present': Color(0xFF22C55E),
  'early': Color(0xFF3B82F6),
  'late': Color(0xFFF59E0B),
  'very_late': Color(0xFFEF4444),
  'absent': Color(0xFF6B7280),
  'early_leave': Color(0xFFF97316),
  'overtime': Color(0xFF8B5CF6),
  'unscheduled_present': Color(0xFF8B5CF6),
  'day_off': Color(0xFF94A3B8),
  'scheduled': Color(0xFF06B6D4),
  'restaurant_closed': Color(0xFF64748B),
  // Leave statuses — distinct from both Present and Absent
  'approved_leave': Color(0xFF0EA5E9), // Sky-blue: paid leave, no deduction
  'unpaid_leave': Color(0xFFDC2626),   // Red: unpaid, daily rate deducted
};

const _statusLabels = <String, String>{
  'present': 'PRESENT',
  'early': 'EARLY',
  'late': 'LATE',
  'very_late': 'VERY LATE',
  'absent': 'ABSENT',
  'early_leave': 'EARLY LEAVE',
  'overtime': 'OVERTIME',
  'unscheduled_present': 'UNSCHEDULED',
  'day_off': 'DAY OFF',
  'scheduled': 'SCHEDULED',
  'restaurant_closed': 'CLOSED',
  // Leave statuses
  'approved_leave': 'ON LEAVE',
  'unpaid_leave': 'UNPAID LEAVE',
};

const _statusIcons = <String, IconData>{
  'present': Icons.check_circle_rounded,
  'early': Icons.arrow_circle_up_rounded,
  'late': Icons.timer_off_rounded,
  'very_late': Icons.running_with_errors_rounded,
  'absent': Icons.person_off_rounded,
  'early_leave': Icons.exit_to_app_rounded,
  'overtime': Icons.more_time_rounded,
  'unscheduled_present': Icons.person_add_rounded,
  'day_off': Icons.weekend_rounded,
  'scheduled': Icons.event_available_rounded,
  'restaurant_closed': Icons.store_mall_directory_rounded,
  // Leave statuses
  'approved_leave': Icons.event_available_rounded,
  'unpaid_leave': Icons.money_off_rounded,
};

// ── Page ──────────────────────────────────────────────────────────────────────
class FullAttendancePage extends StatefulWidget {
  final Color primaryColor;
  const FullAttendancePage({super.key, required this.primaryColor});

  @override
  State<FullAttendancePage> createState() => _FullAttendancePageState();
}

class _FullAttendancePageState extends State<FullAttendancePage>
    with SingleTickerProviderStateMixin {
  // ── Filters ──────────────────────────────────────────────────────────────
  late DateTime _start;
  late DateTime _end;
  String? _selectedStaffId; // email / null = all
  String? _filterStatus; // null = all
  String? _selectedBranchId; // null = all
  bool _showDayOff = false;
  bool _showClosed = false;

  // ── View (0=list, 1=grid) ─────────────────────────────────────────────────
  int _viewMode = 0;

  // ── View Data ─────────────────────────────────────────────────────────────
  List<AttendanceRow> _rows = [];

  // ── Reference Data (Loaded once) ──────────────────────────────────────────
  List<Map<String, dynamic>> _staffList = [];
  List<Map<String, dynamic>> _branchList = [];
  final Map<String, Map<String, dynamic>> _branchTimings = {};

  // ── Raw Data Cache ────────────────────────────────────────────────────────
  List<Map<String, dynamic>> _rawShifts = [];
  List<Map<String, dynamic>> _rawAttendance = [];

  bool _loading = true;
  bool _exporting = false;
  Object? _loadError;
  int _malformedRowCount = 0;

  final _staffService = StaffService();
  late final AnimationController _fadeCtrl;

  // ── Lifecycle ─────────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    _fadeCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 350));
    // [FIX] Use Qatar timezone for week calculation so the initial range
    // matches the restaurant's local date, not the device/server timezone.
    final now = TimeUtils.nowQatar();
    final mon = now.subtract(Duration(days: now.weekday - 1));
    _start = DateTime(mon.year, mon.month, mon.day);
    _end = _start.add(const Duration(days: 6));
    _init();
  }

  @override
  void dispose() {
    _fadeCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      await _loadReferenceData();
      await _fetchData();
      if (!mounted) return;
      setState(() => _loading = false);
      _fadeCtrl.forward(from: 0);
    } catch (e, stack) {
      LargeScreenErrorState.logTechnical('FullAttendancePage.init', e, stack);
      if (mounted) {
        setState(() {
          _loadError = e;
          _loading = false;
        });
      }
    }
  }

  /// Triggers a full network refresh (for Date Range changes or manual refresh)
  Future<void> _refreshData() async {
    _fadeCtrl.reset();
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      await _fetchData();
      if (!mounted) return;
      setState(() => _loading = false);
      _fadeCtrl.forward(from: 0);
    } catch (e, stack) {
      LargeScreenErrorState.logTechnical(
          'FullAttendancePage.refresh', e, stack);
      if (mounted) {
        setState(() {
          _loadError = e;
          _loading = false;
        });
      }
    }
  }

  // ── Reference data (staff + branches) ─────────────────────────────────────
  Future<void> _loadReferenceData() async {
    final results = await Future.wait([
      FirebaseFirestore.instance.collection('staff').get(),
      FirebaseFirestore.instance.collection('Branch').get(),
    ]);

    final staffSnap = results[0];
    final branchSnap = results[1];

    if (!mounted) return;

    _staffList = staffSnap.docs.map((d) {
      final data = d.data();
      return {
        'id': HrSafety.text(data['email'], fallback: d.id),
        'name': HrSafety.text(data['name'],
            fallback: HrSafety.text(data['email'], fallback: d.id)),
        'email': HrSafety.text(data['email'], fallback: d.id),
        'branchIds': HrSafety.stringList(data['branchIds']),
      };
    }).toList()
      ..sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));

    _branchList = branchSnap.docs.map((d) {
      final data = d.data();
      _branchTimings[d.id] = HrSafety.map(data['workingHours']);
      return {'id': d.id, 'name': HrSafety.text(data['name'], fallback: d.id)};
    }).toList();
  }

  // ── 1. Data Fetching (Network) ───────────────────────────────────────────
  Future<void> _fetchData() async {
    // 1. Fetch ALL shifts (unfiltered)
    _rawShifts = await _staffService.getShiftsForBranch();

    // 2. Fetch ALL attendance in date range
    final startStr = _dateStr(_start);
    final endStr = _dateStr(_end);

    final attSnap = await FirebaseFirestore.instance
        .collection('attendance')
        .where('date', isGreaterThanOrEqualTo: startStr)
        .where('date', isLessThanOrEqualTo: endStr)
        .orderBy('date')
        .get();

    _rawAttendance =
        attSnap.docs.map((d) => {...d.data(), '_docId': d.id}).toList();

    _rebuildRows(); // instantly build view models
  }

  // ── 2. View Construction (In-Memory, Sync) ────────────────────────────────
  void _rebuildRows() {
    var malformedRows = 0;
    // A. Client-side Branch Filter
    var validShifts = _rawShifts;
    var validAtt = _rawAttendance;

    if (_selectedBranchId != null && _selectedBranchId!.isNotEmpty) {
      validShifts = validShifts.where((s) {
        final ids = HrSafety.stringList(s['branchIds']);
        return ids.contains(_selectedBranchId);
      }).toList();

      validAtt = validAtt.where((d) {
        final ids = HrSafety.stringList(d['branchIds']);
        return ids.contains(_selectedBranchId);
      }).toList();
    }

    // B. Client-side Staff Filter
    if (_selectedStaffId != null && _selectedStaffId!.isNotEmpty) {
      final query = _selectedStaffId!.trim().toLowerCase();
      validShifts = validShifts.where((s) {
        return HrSafety.text(s['staffId']).trim().toLowerCase() == query;
      }).toList();

      validAtt = validAtt.where((d) {
        return HrSafety.text(d['staffId']).trim().toLowerCase() == query;
      }).toList();
    }

    // Build shiftMap: staffId → { dayOfWeek → shiftDoc }
    final Map<String, Map<int, Map<String, dynamic>>> shiftMap = {};
    for (final s in validShifts) {
      final sid = HrSafety.text(s['staffId']).trim();
      final dow = HrSafety.integer(s['dayOfWeek'], fallback: -1);
      if (sid.isEmpty) continue;
      if (dow < 1 || dow > 7) {
        malformedRows++;
        continue;
      }
      shiftMap.putIfAbsent(sid, () => {});
      final existing = shiftMap[sid]![dow];
      if (existing == null) {
        shiftMap[sid]![dow] = s;
      } else {
        final eTs =
            HrSafety.date(existing['lastUpdated'])?.millisecondsSinceEpoch ?? 0;
        final nTs =
            HrSafety.date(s['lastUpdated'])?.millisecondsSinceEpoch ?? 0;
        if (nTs > eTs) shiftMap[sid]![dow] = s;
      }
    }

    // Index attendance by "staffId_date"
    final Map<String, Map<String, dynamic>> attByKey = {};
    for (final data in validAtt) {
      final sid = HrSafety.text(data['staffId']).trim();
      final date = HrSafety.text(data['date']);
      if (date.isNotEmpty) attByKey['${sid}_$date'] = data;
    }

    // C. Build rows
    final rows = <AttendanceRow>[];
    final seenKeys = <String>{};

    var date = _start;
    while (!date.isAfter(_end)) {
      final ds = _dateStr(date);
      final dow = date.weekday;
      final dowKey = _dowKey(date);

      // Is restaurant open that day?
      bool restaurantOpen = true;
      if (_branchTimings.isNotEmpty) {
        final timings = _selectedBranchId != null
            ? _branchTimings[_selectedBranchId]
            : _branchTimings.values.first;
        final dayData = HrSafety.map(timings?[dowKey]);
        restaurantOpen = dayData['isOpen'] != false;
      }

      // Process scheduled staff
      for (final entry in shiftMap.entries) {
        final staffId = entry.key;
        final shift = entry.value[dow];
        if (shift == null) continue;

        final key = '${staffId}_$ds';
        seenKeys.add(key);

        final att = attByKey[key];
        final isOff = shift['isOff'] is bool ? shift['isOff'] as bool : false;
        final schStart = HrSafety.text(shift['startTime']).trim();
        final schEnd = HrSafety.text(shift['endTime']).trim();

        String status;
        DateTime? ci, co;
        int lateMin = 0, earlyMin = 0;
        String? docId;

        if (isOff) {
          status = 'day_off';
        } else if (att != null) {
          status = _normalizeAttendanceStatus(att['status'], 'present');
          ci = HrSafety.date(att['clockIn']);
          co = HrSafety.date(att['clockOut']);
          lateMin = HrSafety.integer(att['lateMinutes']);
          earlyMin = HrSafety.integer(att['earlyLeaveMinutes']);
          docId = HrSafety.text(att['_docId']);
        } else if (!restaurantOpen) {
          status = 'restaurant_closed';
        } else if (date.isBefore(DateTime.now())) {
          status = 'absent';
        } else {
          // ATT-1 FIX: Future dates with active shifts are 'scheduled', not 'day_off'.
          // This prevents inflating the Day Off count and gives managers an
          // accurate view of upcoming scheduled shifts.
          status = 'scheduled';
        }

        rows.add(AttendanceRow(
          date: ds,
          dayOfWeek: dow,
          staffId: staffId,
          staffName: HrSafety.text(shift['staffName'], fallback: staffId),
          staffEmail: HrSafety.text(shift['staffEmail']),
          scheduledStart: schStart.isEmpty ? null : schStart,
          scheduledEnd: schEnd.isEmpty ? null : schEnd,
          isScheduled: !isOff,
          clockIn: ci,
          clockOut: co,
          status: status,
          lateMinutes: lateMin,
          earlyLeaveMinutes: earlyMin,
          attendanceDocId: docId,
          isRestaurantOpen: restaurantOpen,
          payrollLocked: att == null ? false : HrSafety.isPayrollLocked(att),
        ));
      }

      // Orphan attendance records (no matching shift)
      for (final data in validAtt) {
        final sid = HrSafety.text(data['staffId']).trim();
        final attDate = HrSafety.text(data['date']);
        if (attDate != ds) continue;
        final key = '${sid}_$ds';
        if (seenKeys.contains(key)) continue;

        final attStatus =
            _normalizeAttendanceStatus(data['status'], 'unscheduled_present');
        rows.add(AttendanceRow(
          date: ds,
          dayOfWeek: dow,
          staffId: sid,
          staffName: HrSafety.text(data['staffName'], fallback: sid),
          staffEmail: HrSafety.text(data['staffEmail']),
          isScheduled: false,
          clockIn: HrSafety.date(data['clockIn']),
          clockOut: HrSafety.date(data['clockOut']),
          status: attStatus,
          lateMinutes: HrSafety.integer(data['lateMinutes']),
          earlyLeaveMinutes: HrSafety.integer(data['earlyLeaveMinutes']),
          attendanceDocId: HrSafety.text(data['_docId']),
          payrollLocked: HrSafety.isPayrollLocked(data),
        ));
        seenKeys.add(key);
      }

      date = date.isUtc
          ? DateTime.utc(date.year, date.month, date.day + 1)
          : DateTime(date.year, date.month, date.day + 1);
    }

    rows.sort((a, b) {
      final d = a.date.compareTo(b.date);
      return d != 0 ? d : a.staffName.compareTo(b.staffName);
    });

    if (mounted) {
      setState(() {
        _rows = rows;
        _malformedRowCount = malformedRows;
      });
    }
  }

  // ── Computed ──────────────────────────────────────────────────────────────
  List<AttendanceRow> get _filteredRows {
    var r = _rows;
    if (!_showDayOff) {
      r = r.where((x) => x.status != 'day_off').toList();
    }
    if (!_showClosed) {
      r = r.where((x) => x.status != 'restaurant_closed').toList();
    }
    if (_filterStatus != null) {
      r = r.where((x) => x.status == _filterStatus).toList();
    }
    return r;
  }

  int get _totalScheduled => _rows
      .where((r) =>
          r.isScheduled &&
          r.status != 'day_off' &&
          r.status != 'restaurant_closed')
      .length;
  // approved_leave = paid leave approved by manager (no salary deduction)
  // → counts as present so attendance rate is not penalised
  int get _totalPresent => _rows
      .where((r) => const {
            'present', 'early', 'late', 'very_late', 'overtime',
            'approved_leave',
          }.contains(r.status))
      .length;
  int get _totalLate =>
      _rows.where((r) => r.status == 'late' || r.status == 'very_late').length;
  // unpaid_leave = absence with salary deduction → counted with absent
  int get _totalAbsent =>
      _rows.where((r) => r.status == 'absent' || r.status == 'unpaid_leave').length;
  int get _totalOvertime => _rows.where((r) => r.status == 'overtime').length;
  int get _totalPending =>
      _rows.where((r) => r.status == 'unscheduled_present').length;
  int get _totalPayrollLocked => _rows.where((r) => r.payrollLocked).length;
  // Leave-specific KPIs (exposed for future KPI strip additions)
  int get _totalApprovedLeave =>
      _rows.where((r) => r.status == 'approved_leave').length;
  int get _totalUnpaidLeave =>
      _rows.where((r) => r.status == 'unpaid_leave').length;
  double get _rate =>
      _totalScheduled > 0 ? _totalPresent / _totalScheduled : 0.0;

  // _normalizeAttendanceStatus: validate via the canonical display set first
  // (which now includes approved_leave + unpaid_leave), then confirm the label
  // map knows how to render it. Unknown statuses fall back to 'fallback'.
  static String _normalizeAttendanceStatus(dynamic value, String fallback) {
    final normalized = HrSafety.normalizeStatus(value, fallback: fallback);
    // attendanceDisplayStatuses is the canonical source-of-truth set;
    // _statusLabels is a superset used for rendering.
    if (attendanceDisplayStatuses.contains(normalized) &&
        _statusLabels.containsKey(normalized)) {
      return normalized;
    }
    // Edge-case: known leave status but not in the label map (shouldn't happen
    // after this fix, but kept as a safety net).
    if (_statusLabels.containsKey(normalized)) return normalized;
    return fallback;
  }

  // ── Date helpers ──────────────────────────────────────────────────────────
  static String _dateStr(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _hhmm(DateTime? dt) {
    if (dt == null) return '—';
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  static String _fmtDate(DateTime d) {
    const m = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    return '${d.day} ${m[d.month - 1]} ${d.year}';
  }

  static String _dayName(int wd) =>
      ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][wd - 1];

  static String _dowKey(DateTime d) => [
        'monday',
        'tuesday',
        'wednesday',
        'thursday',
        'friday',
        'saturday',
        'sunday'
      ][d.weekday - 1];

  void _setThisWeek() {
    // [FIX] Use Qatar timezone for consistency
    final now = TimeUtils.nowQatar();
    final mon = now.subtract(Duration(days: now.weekday - 1));
    setState(() {
      _start = DateTime(mon.year, mon.month, mon.day);
      _end = _start.add(const Duration(days: 6));
    });
    _refreshData();
  }

  void _setLastWeek() {
    // [FIX] Use Qatar timezone for consistency
    final now = TimeUtils.nowQatar();
    final mon = now.subtract(Duration(days: now.weekday - 1 + 7));
    setState(() {
      _start = DateTime(mon.year, mon.month, mon.day);
      _end = _start.add(const Duration(days: 6));
    });
    _refreshData();
  }

  void _setThisMonth() {
    // [FIX] Use Qatar timezone for consistency
    final now = TimeUtils.nowQatar();
    setState(() {
      _start = DateTime(now.year, now.month, 1);
      _end = DateTime(now.year, now.month + 1, 0);
    });
    _refreshData();
  }

  // ── Exports ───────────────────────────────────────────────────────────────

  Future<void> _exportCsv() async {
    setState(() => _exporting = true);
    try {
      final rows = [
        [
          'Date',
          'Day',
          'Employee',
          'Email',
          'Scheduled',
          'Clock In',
          'Clock Out',
          'Hours',
          'Late (min)',
          'Status',
          'Scheduled?'
        ],
      ];
      for (final r in _filteredRows) {
        // [FIX] Use stored totalHoursWorked (capped, payroll-aligned) to match
        // what AttendanceScreen CSV and payroll use. Fall back to raw diff for
        // legacy records that predate the field.
        final storedH = r.totalHoursWorked;
        final h = storedH > 0
            ? storedH.toStringAsFixed(2)
            : (r.clockIn != null && r.clockOut != null)
                ? (r.clockOut!.difference(r.clockIn!).inMinutes / 60)
                    .toStringAsFixed(2)
                : '';
        rows.add([
          r.date,
          _dayName(r.dayOfWeek),
          r.staffName,
          r.staffEmail,
          r.scheduledStart != null
              ? '${r.scheduledStart}–${r.scheduledEnd}'
              : '',
          _hhmm(r.clockIn),
          _hhmm(r.clockOut),
          h,
          '${r.lateMinutes}',
          _statusLabels[r.status] ?? r.status,
          r.isScheduled ? 'Yes' : 'No',
        ]);
      }
      final csv = rows
          .map(
              (row) => row.map((c) => '"${c.replaceAll('"', '""')}"').join(','))
          .join('\n');
      final bytes = utf8.encode(csv);
      final uint8 = Uint8List.fromList(bytes);
      final blob = web.Blob([uint8.toJS].toJS, web.BlobPropertyBag(type: 'text/csv'));
      final url = web.URL.createObjectURL(blob);
      final anchor = web.document.createElement('a') as web.HTMLAnchorElement;
      anchor.href = url;
      anchor.download = 'attendance_report.csv';
      anchor.click();
      web.URL.revokeObjectURL(url);
    } catch (e, stack) {
      LargeScreenErrorState.logTechnical(
          'FullAttendancePage.exportCsv', e, stack);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content:
                Text('Attendance CSV could not be exported. Please retry.'),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportPdf() async {
    setState(() => _exporting = true);
    try {
      final doc = pw.Document();
      // Sanitize unicode characters that break default PDF fonts
      String safeStr(String s) => s.replaceAll('–', '-').replaceAll('—', '-');

      const hdr = [
        'Date',
        'Day',
        'Employee',
        'Shift',
        'In',
        'Out',
        'Hours',
        'Status'
      ];
      final data = _filteredRows.map((r) {
        // [FIX] Use stored totalHoursWorked for PDF export — same fix as CSV.
        final storedH = r.totalHoursWorked;
        final h = storedH > 0
            ? '${storedH.truncate()}h ${((storedH - storedH.truncateToDouble()) * 60).round()}m'
            : r.clockIn != null && r.clockOut != null
                ? '${r.clockOut!.difference(r.clockIn!).inHours}h ${r.clockOut!.difference(r.clockIn!).inMinutes % 60}m'
                : r.clockIn != null
                    ? 'Active'
                    : '-';
        return [
          r.date,
          _dayName(r.dayOfWeek),
          safeStr(r.staffName),
          r.scheduledStart != null
              ? '${r.scheduledStart}-${r.scheduledEnd}'
              : '-',
          safeStr(_hhmm(r.clockIn)),
          safeStr(_hhmm(r.clockOut)),
          h,
          _statusLabels[r.status] ?? r.status,
        ];
      }).toList();

      final primary = PdfColor.fromInt(0xFF7C3AED);

      pw.Widget pdfKpi(String label, String value, PdfColor color) {
        return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(label.toUpperCase(),
                  style: pw.TextStyle(
                      fontSize: 8,
                      color: PdfColors.grey700,
                      fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 2),
              pw.Text(value,
                  style: pw.TextStyle(
                      fontSize: 16,
                      color: color,
                      fontWeight: pw.FontWeight.bold)),
            ]);
      }

      doc.addPage(pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape.applyMargin(
            left: 1 * PdfPageFormat.cm,
            top: 1 * PdfPageFormat.cm,
            right: 1 * PdfPageFormat.cm,
            bottom: 1 * PdfPageFormat.cm),
        header: (ctx) => pw
            .Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('ATTENDANCE REPORT',
                    style: pw.TextStyle(
                        color: primary,
                        fontSize: 20,
                        fontWeight: pw.FontWeight.bold)),
                pw.Text('Generated: ${safeStr(_fmtDate(DateTime.now()))}',
                    style: const pw.TextStyle(
                        color: PdfColors.grey700, fontSize: 10)),
              ]),
          pw.SizedBox(height: 4),
          pw.Text(
              'Period: ${safeStr(_fmtDate(_start))} - ${safeStr(_fmtDate(_end))}',
              style:
                  const pw.TextStyle(fontSize: 11, color: PdfColors.grey800)),
          pw.SizedBox(height: 12),
          pw.Container(
              padding:
                  const pw.EdgeInsets.symmetric(vertical: 12, horizontal: 24),
              decoration: pw.BoxDecoration(
                  color: PdfColors.grey100,
                  borderRadius:
                      const pw.BorderRadius.all(pw.Radius.circular(8)),
                  border: pw.Border.all(color: PdfColors.grey300, width: 0.5)),
              child: pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pdfKpi('Scheduled', '$_totalScheduled', primary),
                    pdfKpi('Present', '$_totalPresent',
                        PdfColor.fromInt(0xFF22C55E)),
                    pdfKpi('Late', '$_totalLate', PdfColor.fromInt(0xFFF59E0B)),
                    pdfKpi('Absent', '$_totalAbsent',
                        PdfColor.fromInt(0xFFEF4444)),
                    pdfKpi('Rate', '${(_rate * 100).toStringAsFixed(3)}%',
                        primary),
                  ])),
          pw.SizedBox(height: 20),
        ]),
        build: (ctx) => [
          pw.TableHelper.fromTextArray(
              headers: hdr,
              data: data,
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
              headerStyle: pw.TextStyle(
                  fontWeight: pw.FontWeight.bold,
                  fontSize: 9,
                  color: PdfColors.white),
              headerDecoration: pw.BoxDecoration(color: primary),
              cellStyle: const pw.TextStyle(fontSize: 8),
              cellPadding:
                  const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              rowDecoration: const pw.BoxDecoration(
                  border: pw.Border(
                      bottom:
                          pw.BorderSide(color: PdfColors.grey200, width: 0.5))),
              cellAlignments: {
                0: pw.Alignment.centerLeft,
                1: pw.Alignment.centerLeft,
                2: pw.Alignment.centerLeft,
                3: pw.Alignment.center,
                4: pw.Alignment.center,
                5: pw.Alignment.center,
                6: pw.Alignment.center,
                7: pw.Alignment.centerLeft,
              }),
        ],
      ));
      await Printing.layoutPdf(
          onLayout: (_) async => doc.save(), name: 'attendance_report.pdf');
    } catch (e, stack) {
      LargeScreenErrorState.logTechnical(
          'FullAttendancePage.exportPdf', e, stack);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content:
                Text('Attendance PDF could not be exported. Please retry.'),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  // ── BUILD ─────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final pc = isDark ? theme.colorScheme.primary : widget.primaryColor;
    final fr = _filteredRows;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Column(children: [
        LargeScreenSafeSection(
          source: 'FullAttendancePage.header',
          title: 'Attendance controls unavailable',
          message:
              'The attendance controls could not refresh safely. Please retry.',
          onRetry: _init,
          childBuilder: () => _buildHeader(theme, pc),
        ),
        LargeScreenSafeSection(
          source: 'FullAttendancePage.metrics',
          title: 'Attendance metrics unavailable',
          message:
              'Attendance metrics could not refresh safely. The records below may still be available.',
          onRetry: _refreshData,
          childBuilder: () => _buildKpiStrip(theme, isDark, pc),
        ),
        LargeScreenSafeSection(
          source: 'FullAttendancePage.filters',
          title: 'Attendance filters unavailable',
          message: 'Filter controls could not refresh safely.',
          onRetry: _refreshData,
          childBuilder: () => _buildFilterStrip(theme, isDark, pc),
        ),
        Expanded(
          child: _loadError != null
              ? LargeScreenErrorState(
                  title: 'Attendance could not refresh',
                  message:
                      'This attendance report could not load safely. Please retry or refresh the page.',
                  source: 'FullAttendancePage.body',
                  error: _loadError,
                  onRetry: _init,
                )
              : _loading
                  ? Center(child: CircularProgressIndicator(color: pc))
                  : fr.isEmpty
                      ? _emptyState(theme, pc)
                      : FadeTransition(
                          opacity: _fadeCtrl,
                          child: LargeScreenSafeSection(
                            source: 'FullAttendancePage.records',
                            title: 'Attendance records unavailable',
                            message:
                                'This attendance view could not refresh safely. Try list/grid or refresh the page.',
                            onRetry: _refreshData,
                            childBuilder: () => _viewMode == 1
                                ? _buildWeeklyGrid(context, fr, theme, pc)
                                : SingleChildScrollView(
                                    padding: const EdgeInsets.fromLTRB(
                                        20, 16, 20, 28),
                                    child: _buildTable(context, fr, theme, pc),
                                  ),
                          ),
                        ),
        ),
      ]),
    );
  }

  // ── Header ────────────────────────────────────────────────────────────────
  Widget _buildHeader(ThemeData theme, Color pc) {
    final colors = context.appColors;
    return Container(
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
      child: Row(children: [
        // Back
        IconButton(
          icon: Icon(Icons.arrow_back_ios_new_rounded,
              size: 18, color: theme.textTheme.bodyLarge?.color),
          onPressed: () => Navigator.pop(context),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          splashRadius: 20,
        ),
        const SizedBox(width: 16),
        // Title
        Expanded(
          child: Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Attendance report',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0,
                  color: colors.textPrimary,
                ),
              ),
              _toolbarBadge(
                Icons.date_range_rounded,
                '${_fmtDate(_start)} - ${_fmtDate(_end)}',
                pc,
                theme,
              ),
              if (_malformedRowCount > 0)
                _toolbarBadge(
                  Icons.info_outline_rounded,
                  '$_malformedRowCount row${_malformedRowCount == 1 ? '' : 's'} skipped',
                  const Color(0xFFF59E0B),
                  theme,
                ),
            ],
          ),
        ),
        // View toggle
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 220),
          child: SizedBox(
            width: 220,
            child: QoreLargeSegmentedTabs(
              selectedIndex: _viewMode,
              labels: const ['List', 'Grid'],
              icons: const [
                Icons.list_alt_rounded,
                Icons.grid_view_rounded,
              ],
              compact: true,
              onSelected: (mode) => setState(() => _viewMode = mode),
            ),
          ),
        ),
        const SizedBox(width: 12),
        // Refresh
        _headerAction(
          Icons.refresh_rounded,
          'Refresh',
          pc,
          theme,
          _loading ? null : _refreshData,
        ),
        const SizedBox(width: 8),
        // Exports
        if (_exporting)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: pc)),
          )
        else ...[
          _exportBtn(Icons.table_chart_outlined, 'CSV', const Color(0xFF22C55E),
              _exportCsv),
          const SizedBox(width: 8),
          _exportBtn(Icons.picture_as_pdf_outlined, 'PDF',
              const Color(0xFFEF4444), _exportPdf),
        ],
        const SizedBox(width: 8),
      ]),
    );
  }

  Widget _toolbarBadge(
    IconData icon,
    String label,
    Color color,
    ThemeData theme,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.w800,
          ),
        ),
      ]),
    );
  }

  Widget _headerAction(IconData icon, String tooltip, Color pc, ThemeData theme,
      VoidCallback? onTap) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: theme.dividerColor),
          ),
          child: Icon(icon, size: 17, color: theme.hintColor),
        ),
      ),
    );
  }

  Widget _exportBtn(
          IconData icon, String label, Color color, VoidCallback onTap) =>
      ElevatedButton.icon(
        onPressed: onTap,
        icon: Icon(icon, size: 14),
        label: Text(label),
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          elevation: 0,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
        ),
      );

  // ── KPI Strip ─────────────────────────────────────────────────────────────
  Widget _buildKpiStrip(ThemeData theme, bool isDark, Color pc) {
    final colors = context.appColors;
    final metrics = [
      LargeKpiMetric(
        label: 'Scheduled',
        value: '$_totalScheduled',
        trend: 'Rostered shifts',
        icon: Icons.calendar_today_rounded,
        color: pc,
        progress: _totalScheduled == 0 ? 0.0 : 1.0,
      ),
      LargeKpiMetric(
        label: 'Present',
        value: '$_totalPresent',
        trend: '${(_rate * 100).toStringAsFixed(3)}% rate',
        icon: Icons.check_circle_rounded,
        color: const Color(0xFF22C55E),
        progress: _rate.clamp(0.0, 1.0),
      ),
      LargeKpiMetric(
        label: 'Late',
        value: '$_totalLate',
        trend: _totalLate == 0 ? 'On time' : 'Needs review',
        icon: Icons.timer_off_rounded,
        color: const Color(0xFFF59E0B),
        progress: _totalScheduled == 0 ? 0.0 : (_totalLate / _totalScheduled).clamp(0.0, 1.0),
      ),
      LargeKpiMetric(
        label: 'Absent',
        value: '$_totalAbsent',
        trend: _totalAbsent == 0 ? 'No absence' : 'Follow up',
        icon: Icons.person_off_rounded,
        color: const Color(0xFFEF4444),
        progress: _totalScheduled == 0 ? 0.0 : (_totalAbsent / _totalScheduled).clamp(0.0, 1.0),
      ),
      LargeKpiMetric(
        label: 'Overtime',
        value: '$_totalOvertime',
        trend: 'Extra hours',
        icon: Icons.more_time_rounded,
        color: const Color(0xFF8B5CF6),
        progress: _totalScheduled == 0 ? 0.0 : (_totalOvertime / _totalScheduled).clamp(0.0, 1.0),
      ),
      LargeKpiMetric(
        label: 'Pending',
        value: '$_totalPending',
        trend: _totalPending == 0 ? 'Clear' : 'Approval needed',
        icon: Icons.pending_actions_rounded,
        color: const Color(0xFFF59E0B),
        progress: _totalScheduled == 0 ? 0.0 : (_totalPending / _totalScheduled).clamp(0.0, 1.0),
      ),
      LargeKpiMetric(
        label: 'Locked',
        value: '$_totalPayrollLocked',
        trend: 'Payroll protected',
        icon: Icons.lock_clock_rounded,
        color: const Color(0xFF0EA5E9),
        progress: _rows.isEmpty
            ? 0.0
            : (_totalPayrollLocked / _rows.length).clamp(0.0, 1.0),
      ),
      // Leave KPIs — added so managers see leave at a glance alongside presence
      LargeKpiMetric(
        label: 'On Leave',
        value: '$_totalApprovedLeave',
        trend: 'Paid • No deduction',
        icon: Icons.event_available_rounded,
        color: const Color(0xFF0EA5E9),
        progress: _totalScheduled == 0
            ? 0.0
            : (_totalApprovedLeave / _totalScheduled).clamp(0.0, 1.0),
      ),
      LargeKpiMetric(
        label: 'Unpaid Leave',
        value: '$_totalUnpaidLeave',
        trend: 'Salary deducted',
        icon: Icons.money_off_rounded,
        color: const Color(0xFFDC2626),
        progress: _totalScheduled == 0
            ? 0.0
            : (_totalUnpaidLeave / _totalScheduled).clamp(0.0, 1.0),
      ),
    ];

    return Container(
      color: isDark ? Colors.white.withValues(alpha: 0.02) : Colors.grey.shade50,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      child: LargeKpiGrid(
        metrics: metrics,
        cardBg: colors.surface,
        glassBorder: colors.border,
        premiumShadow: colors.panelShadow(blur: 14),
        appTextVariant: colors.textSecondary,
        appText: colors.textPrimary,
      ),
    );
  }

  // ── Filter Strip ──────────────────────────────────────────────────────────
  Widget _buildFilterStrip(ThemeData theme, bool isDark, Color pc) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _quickBtn('This Week', _setThisWeek, theme, pc),
          _quickBtn('Last Week', _setLastWeek, theme, pc),
          _quickBtn('This Month', _setThisMonth, theme, pc),
          _dateChip(theme, pc),
          _staffChip(theme, pc),
          _statusChip(theme, pc),
          if (_branchList.length > 1) _branchChip(theme, pc),
          _toggleChip(
            'Day Off',
            _showDayOff,
            Icons.weekend_rounded,
            const Color(0xFF94A3B8),
            () => setState(() => _showDayOff = !_showDayOff),
            theme,
          ),
          _toggleChip(
            'Closed',
            _showClosed,
            Icons.store_mall_directory_rounded,
            const Color(0xFF64748B),
            () => setState(() => _showClosed = !_showClosed),
            theme,
          ),
          if (_selectedStaffId != null ||
              _selectedBranchId != null ||
              _filterStatus != null)
            _clearBtn(theme, pc),
        ],
      ),
    );
  }

  Widget _clearBtn(ThemeData theme, Color pc) {
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedStaffId = null;
          _selectedBranchId = null;
          _filterStatus = null;
        });
        _rebuildRows();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFEF4444).withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFEF4444).withValues(alpha: 0.25)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.clear_rounded, size: 12, color: Color(0xFFEF4444)),
          const SizedBox(width: 5),
          const Text('Clear Filters',
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFFEF4444))),
        ]),
      ),
    );
  }

  Widget _quickBtn(String label, VoidCallback fn, ThemeData theme, Color pc) {
    return OutlinedButton(
      onPressed: fn,
      style: OutlinedButton.styleFrom(
        foregroundColor: theme.textTheme.bodyMedium?.color,
        side: BorderSide(color: theme.dividerColor),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        elevation: 0,
      ),
      child: Text(label),
    );
  }

  Widget _toggleChip(String label, bool active, IconData icon, Color color,
      VoidCallback onTap, ThemeData theme) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? color.withValues(alpha: 0.1)
              : Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF303134)
                  : Colors.white,
          border: Border.all(
              color: active ? color.withValues(alpha: 0.4) : theme.dividerColor),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 12, color: active ? color : theme.hintColor),
          const SizedBox(width: 5),
          Text(label,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: active ? color : theme.hintColor)),
        ]),
      ),
    );
  }

  // ── Filter chip builders ───────────────────────────────────────────────────
  Widget _dateChip(ThemeData theme, Color pc) {
    return _chip(
      theme,
      Icons.date_range_rounded,
      '${_fmtDate(_start)} → ${_fmtDate(_end)}',
      pc,
      true,
      () async {
        final r = await showDateRangePicker(
          context: context,
          firstDate: DateTime(2024),
          lastDate: DateTime.now().add(const Duration(days: 1)),
          initialDateRange: DateTimeRange(start: _start, end: _end),
          builder: (c, child) => Theme(
              data: Theme.of(c).copyWith(
                  colorScheme: Theme.of(c).colorScheme.copyWith(primary: pc)),
              child: child!),
        );
        if (r != null && mounted) {
          if (r.end.difference(r.start).inDays > 90) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Please choose a date range of 90 days or less.'),
                backgroundColor: Color(0xFFF59E0B),
              ),
            );
            return;
          }
          setState(() {
            _start = r.start;
            _end = r.end;
          });
          _refreshData();
        }
      },
    );
  }

  Widget _staffChip(ThemeData theme, Color pc) {
    // Only show staff filtered to selected branch
    final filtered = _selectedBranchId != null
        ? _staffList.where((s) {
            final ids = HrSafety.stringList(s['branchIds']);
            return ids.contains(_selectedBranchId);
          }).toList()
        : _staffList;

    final label = _selectedStaffId == null
        ? 'All Employees'
        : (filtered
                .where((s) => s['id'] == _selectedStaffId)
                .firstOrNull?['name'] as String?) ??
            _selectedStaffId!;

    return PopupMenuButton<String?>(
      tooltip: '',
      onSelected: (v) {
        setState(() => _selectedStaffId = v);
        _rebuildRows();
      },
      itemBuilder: (_) => [
        const PopupMenuItem<String?>(value: null, child: Text('All Employees')),
        ...filtered.map((s) => PopupMenuItem<String?>(
            value: s['id'] as String,
            child: Row(children: [
              CircleAvatar(
                radius: 12,
                backgroundColor: pc.withValues(alpha: 0.15),
                child: Text(
                    (s['name'] as String).isNotEmpty
                        ? (s['name'] as String)[0].toUpperCase()
                        : '?',
                    style: TextStyle(
                        fontSize: 10, fontWeight: FontWeight.w700, color: pc)),
              ),
              const SizedBox(width: 10),
              Flexible(
                  child: Text(s['name'] as String,
                      overflow: TextOverflow.ellipsis)),
            ]))),
      ],
      child: _chipWidget(theme, Icons.person_search_rounded, label, pc,
          _selectedStaffId != null),
    );
  }

  Widget _statusChip(ThemeData theme, Color pc) {
    final active = _filterStatus != null;
    final label = active
        ? (_statusLabels[_filterStatus!] ?? _filterStatus!)
        : 'All Statuses';
    final color = active ? (_statusColors[_filterStatus!] ?? pc) : pc;
    return PopupMenuButton<String?>(
      tooltip: '',
      onSelected: (v) => setState(() => _filterStatus = v),
      itemBuilder: (_) => [
        const PopupMenuItem<String?>(value: null, child: Text('All Statuses')),
        ..._statusLabels.entries.map((e) => PopupMenuItem<String?>(
              value: e.key,
              child: Row(children: [
                Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                        color: _statusColors[e.key] ?? pc,
                        borderRadius: BorderRadius.circular(3))),
                const SizedBox(width: 10),
                Text(e.value),
              ]),
            )),
      ],
      child:
          _chipWidget(theme, Icons.filter_list_rounded, label, color, active),
    );
  }

  Widget _branchChip(ThemeData theme, Color pc) {
    final label = _selectedBranchId == null
        ? 'All Branches'
        : (_branchList
                .where((b) => b['id'] == _selectedBranchId)
                .firstOrNull?['name'] as String?) ??
            _selectedBranchId!;
    return PopupMenuButton<String?>(
      tooltip: '',
      onSelected: (v) {
        setState(() {
          _selectedBranchId = v;
          // Reset staff if it doesn't belong to new branch
          if (_selectedStaffId != null && v != null) {
            final staff = _staffList
                .where((s) => s['id'] == _selectedStaffId)
                .firstOrNull;
            if (staff != null) {
              final ids = HrSafety.stringList(staff['branchIds']);
              if (!ids.contains(v)) _selectedStaffId = null;
            }
          }
        });
        _rebuildRows();
      },
      itemBuilder: (_) => [
        const PopupMenuItem<String?>(value: null, child: Text('All Branches')),
        ..._branchList.map((b) => PopupMenuItem<String?>(
            value: b['id'] as String, child: Text(b['name'] as String))),
      ],
      child: _chipWidget(
          theme, Icons.business_rounded, label, pc, _selectedBranchId != null),
    );
  }

  Widget _chip(ThemeData theme, IconData icon, String label, Color pc,
      bool active, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: _chipWidget(theme, icon, label, pc, active),
    );
  }

  Widget _chipWidget(
      ThemeData theme, IconData icon, String label, Color pc, bool active) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        border: Border.all(
            color: active ? pc.withValues(alpha: 0.5) : theme.dividerColor),
        borderRadius: BorderRadius.circular(10),
        color: active
            ? pc.withValues(alpha: 0.08)
            : Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF303134)
                : Colors.white,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: active ? pc : theme.hintColor),
        const SizedBox(width: 7),
        Text(label,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: active ? pc : theme.textTheme.bodyMedium?.color)),
        const SizedBox(width: 4),
        Icon(Icons.keyboard_arrow_down_rounded,
            size: 15, color: active ? pc.withValues(alpha: 0.7) : theme.hintColor),
      ]),
    );
  }

  // ── List table ────────────────────────────────────────────────────────────
  Widget _buildTable(BuildContext context, List<AttendanceRow> rows,
      ThemeData theme, Color pc) {
    const hLbl =
        TextStyle(fontSize: 9, fontWeight: FontWeight.w900, letterSpacing: 1.1);
    final hc = theme.hintColor.withValues(alpha: 0.5);

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.dividerColor),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 12,
              offset: const Offset(0, 4)),
        ],
      ),
      child: Column(children: [
        // Table header
        Container(
          decoration: BoxDecoration(
            color: theme.hintColor.withValues(alpha: 0.04),
            borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(16), topRight: Radius.circular(16)),
            border: Border(bottom: BorderSide(color: theme.dividerColor)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
          child: Row(children: [
            Expanded(
                flex: 2, child: Text('DATE', style: hLbl.copyWith(color: hc))),
            Expanded(
                flex: 3,
                child: Text('EMPLOYEE', style: hLbl.copyWith(color: hc))),
            Expanded(
                flex: 2,
                child:
                    Text('SCHEDULED SHIFT', style: hLbl.copyWith(color: hc))),
            Expanded(
                flex: 2,
                child: Text('CLOCK IN', style: hLbl.copyWith(color: hc))),
            Expanded(
                flex: 2,
                child: Text('CLOCK OUT', style: hLbl.copyWith(color: hc))),
            Expanded(
                flex: 2, child: Text('HOURS', style: hLbl.copyWith(color: hc))),
            Expanded(
                flex: 2,
                child: Text('STATUS', style: hLbl.copyWith(color: hc))),
          ]),
        ),
        ...rows
            .asMap()
            .entries
            .map((e) => _tableRow(e.value, theme, pc, e.key.isOdd)),
      ]),
    );
  }

  Widget _tableRow(AttendanceRow r, ThemeData theme, Color pc, bool alt) {
    final sColor = _statusColors[r.status] ?? theme.hintColor;
    final sLabel = _statusLabels[r.status] ?? r.status.toUpperCase();
    final sIcon = _statusIcons[r.status] ?? Icons.circle;
    final shiftStr = r.scheduledStart != null
        ? '${r.scheduledStart} – ${r.scheduledEnd ?? ''}'
        : '—';
    // [FIX] Use stored totalHoursWorked for the hours column
    final storedH = r.totalHoursWorked;
    final hoursStr = storedH > 0
        ? '${storedH.truncate()}h ${((storedH - storedH.truncateToDouble()) * 60).round()}m'
        : r.clockIn != null && r.clockOut != null
            ? '${r.clockOut!.difference(r.clockIn!).inHours}h ${r.clockOut!.difference(r.clockIn!).inMinutes % 60}m'
            : r.clockIn != null
                ? 'Active'
                : '—';
    final isDimmed = r.status == 'day_off' || r.status == 'restaurant_closed';
    final isAbsent = r.status == 'absent';

    return Opacity(
      opacity: isDimmed ? 0.4 : 1.0,
      child: Container(
        decoration: BoxDecoration(
          color: isAbsent
              ? const Color(0xFFEF4444).withValues(alpha: 0.04)
              : alt
                  ? theme.hintColor.withValues(alpha: 0.02)
                  : null,
          border: Border(bottom: BorderSide(color: theme.dividerColor)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
          child: Row(children: [
            // Date
            Expanded(
                flex: 2,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(r.date,
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: theme.textTheme.bodyLarge?.color)),
                      Text(_dayName(r.dayOfWeek),
                          style: TextStyle(
                              fontSize: 9,
                              color: theme.hintColor,
                              fontWeight: FontWeight.w600)),
                    ])),
            // Employee
            Expanded(
                flex: 3,
                child: Row(children: [
                  CircleAvatar(
                    radius: 14,
                    backgroundColor: sColor.withValues(alpha: 0.15),
                    child: Text(
                        r.staffName.isNotEmpty
                            ? r.staffName[0].toUpperCase()
                            : '?',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: sColor)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(r.staffName,
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: theme.textTheme.bodyLarge?.color),
                            overflow: TextOverflow.ellipsis),
                        Text(r.staffEmail,
                            style:
                                TextStyle(fontSize: 9, color: theme.hintColor),
                            overflow: TextOverflow.ellipsis),
                      ])),
                ])),
            // Shift
            Expanded(
                flex: 2,
                child: Row(children: [
                  if (r.scheduledStart != null) ...[
                    Icon(Icons.schedule_rounded,
                        size: 11, color: theme.hintColor.withValues(alpha: 0.5)),
                    const SizedBox(width: 4),
                  ],
                  Flexible(
                      child: Text(shiftStr,
                          style:
                              TextStyle(fontSize: 11, color: theme.hintColor))),
                ])),
            // Clock In
            Expanded(
                flex: 2,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                                color: r.clockIn != null
                                    ? const Color(0xFF22C55E)
                                    : theme.dividerColor,
                                shape: BoxShape.circle)),
                        const SizedBox(width: 5),
                        Text(_hhmm(r.clockIn),
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: r.clockIn != null
                                    ? const Color(0xFF22C55E)
                                    : theme.hintColor)),
                      ]),
                      if (r.lateMinutes > 0)
                        Padding(
                          padding: const EdgeInsets.only(left: 11),
                          child: Text('+${r.lateMinutes}m late',
                              style: const TextStyle(
                                   fontSize: 9,
                                   color: Color(0xFFF59E0B),
                                   fontWeight: FontWeight.w700)),
                        ),
                    ])),
            // Clock Out
            Expanded(
                flex: 2,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                                color: r.clockOut != null
                                    ? const Color(0xFFEF4444)
                                    : theme.dividerColor,
                                shape: BoxShape.circle)),
                        const SizedBox(width: 5),
                        Text(_hhmm(r.clockOut),
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: r.clockOut != null
                                    ? const Color(0xFFEF4444)
                                    : theme.hintColor)),
                      ]),
                      if (r.earlyLeaveMinutes > 0)
                        Padding(
                          padding: const EdgeInsets.only(left: 11),
                          child: Text('-${r.earlyLeaveMinutes}m early',
                              style: const TextStyle(
                                  fontSize: 9,
                                  color: Color(0xFFF97316),
                                  fontWeight: FontWeight.w700)),
                        ),
                    ])),
            // Hours
            Expanded(
                flex: 2,
                child: Text(hoursStr,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: theme.textTheme.bodyLarge?.color))),
            // Status
            Expanded(
                flex: 2,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: sColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: sColor.withValues(alpha: 0.3)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(sIcon, size: 10, color: sColor),
                    const SizedBox(width: 5),
                    Flexible(
                        child: Text(sLabel,
                            style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                                color: sColor),
                            overflow: TextOverflow.ellipsis)),
                  ]),
                )),
          ]),
        ),
      ),
    );
  }

  // ── Weekly Grid ───────────────────────────────────────────────────────────
  Widget _buildWeeklyGrid(BuildContext context, List<AttendanceRow> rows,
      ThemeData theme, Color pc) {
    final isDark = theme.brightness == Brightness.dark;

    final seenStaff = <String>[];
    final staffNames = <String, String>{};
    for (final r in rows) {
      if (!seenStaff.contains(r.staffId)) {
        seenStaff.add(r.staffId);
        staffNames[r.staffId] = r.staffName;
      }
    }

    final dates = <String>[];
    var d = _start;
    while (!d.isAfter(_end)) {
      dates.add(_dateStr(d));
      d = d.isUtc
          ? DateTime.utc(d.year, d.month, d.day + 1)
          : DateTime(d.year, d.month, d.day + 1);
    }

    final idx = <String, AttendanceRow>{};
    for (final r in rows) {
      idx['${r.staffId}_${r.date}'] = r;
    }

    const cellW = 72.0;
    const nameW = 180.0;
    const rowH = 44.0;
    // [FIX] Use Qatar timezone so "today" highlight matches the restaurant date
    final today = _dateStr(TimeUtils.nowQatar());

    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Column headers (dates)
          Row(children: [
            SizedBox(
                width: nameW,
                child: Text('EMPLOYEE',
                    style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w900,
                        color: theme.hintColor,
                        letterSpacing: 1.2))),
            ...dates.map((ds) {
              final dt = DateTime.parse(ds);
              final isToday = ds == today;
              final isWknd = dt.weekday >= 6;
              return SizedBox(
                  width: cellW,
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Text(_dayName(dt.weekday),
                            style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.5,
                                color: isWknd ? pc : theme.hintColor)),
                        const SizedBox(height: 3),
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: isToday ? pc : Colors.transparent,
                            shape: BoxShape.circle,
                          ),
                          child: Center(
                              child: Text('${dt.day}',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w900,
                                      color: isToday
                                          ? Colors.white
                                          : theme.textTheme.bodyLarge?.color))),
                        ),
                      ]));
            }),
          ]),
          const SizedBox(height: 12),
          // Staff rows
          ...seenStaff.asMap().entries.map((e) {
            final staffId = e.value;
            return Container(
              height: rowH,
              margin: const EdgeInsets.only(bottom: 6),
              child:
                  Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                SizedBox(
                    width: nameW,
                    child: Row(children: [
                      CircleAvatar(
                        radius: 14,
                        backgroundColor: pc.withValues(alpha: isDark ? 0.15 : 0.1),
                        child: Text(
                            (staffNames[staffId] ?? '?').isNotEmpty
                                ? (staffNames[staffId]!)[0].toUpperCase()
                                : '?',
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: pc)),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Text(staffNames[staffId] ?? staffId,
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: theme.textTheme.bodyLarge?.color),
                              overflow: TextOverflow.ellipsis)),
                    ])),
                ...dates.map((ds) {
                  final row = idx['${staffId}_$ds'];
                  return SizedBox(
                      width: cellW,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 3, vertical: 2),
                        child: _gridCell(row, theme, pc),
                      ));
                }),
              ]),
            );
          }),

          // Legend
          const SizedBox(height: 24),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF303134)
                  : Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.dividerColor),
            ),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('LEGEND',
                  style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2,
                      color: theme.hintColor)),
              const SizedBox(height: 10),
              Wrap(
                  spacing: 16,
                  runSpacing: 8,
                  children: _statusLabels.entries
                      .where((e) => !['restaurant_closed'].contains(e.key))
                      .map((e) =>
                          Row(mainAxisSize: MainAxisSize.min, children: [
                            Container(
                                width: 12,
                                height: 12,
                                decoration: BoxDecoration(
                                    color: _statusColors[e.key],
                                    borderRadius: BorderRadius.circular(3))),
                            const SizedBox(width: 6),
                            Text(e.value,
                                style: TextStyle(
                                    fontSize: 10,
                                    color: theme.hintColor,
                                    fontWeight: FontWeight.w600)),
                          ]))
                      .toList()),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _gridCell(AttendanceRow? row, ThemeData theme, Color pc) {
    if (row == null) {
      return Container(
        height: 36,
        decoration: BoxDecoration(
          color: theme.hintColor.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: theme.dividerColor),
        ),
        child: Center(
            child: Icon(Icons.remove,
                size: 10, color: theme.hintColor.withValues(alpha: 0.2))),
      );
    }

    final color = _statusColors[row.status] ?? theme.hintColor;
    final icon = _statusIcons[row.status] ?? Icons.circle;
    final isDimmed =
        row.status == 'day_off' || row.status == 'restaurant_closed';

    String tooltipTxt = '${row.staffName}'
        '\n${_statusLabels[row.status] ?? row.status}'
        '${row.scheduledStart != null ? '\nShift: ${row.scheduledStart}–${row.scheduledEnd}' : ''}'
        '${row.clockIn != null ? '\nIn: ${_hhmm(row.clockIn)}' : ''}'
        '${row.clockOut != null ? '\nOut: ${_hhmm(row.clockOut)}' : ''}'
        '${row.lateMinutes > 0 ? '\n+${row.lateMinutes}m late' : ''}';

    return Tooltip(
      message: tooltipTxt,
      preferBelow: true,
      child: Opacity(
        opacity: isDimmed ? 0.35 : 1.0,
        child: Container(
          height: 36,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withValues(alpha: 0.35)),
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 13, color: color),
            if (row.lateMinutes > 0) ...[
              const SizedBox(height: 1),
              Text('+${row.lateMinutes}m',
                  style: const TextStyle(
                      fontSize: 7,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFF59E0B))),
            ],
          ]),
        ),
      ),
    );
  }

  // ── Empty state ────────────────────────────────────────────────────────────
  Widget _emptyState(ThemeData theme, Color pc) {
    return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: 80,
        height: 80,
        decoration: BoxDecoration(
          color: pc.withValues(alpha: 0.08),
          shape: BoxShape.circle,
        ),
        child: Icon(Icons.event_busy_rounded,
            size: 36, color: pc.withValues(alpha: 0.4)),
      ),
      const SizedBox(height: 16),
      Text('No records found',
          style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: theme.textTheme.bodyLarge?.color)),
      const SizedBox(height: 6),
      Text('Try a different date range or check shift schedules.',
          style: TextStyle(fontSize: 13, color: theme.hintColor)),
      const SizedBox(height: 20),
      if (_selectedStaffId != null ||
          _selectedBranchId != null ||
          _filterStatus != null)
        OutlinedButton.icon(
          onPressed: () {
            setState(() {
              _selectedStaffId = null;
              _selectedBranchId = null;
              _filterStatus = null;
            });
            _rebuildRows();
          },
          icon: const Icon(Icons.clear_all_rounded, size: 16),
          label: const Text('Clear Filters'),
          style: OutlinedButton.styleFrom(
            foregroundColor: pc,
            side: BorderSide(color: pc.withValues(alpha: 0.4)),
          ),
        ),
    ]));
  }
}
