import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Widgets/TimeUtils.dart';
import 'hr_safety.dart';

const attendanceDisplayStatuses = <String>{
  'present',
  'early',
  'late',
  'very_late',
  'absent',
  'early_leave',
  'overtime',
  'partial_shift',
  'unscheduled_present',
  'regularized',
  'rejected',
  'suspicious',
  'auto_closed',
  'day_off',
  'scheduled',
  'restaurant_closed',
  // ── Leave-linked statuses ───────────────────────────────────────────────
  // approved_leave: paid leave approved by manager — treated as present in
  //   payroll (no salary deduction). Must show as "On Leave", NOT "Present".
  'approved_leave',
  // unpaid_leave: leave approved but unpaid — treated as absent in payroll
  //   (daily rate deducted). Must show as "Unpaid Leave", NOT "Present".
  'unpaid_leave',
  // cancelled_leave_review: previously approved leave cancelled for today/past;
  //   requires explicit manager review before payroll payout.
  'cancelled_leave_review',
  // unknown: unrecognized status code; never silently treated as paid present.
  'unknown',
};

class AttendanceRowModel {
  final String date;
  final int dayOfWeek;
  final String staffId;
  final String staffName;
  final String staffEmail;
  final List<String> branchIds;
  final String? scheduledStart;
  final String? scheduledEnd;
  final bool isScheduled;
  final DateTime? clockIn;
  final DateTime? clockOut;
  final String status;
  final int lateMinutes;
  final int earlyLeaveMinutes;
  final int overtimeMinutes;
  final double totalHoursWorked;
  final String? attendanceDocId;
  final String? shiftId;
  final bool isOnBreak;
  final String? currentBreakType;
  final List<Map<String, dynamic>> breaks;
  final int totalBreakMinutes;
  final bool isSplitShift;
  final List<Map<String, dynamic>> sessions;
  final String? leaveType;
  final String? leaveRequestId;
  final String? note;
  final bool isRestaurantOpen;
  final bool payrollLocked;
  final bool malformed;

  const AttendanceRowModel({
    required this.date,
    required this.dayOfWeek,
    required this.staffId,
    required this.staffName,
    required this.staffEmail,
    this.branchIds = const [],
    this.scheduledStart,
    this.scheduledEnd,
    required this.isScheduled,
    this.clockIn,
    this.clockOut,
    required this.status,
    this.lateMinutes = 0,
    this.earlyLeaveMinutes = 0,
    this.overtimeMinutes = 0,
    this.totalHoursWorked = 0,
    this.attendanceDocId,
    this.shiftId,
    this.isOnBreak = false,
    this.currentBreakType,
    this.breaks = const [],
    this.totalBreakMinutes = 0,
    this.isSplitShift = false,
    this.sessions = const [],
    this.leaveType,
    this.leaveRequestId,
    this.note,
    this.isRestaurantOpen = true,
    this.payrollLocked = false,
    this.malformed = false,
  });

