// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:convert';
import 'dart:html' as html show AnchorElement, Url, Blob;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../services/staff/staff_service.dart';

// =============================================================================
// FULL ATTENDANCE PAGE — Industry-grade, shift-driven attendance view
// =============================================================================

// ── Data model ─────────────────────────────────────────────────────────────────
class AttendanceRow {
  final String date;
  final int dayOfWeek; // 1=Mon…7=Sun
  final String staffId;
  final String staffName;
  final String staffEmail;
  final String? scheduledStart;
  final String? scheduledEnd;
  final bool isScheduled;
  final DateTime? clockIn;
  final DateTime? clockOut;
  final String status;
  final int lateMinutes;
  final int earlyLeaveMinutes;
  final String? attendanceDocId;
  final bool isRestaurantOpen;

  const AttendanceRow({
    required this.date,
    required this.dayOfWeek,
    required this.staffId,
    required this.staffName,
    required this.staffEmail,
    this.scheduledStart,
    this.scheduledEnd,
    required this.isScheduled,
    this.clockIn,
    this.clockOut,
    required this.status,
    this.lateMinutes = 0,
    this.earlyLeaveMinutes = 0,
    this.attendanceDocId,
    this.isRestaurantOpen = true,
  });
}

// ── Status definitions ─────────────────────────────────────────────────────────
const _statusColors = <String, Color>{
  'present':             Color(0xFF22C55E),
  'early':               Color(0xFF3B82F6),
  'late':                Color(0xFFF59E0B),
  'very_late':           Color(0xFFEF4444),
  'absent':              Color(0xFF6B7280),
  'early_leave':         Color(0xFFF97316),
  'overtime':            Color(0xFF8B5CF6),
  'unscheduled_present': Color(0xFF8B5CF6),
  'day_off':             Color(0xFF94A3B8),
  'scheduled':           Color(0xFF06B6D4),
  'restaurant_closed':   Color(0xFF64748B),
};

const _statusLabels = <String, String>{
  'present':             'PRESENT',
  'early':               'EARLY',
  'late':                'LATE',
  'very_late':           'VERY LATE',
  'absent':              'ABSENT',
  'early_leave':         'EARLY LEAVE',
  'overtime':            'OVERTIME',
  'unscheduled_present': 'UNSCHEDULED',
  'day_off':             'DAY OFF',
  'scheduled':           'SCHEDULED',
  'restaurant_closed':   'CLOSED',
};