  factory AttendanceRowModel.fromShiftAttendance({
    required String date,
    required int dayOfWeek,
    required String staffId,
    required Map<String, dynamic> shift,
    required Map<String, dynamic>? attendance,
    required bool restaurantOpen,
  }) {
    final isOff = shift['isOff'] is bool ? shift['isOff'] as bool : false;
    final scheduledStart = HrSafety.text(shift['startTime']).trim();
    final scheduledEnd = HrSafety.text(shift['endTime']).trim();
    final branchIds = _mergeBranchIds(
      HrSafety.stringList(shift['branchIds']),
      attendance == null
          ? const []
          : HrSafety.stringList(attendance['branchIds']),
    );

    if (isOff) {
      return AttendanceRowModel(
        date: date,
        dayOfWeek: dayOfWeek,
        staffId: staffId,
        staffName: HrSafety.text(shift['staffName'], fallback: staffId),
        staffEmail: HrSafety.text(shift['staffEmail']),
        branchIds: branchIds,
        scheduledStart: _nonEmpty(scheduledStart),
        scheduledEnd: _nonEmpty(scheduledEnd),
        isScheduled: false,
        status: 'day_off',
        isRestaurantOpen: restaurantOpen,
      );
    }

    if (attendance == null) {
      return AttendanceRowModel(
        date: date,
        dayOfWeek: dayOfWeek,
        staffId: staffId,
        staffName: HrSafety.text(shift['staffName'], fallback: staffId),
        staffEmail: HrSafety.text(shift['staffEmail']),
        branchIds: branchIds,
        scheduledStart: _nonEmpty(scheduledStart),
        scheduledEnd: _nonEmpty(scheduledEnd),
        isScheduled: true,
        status: restaurantOpen
            ? _scheduledStatusForDate(date)
            : 'restaurant_closed',
        isRestaurantOpen: restaurantOpen,
      );
    }

    return AttendanceRowModel.fromAttendanceRecord(
      attendance,
      fallbackDate: date,
      fallbackDayOfWeek: dayOfWeek,
      fallbackStaffId: staffId,
      fallbackStaffName: HrSafety.text(shift['staffName'], fallback: staffId),
      fallbackStaffEmail: HrSafety.text(shift['staffEmail']),
      fallbackScheduledStart: scheduledStart,
      fallbackScheduledEnd: scheduledEnd,
      isScheduled: true,
      isRestaurantOpen: restaurantOpen,
    );
  }