const _statusIcons = <String, IconData>{
  'present':             Icons.check_circle_rounded,
  'early':               Icons.arrow_circle_up_rounded,
  'late':                Icons.timer_off_rounded,
  'very_late':           Icons.running_with_errors_rounded,
  'absent':              Icons.person_off_rounded,
  'early_leave':         Icons.exit_to_app_rounded,
  'overtime':            Icons.more_time_rounded,
  'unscheduled_present': Icons.person_add_rounded,
  'day_off':             Icons.weekend_rounded,
  'scheduled':           Icons.event_available_rounded,
  'restaurant_closed':   Icons.store_mall_directory_rounded,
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
  String? _selectedStaffId;   // email / null = all
  String? _filterStatus;      // null = all
  String? _selectedBranchId;  // null = all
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

  final _staffService = StaffService();
  late final AnimationController _fadeCtrl;

  // ── Lifecycle ─────────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    _fadeCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 350));
    final now = DateTime.now();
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
    setState(() => _loading = true);
    await _loadReferenceData();
    await _fetchData();
    if (mounted) setState(() => _loading = false);
    _fadeCtrl.forward(from: 0);
  }

  /// Triggers a full network refresh (for Date Range changes or manual refresh)
  Future<void> _refreshData() async {
    _fadeCtrl.reset();
    setState(() => _loading = true);
    await _fetchData();
    if (mounted) setState(() => _loading = false);
    _fadeCtrl.forward(from: 0);
  }

  // ── Reference data (staff + branches) ─────────────────────────────────────
  Future<void> _loadReferenceData() async {
    final results = await Future.wait([
      FirebaseFirestore.instance.collection('staff').get(),
      FirebaseFirestore.instance.collection('Branch').get(),
    ]);

    final staffSnap  = results[0];
    final branchSnap = results[1];

    if (!mounted) return;

    _staffList = staffSnap.docs.map((d) {
      final data = d.data();
      return {
        'id':    data['email'] ?? d.id,
        'name':  data['name'] ?? data['email'] ?? d.id,
        'email': data['email'] ?? d.id,
        'branchIds': data['branchIds'] ?? <dynamic>[],
      };
    }).toList()
      ..sort((a, b) =>
          (a['name'] as String).compareTo(b['name'] as String));

    _branchList = branchSnap.docs.map((d) {
      final data = d.data();
      _branchTimings[d.id] =
          (data['workingHours'] as Map<String, dynamic>?) ?? {};
      return {'id': d.id, 'name': data['name'] ?? d.id};
    }).toList();
  }

  // ── 1. Data Fetching (Network) ───────────────────────────────────────────
  Future<void> _fetchData() async {
    // 1. Fetch ALL shifts (unfiltered)
    _rawShifts = await _staffService.getShiftsForBranch();

    // 2. Fetch ALL attendance in date range
    final startStr = _dateStr(_start);
    final endStr   = _dateStr(_end);

    final attSnap = await FirebaseFirestore.instance
        .collection('attendance')
        .where('date', isGreaterThanOrEqualTo: startStr)
        .where('date', isLessThanOrEqualTo: endStr)
        .orderBy('date')
        .get();

    _rawAttendance = attSnap.docs
        .map((d) => {...d.data(), '_docId': d.id})
        .toList();

    _rebuildRows(); // instantly build view models
  }

  // ── 2. View Construction (In-Memory, Sync) ────────────────────────────────
  void _rebuildRows() {
    // A. Client-side Branch Filter
    var validShifts = _rawShifts;
    var validAtt    = _rawAttendance;

    if (_selectedBranchId != null && _selectedBranchId!.isNotEmpty) {
      validShifts = validShifts.where((s) {
        final ids = (s['branchIds'] as List<dynamic>?) ?? [];
        return ids.contains(_selectedBranchId);
      }).toList();

      validAtt = validAtt.where((d) {
        final ids = (d['branchIds'] as List<dynamic>?) ?? [];
        return ids.contains(_selectedBranchId);
      }).toList();
    }

    // B. Client-side Staff Filter
    if (_selectedStaffId != null && _selectedStaffId!.isNotEmpty) {
      final query = _selectedStaffId!.trim().toLowerCase();
      validShifts = validShifts.where((s) {
        return (s['staffId'] as String? ?? '').trim().toLowerCase() == query;
      }).toList();

      validAtt = validAtt.where((d) {
        return (d['staffId'] as String? ?? '').trim().toLowerCase() == query;
      }).toList();
    }

    // Build shiftMap: staffId → { dayOfWeek → shiftDoc }
    final Map<String, Map<int, Map<String, dynamic>>> shiftMap = {};
    for (final s in validShifts) {
      final sid = (s['staffId'] as String? ?? '').trim();
      final dow = (s['dayOfWeek'] as num?)?.toInt();
      if (sid.isEmpty || dow == null) continue;
      shiftMap.putIfAbsent(sid, () => {});
      final existing = shiftMap[sid]![dow];
      if (existing == null) {
        shiftMap[sid]![dow] = s;
      } else {
        final eTs = (existing['lastUpdated'] as Timestamp?)?.seconds ?? 0;
        final nTs = (s['lastUpdated'] as Timestamp?)?.seconds ?? 0;
        if (nTs > eTs) shiftMap[sid]![dow] = s;
      }
    }

    // Index attendance by "staffId_date"
    final Map<String, Map<String, dynamic>> attByKey = {};
    for (final data in validAtt) {
      final sid  = (data['staffId'] as String? ?? '').trim();
      final date = (data['date'] as String? ?? '');
      if (date.isNotEmpty) attByKey['${sid}_$date'] = data;
    }

    // C. Build rows
    final rows = <AttendanceRow>[];
    final seenKeys = <String>{};

    var date = _start;
    while (!date.isAfter(_end)) {
      final ds  = _dateStr(date);
      final dow = date.weekday;
      final dowKey = _dowKey(date);

      // Is restaurant open that day?
      bool restaurantOpen = true;
      if (_branchTimings.isNotEmpty) {
        final timings = _selectedBranchId != null
            ? _branchTimings[_selectedBranchId]
            : _branchTimings.values.first;
        final dayData = timings?[dowKey] as Map<String, dynamic>?;
        restaurantOpen = dayData?['isOpen'] != false;
      }

      // Process scheduled staff
      for (final entry in shiftMap.entries) {
        final staffId = entry.key;
        final shift   = entry.value[dow];
        if (shift == null) continue;

        final key = '${staffId}_$ds';
        seenKeys.add(key);

        final att    = attByKey[key];
        final isOff  = shift['isOff'] as bool? ?? false;
        final schStart = shift['startTime'] as String?;
        final schEnd   = shift['endTime'] as String?;

        String status;
        DateTime? ci, co;
        int lateMin = 0, earlyMin = 0;
        String? docId;

        if (isOff) {
          status = 'day_off';
        } else if (att != null) {
          status  = att['status'] as String? ?? 'present';
          ci      = (att['clockIn']  as Timestamp?)?.toDate();
          co      = (att['clockOut'] as Timestamp?)?.toDate();
          lateMin = (att['lateMinutes'] as num?)?.toInt() ?? 0;
          earlyMin = (att['earlyLeaveMinutes'] as num?)?.toInt() ?? 0;
          docId   = att['_docId'] as String?;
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
          staffName:  shift['staffName'] as String? ?? staffId,
          staffEmail: shift['staffEmail'] as String? ?? '',
          scheduledStart: schStart,
          scheduledEnd:   schEnd,
          isScheduled: !isOff,
          clockIn:  ci,
          clockOut: co,
          status: status,
          lateMinutes: lateMin,
          earlyLeaveMinutes: earlyMin,
          attendanceDocId: docId,
          isRestaurantOpen: restaurantOpen,
        ));
      }

      // Orphan attendance records (no matching shift)
      for (final data in validAtt) {
        final sid  = (data['staffId'] as String? ?? '').trim();
        final attDate = data['date'] as String? ?? '';
        if (attDate != ds) continue;
        final key = '${sid}_$ds';
        if (seenKeys.contains(key)) continue;

        final attStatus = data['status'] as String? ?? 'unscheduled_present';
        rows.add(AttendanceRow(
          date: ds,
          dayOfWeek: dow,
          staffId:   sid,
          staffName:  data['staffName']  as String? ?? sid,
          staffEmail: data['staffEmail'] as String? ?? '',
          isScheduled: false,
          clockIn:  (data['clockIn']  as Timestamp?)?.toDate(),
          clockOut: (data['clockOut'] as Timestamp?)?.toDate(),
          status:   attStatus,
          lateMinutes: (data['lateMinutes'] as num?)?.toInt() ?? 0,
          earlyLeaveMinutes: (data['earlyLeaveMinutes'] as num?)?.toInt() ?? 0,
          attendanceDocId: data['_docId'] as String?,
        ));
        seenKeys.add(key);
      }

      date = date.add(const Duration(days: 1));
    }

    rows.sort((a, b) {
      final d = a.date.compareTo(b.date);
      return d != 0 ? d : a.staffName.compareTo(b.staffName);
    });

    if (mounted) setState(() => _rows = rows);
  }

  // ── Computed ──────────────────────────────────────────────────────────────
  List<AttendanceRow> get _filteredRows {
    var r = _rows;
    if (!_showDayOff)  r = r.where((x) => x.status != 'day_off').toList();
    if (!_showClosed)  r = r.where((x) => x.status != 'restaurant_closed').toList();
    if (_filterStatus != null) r = r.where((x) => x.status == _filterStatus).toList();
    return r;
  }

  int get _totalScheduled => _rows.where((r) =>
      r.isScheduled && r.status != 'day_off' && r.status != 'restaurant_closed').length;
  int get _totalPresent  => _rows.where((r) =>
      ['present','early','late','very_late','overtime'].contains(r.status)).length;
  int get _totalLate     => _rows.where((r) =>
      r.status == 'late' || r.status == 'very_late').length;
  int get _totalAbsent   => _rows.where((r) => r.status == 'absent').length;
  double get _rate       =>
      _totalScheduled > 0 ? _totalPresent / _totalScheduled : 0.0;

  // ── Date helpers ──────────────────────────────────────────────────────────
  static String _dateStr(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2,'0')}-${d.day.toString().padLeft(2,'0')}';

  static String _hhmm(DateTime? dt) {
    if (dt == null) return '—';
    return '${dt.hour.toString().padLeft(2,'0')}:${dt.minute.toString().padLeft(2,'0')}';
  }

  static String _fmtDate(DateTime d) {
    const m = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${d.day} ${m[d.month-1]} ${d.year}';
  }

  static String _dayName(int wd) =>
      ['Mon','Tue','Wed','Thu','Fri','Sat','Sun'][wd-1];

  static String _dowKey(DateTime d) =>
      ['monday','tuesday','wednesday','thursday','friday','saturday','sunday'][d.weekday-1];

  void _setThisWeek() {
    final now = DateTime.now();
    final mon = now.subtract(Duration(days: now.weekday-1));
    setState(() {
      _start = DateTime(mon.year, mon.month, mon.day);
      _end   = _start.add(const Duration(days: 6));
    });
    _refreshData();
  }

  void _setLastWeek() {
    final now = DateTime.now();
    final mon = now.subtract(Duration(days: now.weekday-1+7));
    setState(() {
      _start = DateTime(mon.year, mon.month, mon.day);
      _end   = _start.add(const Duration(days: 6));
    });
    _refreshData();
  }

  void _setThisMonth() {
    final now = DateTime.now();
    setState(() {
      _start = DateTime(now.year, now.month, 1);
      _end   = DateTime(now.year, now.month+1, 0);
    });
    _refreshData();
  }

  // ── Exports ───────────────────────────────────────────────────────────────

  Future<void> _exportCsv() async {
    setState(() => _exporting = true);
    try {
      final rows = [
        ['Date','Day','Employee','Email','Scheduled','Clock In',
         'Clock Out','Hours','Late (min)','Status','Scheduled?'],
      ];
      for (final r in _filteredRows) {
        final h = (r.clockIn != null && r.clockOut != null)
            ? (r.clockOut!.difference(r.clockIn!).inMinutes/60).toStringAsFixed(2) : '';
        rows.add([
          r.date, _dayName(r.dayOfWeek), r.staffName, r.staffEmail,
          r.scheduledStart != null ? '${r.scheduledStart}–${r.scheduledEnd}' : '',
          _hhmm(r.clockIn), _hhmm(r.clockOut), h,
          '${r.lateMinutes}',
          _statusLabels[r.status] ?? r.status,
          r.isScheduled ? 'Yes' : 'No',
        ]);
      }
      final csv = rows.map((row) =>
          row.map((c) => '"${c.replaceAll('"','""')}"').join(',')).join('\n');
      final bytes = utf8.encode(csv);
      final blob = html.Blob([bytes], 'text/csv');
      final url  = html.Url.createObjectUrlFromBlob(blob);
      html.AnchorElement(href: url)
        ..setAttribute('download','attendance_report.csv')
        ..click();
      html.Url.revokeObjectUrl(url);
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

      const hdr = ['Date','Day','Employee','Shift','In','Out','Hours','Status'];
      final data = _filteredRows.map((r) {
        final h = (r.clockIn != null && r.clockOut != null)
            ? '${r.clockOut!.difference(r.clockIn!).inHours}h ${r.clockOut!.difference(r.clockIn!).inMinutes%60}m'
            : r.clockIn != null ? 'Active' : '-';
        return [
          r.date, _dayName(r.dayOfWeek), safeStr(r.staffName),
          r.scheduledStart != null ? '${r.scheduledStart}-${r.scheduledEnd}' : '-',
          safeStr(_hhmm(r.clockIn)), safeStr(_hhmm(r.clockOut)), h,
          _statusLabels[r.status] ?? r.status,
        ];
      }).toList();

      final primary = PdfColor.fromInt(0xFF7C3AED);

      pw.Widget pdfKpi(String label, String value, PdfColor color) {
        return pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(label.toUpperCase(), style: pw.TextStyle(fontSize: 8, color: PdfColors.grey700, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 2),
            pw.Text(value, style: pw.TextStyle(fontSize: 16, color: color, fontWeight: pw.FontWeight.bold)),
          ]
        );
      }

      doc.addPage(pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape.applyMargin(
            left: 1 * PdfPageFormat.cm,
            top: 1 * PdfPageFormat.cm,
            right: 1 * PdfPageFormat.cm,
            bottom: 1 * PdfPageFormat.cm),
        header: (ctx) => pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('ATTENDANCE REPORT',
                      style: pw.TextStyle(
                          color: primary,
                          fontSize: 20,
                          fontWeight: pw.FontWeight.bold)),
                  pw.Text('Generated: ${safeStr(_fmtDate(DateTime.now()))}',
                      style: const pw.TextStyle(color: PdfColors.grey700, fontSize: 10)),
                ]
              ),
              pw.SizedBox(height: 4),
              pw.Text('Period: ${safeStr(_fmtDate(_start))} - ${safeStr(_fmtDate(_end))}',
                  style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey800)),
              pw.SizedBox(height: 12),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(vertical: 12, horizontal: 24),
                decoration: pw.BoxDecoration(
                  color: PdfColors.grey100,
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(8)),
                  border: pw.Border.all(color: PdfColors.grey300, width: 0.5)
                ),
                child: pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pdfKpi('Scheduled', '$_totalScheduled', primary),
                    pdfKpi('Present', '$_totalPresent', PdfColor.fromInt(0xFF22C55E)),
                    pdfKpi('Late', '$_totalLate', PdfColor.fromInt(0xFFF59E0B)),
                    pdfKpi('Absent', '$_totalAbsent', PdfColor.fromInt(0xFFEF4444)),
                    pdfKpi('Rate', '${(_rate*100).toStringAsFixed(1)}%', primary),
                  ]
                )
              ),
              pw.SizedBox(height: 20),
            ]
        ),
        build: (ctx) => [
          pw.TableHelper.fromTextArray(
            headers:hdr, data:data,
            border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
            headerStyle:pw.TextStyle(
                fontWeight:pw.FontWeight.bold, fontSize:9, color: PdfColors.white),
            headerDecoration: pw.BoxDecoration(color:primary),
            cellStyle:const pw.TextStyle(fontSize:8),
            cellPadding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
            rowDecoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: PdfColors.grey200, width: 0.5))),
            cellAlignments: {
              0: pw.Alignment.centerLeft,
              1: pw.Alignment.centerLeft,
              2: pw.Alignment.centerLeft,
              3: pw.Alignment.center,
              4: pw.Alignment.center,
              5: pw.Alignment.center,
              6: pw.Alignment.center,
              7: pw.Alignment.centerLeft,
            }
          ),
        ],
      ));
      await Printing.layoutPdf(
          onLayout:(_) async => doc.save(), name:'attendance_report.pdf');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  // ── BUILD ─────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final theme  = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final pc     = isDark ? theme.colorScheme.primary : widget.primaryColor;
    final fr     = _filteredRows;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Column(children: [
        _buildHeader(theme, isDark, pc),
        _buildKpiStrip(theme, isDark, pc),
        _buildFilterStrip(theme, isDark, pc),
        Expanded(
          child: _loading
              ? Center(child: CircularProgressIndicator(color: pc))
              : fr.isEmpty
                  ? _emptyState(theme, pc)
                  : FadeTransition(
                      opacity: _fadeCtrl,
                      child: _viewMode == 1
                          ? _buildWeeklyGrid(context, fr, theme, pc)
                          : SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(28,20,28,32),
                              child: _buildTable(context, fr, theme, pc),
                            ),
                    ),
        ),
      ]),
    );
  }

  // ── Header ────────────────────────────────────────────────────────────────
  Widget _buildHeader(ThemeData theme, bool isDark, Color pc) {
    return Container(
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      padding: const EdgeInsets.fromLTRB(28, 20, 20, 16),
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
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('FULL ATTENDANCE',
              style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.5,
                  color: theme.textTheme.headlineLarge?.color)),
          Text('Shift-driven view  •  Present / Absent / Late per day',
              style: TextStyle(
                  fontSize: 12,
                  color: theme.hintColor,
                  fontWeight: FontWeight.w500)),
        ]),
        const Spacer(),
        // View toggle
        Container(
          decoration: BoxDecoration(
            color: isDark ? Colors.white.withOpacity(0.06) : Colors.grey.shade100,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: theme.dividerColor),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            _viewToggle(0, Icons.list_alt_rounded,  'List',  theme, pc),
            _viewToggle(1, Icons.grid_view_rounded, 'Grid',  theme, pc),
          ]),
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
            child: SizedBox(width:18,height:18,
                child: CircularProgressIndicator(strokeWidth:2, color:pc)),
          )
        else ...[
          _exportBtn(Icons.table_chart_outlined,'CSV',const Color(0xFF22C55E),_exportCsv),
          const SizedBox(width: 8),
          _exportBtn(Icons.picture_as_pdf_outlined,'PDF',const Color(0xFFEF4444),_exportPdf),
        ],
        const SizedBox(width: 8),
      ]),
    );
  }

  Widget _viewToggle(int mode, IconData icon, String label, ThemeData t, Color pc) {
    final active = _viewMode == mode;
    return GestureDetector(
      onTap: () => setState(() => _viewMode = mode),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: active ? pc.withOpacity(0.15) : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 15, color: active ? pc : t.hintColor),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(
              fontSize: 11, fontWeight: FontWeight.w700,
              color: active ? pc : t.hintColor)),
        ]),
      ),
    );
  }

  Widget _headerAction(IconData icon, String tooltip, Color pc,
      ThemeData theme, VoidCallback? onTap) {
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

  Widget _exportBtn(IconData icon, String label, Color color, VoidCallback onTap) =>
    ElevatedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 14),
      label: Text(label),
      style: ElevatedButton.styleFrom(
        backgroundColor: color, foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
      ),
    );

  // ── KPI Strip ─────────────────────────────────────────────────────────────
  Widget _buildKpiStrip(ThemeData theme, bool isDark, Color pc) {
    final rate = '${(_rate * 100).toStringAsFixed(1)}%';
    return Container(
      color: isDark ? Colors.white.withOpacity(0.02) : Colors.grey.shade50,
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
      child: Row(children: [
        _kpiCard('SCHEDULED',   '$_totalScheduled',  Icons.calendar_today_rounded,
            pc, theme, isDark),
        const SizedBox(width: 12),
        _kpiCard('PRESENT',    '$_totalPresent',   Icons.check_circle_rounded,
            const Color(0xFF22C55E), theme, isDark),
        const SizedBox(width: 12),
        _kpiCard('LATE',       '$_totalLate',      Icons.timer_off_rounded,
            const Color(0xFFF59E0B), theme, isDark),
        const SizedBox(width: 12),
        _kpiCard('ABSENT',     '$_totalAbsent',    Icons.person_off_rounded,
            const Color(0xFFEF4444), theme, isDark),
        const SizedBox(width: 12),
        _kpiCard('RATE',       rate,               Icons.bar_chart_rounded,
            pc, theme, isDark, wide: true),
        const Spacer(),
        // Range badge
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: pc.withOpacity(isDark ? 0.12 : 0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: pc.withOpacity(0.25)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.date_range, size: 13, color: pc),
            const SizedBox(width: 7),
            Text('${_fmtDate(_start)}  →  ${_fmtDate(_end)}',
                style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w700, color: pc)),
          ]),
        ),
      ]),
    );
  }

  Widget _kpiCard(String label, String value, IconData icon, Color color,
      ThemeData theme, bool isDark, {bool wide = false}) {
    return Container(
      constraints: BoxConstraints(minWidth: wide ? 120 : 90),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: color.withOpacity(isDark ? 0.1 : 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(isDark ? 0.25 : 0.15)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(icon, size: 13, color: color.withOpacity(0.8)),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(
              fontSize: 9, fontWeight: FontWeight.w800,
              color: color.withOpacity(0.7), letterSpacing: 0.8)),
        ]),
        const SizedBox(height: 4),
        Text(value, style: TextStyle(
            fontSize: 22, fontWeight: FontWeight.w900, color: color,
            height: 1)),
      ]),
    );
  }

  // ── Filter Strip ──────────────────────────────────────────────────────────
  Widget _buildFilterStrip(ThemeData theme, bool isDark, Color pc) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          // Quick buttons
          _quickBtn('This Week',  _setThisWeek,   theme, pc),
          const SizedBox(width: 6),
          _quickBtn('Last Week',  _setLastWeek,   theme, pc),
          const SizedBox(width: 6),
          _quickBtn('This Month', _setThisMonth,  theme, pc),
          const SizedBox(width: 14),
          // Date range
          _dateChip(theme, pc),
          const SizedBox(width: 8),
          // Staff
          _staffChip(theme, pc),
          const SizedBox(width: 8),
          // Status
          _statusChip(theme, pc),
          // Branch (only multi-branch)
          if (_branchList.length > 1) ...[
            const SizedBox(width: 8),
            _branchChip(theme, pc),
          ],
          const SizedBox(width: 14),
          _divider(theme),
          const SizedBox(width: 14),
          _toggleChip('Day Off', _showDayOff,Icons.weekend_rounded,
              const Color(0xFF94A3B8), () => setState(() => _showDayOff = !_showDayOff), theme),
          const SizedBox(width: 6),
          _toggleChip('Closed', _showClosed, Icons.store_mall_directory_rounded,
              const Color(0xFF64748B), () => setState(() => _showClosed = !_showClosed), theme),
          // Active filter indicator
          if (_selectedStaffId != null || _selectedBranchId != null ||
              _filterStatus != null) ...[
            const SizedBox(width: 14),
            _clearBtn(theme, pc),
          ],
        ]),
      ),
    );
  }

  Widget _divider(ThemeData t) => Container(
    width: 1, height: 24,
    color: t.dividerColor,
  );

  Widget _clearBtn(ThemeData theme, Color pc) {
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedStaffId  = null;
          _selectedBranchId = null;
          _filterStatus     = null;
        });
        _rebuildRows();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFEF4444).withOpacity(0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFEF4444).withOpacity(0.25)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.clear_rounded, size: 12, color: Color(0xFFEF4444)),
          const SizedBox(width: 5),
          const Text('Clear Filters',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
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
          color:  active ? color.withOpacity(0.1) : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
          border: Border.all(
              color: active ? color.withOpacity(0.4) : theme.dividerColor),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 12, color: active ? color : theme.hintColor),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(
              fontSize: 11, fontWeight: FontWeight.w700,
              color: active ? color : theme.hintColor)),
        ]),
      ),
    );
  }

  // ── Filter chip builders ───────────────────────────────────────────────────
  Widget _dateChip(ThemeData theme, Color pc) {
    return _chip(
      theme, Icons.date_range_rounded,
      '${_fmtDate(_start)} → ${_fmtDate(_end)}',
      pc, true,
      () async {
        final r = await showDateRangePicker(
          context: context,
          firstDate: DateTime(2024),
          lastDate: DateTime.now().add(const Duration(days:1)),
          initialDateRange: DateTimeRange(start: _start, end: _end),
          builder: (c, child) => Theme(
            data: Theme.of(c).copyWith(colorScheme:
                Theme.of(c).colorScheme.copyWith(primary: pc)),
            child: child!),
        );
        if (r != null && mounted) {
          setState(() {_start = r.start; _end = r.end;});
          _refreshData();
        }
      },
    );
  }

  Widget _staffChip(ThemeData theme, Color pc) {
    // Only show staff filtered to selected branch
    final filtered = _selectedBranchId != null
        ? _staffList.where((s) {
            final ids = s['branchIds'] as List<dynamic>;
            return ids.contains(_selectedBranchId);
          }).toList()
        : _staffList;

    final label = _selectedStaffId == null ? 'All Employees'
        : (filtered.where((s) => s['id'] == _selectedStaffId)
                .firstOrNull?['name'] as String?)
            ?? _selectedStaffId!;

    return PopupMenuButton<String?>(
      tooltip: '',
      onSelected: (v) {
        setState(() => _selectedStaffId = v);
        _rebuildRows();
      },
      itemBuilder: (_) => [
        const PopupMenuItem<String?>(value: null,
            child: Text('All Employees')),
        ...filtered.map((s) => PopupMenuItem<String?>(
            value: s['id'] as String,
            child: Row(children: [
              CircleAvatar(
                radius: 12,
                backgroundColor: pc.withOpacity(0.15),
                child: Text((s['name'] as String).isNotEmpty
                    ? (s['name'] as String)[0].toUpperCase() : '?',
                    style: TextStyle(fontSize: 10,
                        fontWeight: FontWeight.w700, color: pc)),
              ),
              const SizedBox(width: 10),
              Flexible(child: Text(s['name'] as String,
                  overflow: TextOverflow.ellipsis)),
            ]))),
      ],
      child: _chipWidget(theme, Icons.person_search_rounded, label, pc,
          _selectedStaffId != null),
    );
  }

  Widget _statusChip(ThemeData theme, Color pc) {
    final active = _filterStatus != null;
    final label  = active ? (_statusLabels[_filterStatus!] ?? _filterStatus!) : 'All Statuses';
    final color  = active ? (_statusColors[_filterStatus!] ?? pc) : pc;
    return PopupMenuButton<String?>(
      tooltip: '',
      onSelected: (v) => setState(() => _filterStatus = v),
      itemBuilder: (_) => [
        const PopupMenuItem<String?>(value: null,
            child: Text('All Statuses')),
        ..._statusLabels.entries.map((e) => PopupMenuItem<String?>(
          value: e.key,
          child: Row(children: [
            Container(width:10,height:10,decoration:BoxDecoration(
                color:_statusColors[e.key]??pc,
                borderRadius:BorderRadius.circular(3))),
            const SizedBox(width:10),
            Text(e.value),
          ]),
        )),
      ],
      child: _chipWidget(theme, Icons.filter_list_rounded, label, color, active),
    );
  }

  Widget _branchChip(ThemeData theme, Color pc) {
    final label = _selectedBranchId == null ? 'All Branches'
        : (_branchList.where((b) => b['id'] == _selectedBranchId)
                .firstOrNull?['name'] as String?)
            ?? _selectedBranchId!;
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
              final ids = staff['branchIds'] as List<dynamic>;
              if (!ids.contains(v)) _selectedStaffId = null;
            }
          }
        });
        _rebuildRows();
      },
      itemBuilder: (_) => [
        const PopupMenuItem<String?>(value: null,
            child: Text('All Branches')),
        ..._branchList.map((b) => PopupMenuItem<String?>(
            value: b['id'] as String,
            child: Text(b['name'] as String))),
      ],
      child: _chipWidget(theme, Icons.business_rounded, label, pc,
          _selectedBranchId != null),
    );
  }

  Widget _chip(ThemeData theme, IconData icon, String label,
      Color pc, bool active, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: _chipWidget(theme, icon, label, pc, active),
    );
  }

  Widget _chipWidget(ThemeData theme, IconData icon, String label,
      Color pc, bool active) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        border: Border.all(
            color: active ? pc.withOpacity(0.5) : theme.dividerColor),
        borderRadius: BorderRadius.circular(10),
        color: active ? pc.withOpacity(0.08) : Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: active ? pc : theme.hintColor),
        const SizedBox(width: 7),
        Text(label, style: TextStyle(
            fontSize: 12, fontWeight: FontWeight.w700,
            color: active ? pc : theme.textTheme.bodyMedium?.color)),
        const SizedBox(width: 4),
        Icon(Icons.keyboard_arrow_down_rounded, size: 15,
            color: active ? pc.withOpacity(0.7) : theme.hintColor),
      ]),
    );
  }

  // ── List table ────────────────────────────────────────────────────────────
  Widget _buildTable(BuildContext context, List<AttendanceRow> rows,
      ThemeData theme, Color pc) {
    const hLbl = TextStyle(
        fontSize: 9, fontWeight: FontWeight.w900, letterSpacing: 1.1);
    final hc = theme.hintColor.withOpacity(0.5);

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.dividerColor),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.04),
              blurRadius: 12, offset: const Offset(0,4)),
        ],
      ),
      child: Column(children: [
        // Table header
        Container(
          decoration: BoxDecoration(
            color: theme.hintColor.withOpacity(0.04),
            borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(16),
                topRight: Radius.circular(16)),
            border: Border(bottom: BorderSide(color: theme.dividerColor)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
          child: Row(children: [
            Expanded(flex:2, child:Text('DATE',  style:hLbl.copyWith(color:hc))),
            Expanded(flex:3, child:Text('EMPLOYEE', style:hLbl.copyWith(color:hc))),
            Expanded(flex:2, child:Text('SCHEDULED SHIFT', style:hLbl.copyWith(color:hc))),
            Expanded(flex:2, child:Text('CLOCK IN',  style:hLbl.copyWith(color:hc))),
            Expanded(flex:2, child:Text('CLOCK OUT', style:hLbl.copyWith(color:hc))),
            Expanded(flex:2, child:Text('HOURS',     style:hLbl.copyWith(color:hc))),
            Expanded(flex:2, child:Text('STATUS',    style:hLbl.copyWith(color:hc))),
          ]),
        ),
        ...rows.asMap().entries.map((e) =>
            _tableRow(e.value, theme, pc, e.key.isOdd)),
      ]),
    );
  }

  Widget _tableRow(AttendanceRow r, ThemeData theme, Color pc, bool alt) {
    final sColor  = _statusColors[r.status] ?? theme.hintColor;
    final sLabel  = _statusLabels[r.status] ?? r.status.toUpperCase();
    final sIcon   = _statusIcons[r.status] ?? Icons.circle;
    final shiftStr = r.scheduledStart != null
        ? '${r.scheduledStart} – ${r.scheduledEnd ?? ''}'
        : '—';
    final hoursStr = (r.clockIn != null && r.clockOut != null)
        ? '${r.clockOut!.difference(r.clockIn!).inHours}h ${r.clockOut!.difference(r.clockIn!).inMinutes % 60}m'
        : r.clockIn != null ? 'Active' : '—';
    final isDimmed = r.status == 'day_off' || r.status == 'restaurant_closed';
    final isAbsent = r.status == 'absent';

    return Opacity(
      opacity: isDimmed ? 0.4 : 1.0,
      child: Container(
        decoration: BoxDecoration(
          color: isAbsent
              ? const Color(0xFFEF4444).withOpacity(0.04)
              : alt ? theme.hintColor.withOpacity(0.02) : null,
          border: Border(bottom: BorderSide(color: theme.dividerColor)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
          child: Row(children: [
            // Date
            Expanded(flex:2, child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.date, style: TextStyle(fontSize:11,fontWeight:FontWeight.w700,
                  color:theme.textTheme.bodyLarge?.color)),
              Text(_dayName(r.dayOfWeek), style: TextStyle(
                  fontSize:9, color:theme.hintColor, fontWeight:FontWeight.w600)),
            ])),
            // Employee
            Expanded(flex:3, child: Row(children: [
              CircleAvatar(
                radius: 14,
                backgroundColor: sColor.withOpacity(0.15),
                child: Text(r.staffName.isNotEmpty ? r.staffName[0].toUpperCase() : '?',
                    style: TextStyle(fontSize:11,fontWeight:FontWeight.w800,color:sColor)),
              ),
              const SizedBox(width: 10),
              Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(r.staffName, style: TextStyle(
                    fontSize:12, fontWeight:FontWeight.w700,
                    color:theme.textTheme.bodyLarge?.color),
                    overflow:TextOverflow.ellipsis),
                Text(r.staffEmail, style: TextStyle(
                    fontSize:9, color:theme.hintColor),
                    overflow:TextOverflow.ellipsis),
              ])),
            ])),
            // Shift
            Expanded(flex:2, child: Row(children: [
              if (r.scheduledStart != null) ...[
                Icon(Icons.schedule_rounded, size:11,
                    color:theme.hintColor.withOpacity(0.5)),
                const SizedBox(width:4),
              ],
              Flexible(child: Text(shiftStr, style: TextStyle(
                  fontSize:11, color:theme.hintColor))),
            ])),
            // Clock In
            Expanded(flex:2, child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(width:6,height:6,
                    decoration:BoxDecoration(
                        color: r.clockIn!=null
                            ? const Color(0xFF22C55E): theme.dividerColor,
                        shape:BoxShape.circle)),
                const SizedBox(width:5),
                Text(_hhmm(r.clockIn), style: TextStyle(
                    fontSize:12, fontWeight:FontWeight.w700,
                    color: r.clockIn!=null
                        ? const Color(0xFF22C55E): theme.hintColor)),
              ]),
              if (r.lateMinutes > 0)
                Padding(
                  padding: const EdgeInsets.only(left:11),
                  child: Text('+${r.lateMinutes}m late',
                      style: const TextStyle(
                          fontSize:9, color:Color(0xFFF59E0B),
                          fontWeight:FontWeight.w700)),
                ),
            ])),
            // Clock Out
            Expanded(flex:2, child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(width:6,height:6,
                    decoration:BoxDecoration(
                        color: r.clockOut!=null
                            ? const Color(0xFFEF4444): theme.dividerColor,
                        shape:BoxShape.circle)),
                const SizedBox(width:5),
                Text(_hhmm(r.clockOut), style: TextStyle(
                    fontSize:12, fontWeight:FontWeight.w700,
                    color: r.clockOut!=null
                        ? const Color(0xFFEF4444): theme.hintColor)),
              ]),
              if (r.earlyLeaveMinutes > 0)
                Padding(
                  padding: const EdgeInsets.only(left:11),
                  child: Text('-${r.earlyLeaveMinutes}m early',
                      style: const TextStyle(
                          fontSize:9, color:Color(0xFFF97316),
                          fontWeight:FontWeight.w700)),
                ),
            ])),
            // Hours
            Expanded(flex:2, child: Text(hoursStr, style: TextStyle(
                fontSize:12, fontWeight:FontWeight.w700,
                color:theme.textTheme.bodyLarge?.color))),
            // Status
            Expanded(flex:2, child: Container(
              padding: const EdgeInsets.symmetric(horizontal:9,vertical:5),
              decoration: BoxDecoration(
                color: sColor.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: sColor.withOpacity(0.3)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(sIcon, size:10, color:sColor),
                const SizedBox(width:5),
                Flexible(child: Text(sLabel, style: TextStyle(
                    fontSize:9, fontWeight:FontWeight.w900, color:sColor),
                    overflow:TextOverflow.ellipsis)),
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

    final seenStaff  = <String>[];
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
      d = d.add(const Duration(days: 1));
    }

    final idx = <String, AttendanceRow>{};
    for (final r in rows) {
      idx['${r.staffId}_${r.date}'] = r;
    }

    const cellW  = 72.0;
    const nameW  = 180.0;
    const rowH   = 44.0;
    final today  = _dateStr(DateTime.now());

    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Column headers (dates)
          Row(children: [
            SizedBox(width: nameW,
                child: Text('EMPLOYEE', style: TextStyle(
                    fontSize:9, fontWeight:FontWeight.w900,
                    color:theme.hintColor, letterSpacing:1.2))),
            ...dates.map((ds) {
              final dt = DateTime.parse(ds);
              final isToday = ds == today;
              final isWknd  = dt.weekday >= 6;
              return SizedBox(width: cellW,
                  child: Column(mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center, children: [
                    Text(_dayName(dt.weekday), style: TextStyle(
                        fontSize:9, fontWeight:FontWeight.w800, letterSpacing:0.5,
                        color: isWknd ? pc : theme.hintColor)),
                    const SizedBox(height:3),
                    Container(
                      width:28, height:28,
                      decoration: BoxDecoration(
                        color: isToday ? pc : Colors.transparent,
                        shape: BoxShape.circle,
                      ),
                      child: Center(child: Text('${dt.day}', style: TextStyle(
                          fontSize:13, fontWeight:FontWeight.w900,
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
              child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                SizedBox(width: nameW,
                    child: Row(children: [
                      CircleAvatar(
                        radius: 14,
                        backgroundColor: pc.withOpacity(isDark ? 0.15 : 0.1),
                        child: Text(
                          (staffNames[staffId] ?? '?').isNotEmpty
                              ? (staffNames[staffId]!)[0].toUpperCase() : '?',
                          style: TextStyle(fontSize:11,
                              fontWeight:FontWeight.w800, color:pc)),
                      ),
                      const SizedBox(width: 10),
                      Expanded(child: Text(staffNames[staffId] ?? staffId,
                          style: TextStyle(
                              fontSize:12, fontWeight:FontWeight.w700,
                              color:theme.textTheme.bodyLarge?.color),
                          overflow:TextOverflow.ellipsis)),
                    ])),
                ...dates.map((ds) {
                  final row = idx['${staffId}_$ds'];
                  return SizedBox(width: cellW,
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
              color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.dividerColor),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                children: [
              Text('LEGEND', style: TextStyle(
                  fontSize:9, fontWeight:FontWeight.w900, letterSpacing:1.2,
                  color:theme.hintColor)),
              const SizedBox(height:10),
              Wrap(spacing:16, runSpacing:8,
                  children: _statusLabels.entries
                      .where((e) => !['restaurant_closed'].contains(e.key))
                      .map((e) => Row(mainAxisSize:MainAxisSize.min, children:[
                          Container(width:12,height:12,
                              decoration:BoxDecoration(
                                  color:_statusColors[e.key],
                                  borderRadius:BorderRadius.circular(3))),
                          const SizedBox(width:6),
                          Text(e.value, style:TextStyle(
                              fontSize:10, color:theme.hintColor,
                              fontWeight:FontWeight.w600)),
                        ])).toList()),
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
          color: theme.hintColor.withOpacity(0.04),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: theme.dividerColor),
        ),
        child: Center(child: Icon(Icons.remove, size:10,
            color: theme.hintColor.withOpacity(0.2))),
      );
    }

    final color   = _statusColors[row.status] ?? theme.hintColor;
    final icon    = _statusIcons[row.status] ?? Icons.circle;
    final isDimmed = row.status == 'day_off' || row.status == 'restaurant_closed';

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
            color: color.withOpacity(0.12),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withOpacity(0.35)),
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center,
              children: [
            Icon(icon, size:13, color:color),
            if (row.lateMinutes > 0) ...[
              const SizedBox(height:1),
              Text('+${row.lateMinutes}m',
                  style: const TextStyle(
                      fontSize:7, fontWeight:FontWeight.w700,
                      color:Color(0xFFF59E0B))),
            ],
          ]),
        ),
      ),
    );
  }

  // ── Empty state ────────────────────────────────────────────────────────────
  Widget _emptyState(ThemeData theme, Color pc) {
    return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width:80, height:80,
        decoration: BoxDecoration(
          color: pc.withOpacity(0.08),
          shape: BoxShape.circle,
        ),
        child: Icon(Icons.event_busy_rounded, size:36,
            color: pc.withOpacity(0.4)),
      ),
      const SizedBox(height: 16),
      Text('No records found',
          style: TextStyle(
              fontSize:16, fontWeight:FontWeight.w800,
              color:theme.textTheme.bodyLarge?.color)),
      const SizedBox(height: 6),
      Text('Try a different date range or check shift schedules.',
          style: TextStyle(
              fontSize:13, color:theme.hintColor)),
      const SizedBox(height: 20),
      if (_selectedStaffId != null || _selectedBranchId != null ||
          _filterStatus != null)
        OutlinedButton.icon(
          onPressed: () {
            setState(() {
              _selectedStaffId  = null;
              _selectedBranchId = null;
              _filterStatus     = null;
            });
            _rebuildRows();
          },
          icon: const Icon(Icons.clear_all_rounded, size:16),
          label: const Text('Clear Filters'),
          style: OutlinedButton.styleFrom(
            foregroundColor: pc,
            side: BorderSide(color: pc.withOpacity(0.4)),
          ),
        ),
    ]));
  }
}