  factory AttendanceRowModel.fromAttendanceRecord(
    Map<String, dynamic> data, {
    String? fallbackDate,
    int? fallbackDayOfWeek,
    String? fallbackStaffId,
    String? fallbackStaffName,
    String? fallbackStaffEmail,
    String? fallbackScheduledStart,
    String? fallbackScheduledEnd,
    bool isScheduled = false,
    bool isRestaurantOpen = true,
  }) {
    final date = HrSafety.text(data['date'], fallback: fallbackDate ?? '');
    final parsedDate = parseDateString(date);
    final staffId =
        HrSafety.text(data['staffId'], fallback: fallbackStaffId ?? '');
    final clockIn = HrSafety.date(data['clockIn']);
    final clockOut = HrSafety.date(data['clockOut']);
    // [FIX] Prefer the stored totalHoursWorked field — it is capped by
    // maxHoursPerDay and adjusted by regularization, matching payroll.
    // [DATA-03 FIX] Recalculate hours dynamically by summing actual breaks array
    // rather than relying only on a stale scalar, falling back to totalBreakMinutes or clock diff.
    final parsedBreaks = _parseMapList(data['breaks']).map((b) {
      final rawDur = b['durationMinutes'];
      if (rawDur is num) {
        final clamped = rawDur.toInt() < 0 ? 0 : rawDur.toInt();
        return {...b, 'durationMinutes': clamped};
      }
      return b;
    }).toList();

    int computedBreakMinutes = 0;
    for (final b in parsedBreaks) {
      final dur = b['durationMinutes'];
      if (dur is num) {
        computedBreakMinutes += dur.toInt() < 0 ? 0 : dur.toInt();
      } else if (b['start'] != null && b['end'] != null) {
        final s = HrSafety.date(b['start']);
        final e = HrSafety.date(b['end']);
        if (s != null && e != null && e.isAfter(s)) {
          computedBreakMinutes += e.difference(s).inMinutes;
        }
      }
    }
    final rawTotalBreak = data['totalBreakMinutes'];
    final storedBreakMinutes = rawTotalBreak is num
        ? rawTotalBreak.toInt()
        : (int.tryParse(rawTotalBreak?.toString() ?? '') ?? 0);
    final safeStoredBreakMinutes =
        storedBreakMinutes < 0 ? 0 : storedBreakMinutes;
    final resolvedTotalBreakMinutes =
        computedBreakMinutes > 0 ? computedBreakMinutes : safeStoredBreakMinutes;

    final rawStored = data['totalHoursWorked'];
    final storedHours = rawStored is num
        ? rawStored.toDouble()
        : double.tryParse(rawStored?.toString() ?? '');
    double totalHours = 0.0;
    if (storedHours != null && storedHours > 0) {
      totalHours = storedHours;
    } else if (clockIn != null && clockOut != null) {
      final rawDiff = clockOut.difference(clockIn).inSeconds / 3600.0;
      final net = rawDiff - (resolvedTotalBreakMinutes / 60.0);
      totalHours = net < 0 ? 0.0 : net;
    }

    final resolvedDocId = _nonEmpty(HrSafety.text(data['_docId'] ?? data['id'] ?? data['docId']));
    final parsedSessions = _parseMapList(data['sessions']);
    final isSplitShift = data['isSplitShift'] == true || parsedSessions.length > 1;
    final isOnBreak = data['isOnBreak'] == true;

    return AttendanceRowModel(
      date: date,
      dayOfWeek: fallbackDayOfWeek ?? parsedDate?.weekday ?? 1,
      staffId: staffId,
      staffName: HrSafety.text(
        data['staffName'],
        fallback: fallbackStaffName ?? staffId,
      ),
      staffEmail: HrSafety.text(
        data['staffEmail'],
        fallback: fallbackStaffEmail ?? '',
      ),
      branchIds: normalizeBranchIds(HrSafety.stringList(data['branchIds'])),
      scheduledStart: _nonEmpty(HrSafety.text(data['scheduledStart'],
          fallback: fallbackScheduledStart ?? '')),
      scheduledEnd: _nonEmpty(HrSafety.text(data['scheduledEnd'],
          fallback: fallbackScheduledEnd ?? '')),
      isScheduled: isScheduled,
      clockIn: HrSafety.date(data['clockIn']),
      clockOut: HrSafety.date(data['clockOut']),
      status: normalizeStatus(data['status'], fallback: 'unknown'),
      lateMinutes: HrSafety.integer(data['lateMinutes']),
      earlyLeaveMinutes: HrSafety.integer(data['earlyLeaveMinutes']),
      overtimeMinutes: HrSafety.integer(data['overtimeMinutes']),
      totalHoursWorked: totalHours.isFinite ? totalHours : 0,
      attendanceDocId: resolvedDocId,
      shiftId: _nonEmpty(HrSafety.text(data['shiftId'])),
      isOnBreak: isOnBreak,
      currentBreakType: _nonEmpty(HrSafety.text(data['currentBreakType'])),
      breaks: parsedBreaks,
      totalBreakMinutes: resolvedTotalBreakMinutes,
      isSplitShift: isSplitShift,
      sessions: parsedSessions,
      leaveType: _nonEmpty(HrSafety.text(data['leaveType'])),
      leaveRequestId: _nonEmpty(HrSafety.text(data['leaveRequestId'])),
      note: _nonEmpty(HrSafety.text(data['note'])),
      isRestaurantOpen: isRestaurantOpen,
      payrollLocked: HrSafety.isPayrollLocked(data),
      malformed: date.isEmpty || staffId.isEmpty,
    );
  }

  Map<String, dynamic> toRecordMap() {
    return {
      'date': date,
      'dayOfWeek': dayOfWeek,
      'staffId': staffId,
      'staffName': staffName,
      'staffEmail': staffEmail,
      'branchIds': branchIds,
      if (scheduledStart != null) 'scheduledStart': scheduledStart,
      if (scheduledEnd != null) 'scheduledEnd': scheduledEnd,
      if (clockIn != null) 'clockIn': Timestamp.fromDate(clockIn!),
      if (clockOut != null) 'clockOut': Timestamp.fromDate(clockOut!),
      'status': status,
      'lateMinutes': lateMinutes,
      'earlyLeaveMinutes': earlyLeaveMinutes,
      'overtimeMinutes': overtimeMinutes,
      'totalHoursWorked': totalHoursWorked,
      'isOnBreak': isOnBreak,
      if (currentBreakType != null) 'currentBreakType': currentBreakType,
      'breaks': breaks,
      'totalBreakMinutes': totalBreakMinutes,
      'isSplitShift': isSplitShift,
      'sessions': sessions,
      if (note != null) 'note': note,
      if (shiftId != null) 'shiftId': shiftId,
      if (leaveType != null) 'leaveType': leaveType,
      if (leaveRequestId != null) 'leaveRequestId': leaveRequestId,
      if (attendanceDocId != null) ...{
        '_docId': attendanceDocId,
        'docId': attendanceDocId,
        'id': attendanceDocId,
      },
      if (payrollLocked) 'payrollLocked': true,
    };
  }

  static String normalizeStatus(dynamic value, {String fallback = 'present'}) {
    final status = HrSafety.normalizeStatus(value, fallback: fallback);
    return attendanceDisplayStatuses.contains(status) ? status : fallback;
  }

  static Map<String, dynamic>? safeRecordFromDoc(
    QueryDocumentSnapshot doc, {
    String source = 'attendance',
  }) {
    try {
      final data = HrSafety.map(doc.data());
      if (data.isEmpty) return null;
      final row = AttendanceRowModel.fromAttendanceRecord({
        ...data,
        '_docId': doc.id,
      });
      if (row.malformed) {
        debugPrint('Skipped malformed $source row ${doc.id}');
        return null;
      }
      return row.toRecordMap();
    } catch (e, stack) {
      debugPrint('Skipped malformed $source row ${doc.id}: $e\n$stack');
      return null;
    }
  }

  static List<Map<String, dynamic>> recordsFromSnapshot(
    QuerySnapshot snapshot,
    List<String> filterBranchIds, {
    String source = 'attendance',
    bool isSuperAdmin = false,
  }) {
    final records = <Map<String, dynamic>>[];
    for (final doc in snapshot.docs) {
      final record = safeRecordFromDoc(doc, source: source);
      if (record == null) continue;
      if (matchesBranches(record, filterBranchIds, isSuperAdmin: isSuperAdmin)) {
        records.add(record);
      }
    }
    return records;
  }

  static bool matchesBranches(
    Map<String, dynamic> record,
    List<String> filterBranchIds, {
    bool isSuperAdmin = false,
  }) {
    final filter = normalizeBranchIds(filterBranchIds);
    if (filter.isEmpty) return isSuperAdmin;
    final recordBranchIds = HrSafety.stringList(record['branchIds']);
    return recordBranchIds.any(filter.contains);
  }

  static List<String> normalizeBranchIds(Iterable<dynamic> branchIds) {
    return branchIds
        .map((id) => id.toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  static DateTime? parseDateString(String value) {
    final parts = value.trim().split('-');
    if (parts.length != 3) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return null;
    return DateTime(year, month, day);
  }

  static String _scheduledStatusForDate(String date) {
    final parsed = parseDateString(date);
    if (parsed == null) return 'scheduled';
    final today = TimeUtils.nowQatar();
    final todayDate = DateTime(today.year, today.month, today.day);
    final rowDate = DateTime(parsed.year, parsed.month, parsed.day);
    return rowDate.isBefore(todayDate) ? 'absent' : 'scheduled';
  }

  static String? _nonEmpty(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static List<String> _mergeBranchIds(List<String> a, List<String> b) {
    return normalizeBranchIds([...a, ...b]);
  }

  static List<Map<String, dynamic>> _parseMapList(dynamic value) {
    if (value is! List) return const [];
    final result = <Map<String, dynamic>>[];
    for (final item in value) {
      if (item is Map<String, dynamic>) {
        result.add(Map<String, dynamic>.from(item));
      } else if (item is Map) {
        result.add(item.map((k, v) => MapEntry(k.toString(), v)));
      }
    }
    return result;
  }
}
