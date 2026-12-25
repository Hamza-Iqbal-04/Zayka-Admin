import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/TimeUtils.dart';
import '../../../services/staff/attendance_read_model.dart';

// ─────────────────────────────────────────────────────────────────────────────
// STATUS DEFINITIONS & VISUAL ENCODINGS
// ─────────────────────────────────────────────────────────────────────────────

const Map<String, Color> attendanceStatusColor = {
  'present': Color(0xFF22C55E),
  'early': Color(0xFF3B82F6),
  'late': Color(0xFFF59E0B),
  'very_late': Color(0xFFEF4444),
  'absent': Color(0xFF6B7280),
  'early_leave': Color(0xFFF97316),
  'overtime': Color(0xFF8B5CF6),
  'partial_shift': Color(0xFFEC4899),
  'unscheduled_present': Color(0xFFFCD34D),
  'regularized': Color(0xFF14B8A6),
  'rejected': Color(0xFF9CA3AF),
  'suspicious': Color(0xFFDC2626),
  'auto_closed': Color(0xFF7C3AED),
  // Leave statuses
  'approved_leave': Color(0xFF0EA5E9),
  'unpaid_leave': Color(0xFFDC2626),
};

const Map<String, String> attendanceStatusLabel = {
  'present': 'PRESENT',
  'early': 'EARLY',
  'late': 'LATE',
  'very_late': 'VERY LATE',
  'absent': 'ABSENT',
  'early_leave': 'EARLY LEAVE',
  'overtime': 'OVERTIME',
  'partial_shift': 'PARTIAL',
  'unscheduled_present': 'UNSCHEDULED',
  'regularized': 'REGULARIZED',
  'rejected': 'REJECTED',
  'suspicious': 'SUSPICIOUS',
  'auto_closed': 'AUTO CLOSED',
  // Leave statuses
  'approved_leave': 'ON LEAVE',
  'unpaid_leave': 'UNPAID LEAVE',
};

const Map<String, IconData> attendanceStatusIcon = {
  'present': Icons.check_circle_rounded,
  'early': Icons.access_time,
  'late': Icons.timer_off_rounded,
  'very_late': Icons.warning_rounded,
  'absent': Icons.person_off_rounded,
  'early_leave': Icons.logout_rounded,
  'overtime': Icons.more_time,
  'partial_shift': Icons.incomplete_circle,
  'unscheduled_present': Icons.help_rounded,
  'regularized': Icons.edit_note,
  'rejected': Icons.cancel_rounded,
  'suspicious': Icons.report_problem_rounded,
  'auto_closed': Icons.lock_clock,
  // Leave statuses
  'approved_leave': Icons.event_available_rounded,
  'unpaid_leave': Icons.money_off_rounded,
};

// ─────────────────────────────────────────────────────────────────────────────
// DATE, TIME & HOURS FORMATTERS
// ─────────────────────────────────────────────────────────────────────────────

String fmtAttendanceTime(DateTime dt) {
  final qt = TimeUtils.getRestaurantTime(dt);
  final h = qt.hour > 12 ? qt.hour - 12 : (qt.hour == 0 ? 12 : qt.hour);
  final m = qt.minute.toString().padLeft(2, '0');
  final ampm = qt.hour >= 12 ? 'PM' : 'AM';
  return '$h:$m $ampm';
}

String fmtAttendanceDate(DateTime dt) =>
    '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';

String attendanceDayLabel(String dateStr) {
  if (dateStr.isEmpty) return '';
  try {
    final parts = dateStr.split('-');
    if (parts.length < 3) return '';
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return '';
    final dt = DateTime(year, month, day);
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return days[dt.weekday - 1];
  } catch (_) {
    return '';
  }
}

/// Computes total hours worked, prioritizing stored/capped hours,
/// then clock in/out duration difference.
double calculateAttendanceHours({
  required dynamic storedHours,
  required DateTime? clockIn,
  required DateTime? clockOut,
}) {
  final storedH = (storedHours as num?)?.toDouble();
  if (storedH != null && storedH > 0) {
    return storedH;
  }
  if (clockIn != null && clockOut != null) {
    final diff = clockOut.difference(clockIn).inSeconds / 3600.0;
    return diff > 0 ? diff : 0.0;
  }
  return 0.0;
}

String formatAttendanceHours(double totalH) {
  if (totalH <= 0) return '—';
  final h = totalH.floor();
  final m = ((totalH % 1) * 60).round();
  return '${h}h ${m}m';
}

TimeOfDay? timeOfDayFromClockString(String value) {
  final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value.trim());
  if (match == null) return null;
  final hour = int.tryParse(match.group(1)!);
  final minute = int.tryParse(match.group(2)!);
  if (hour == null || minute == null) return null;
  if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
  return TimeOfDay(hour: hour, minute: minute);
}

// ─────────────────────────────────────────────────────────────────────────────
// STREAM & BRANCH HELPERS
// ─────────────────────────────────────────────────────────────────────────────

Stream<T> shareAttendanceStream<T>(Stream<T> stream) {
  return stream.isBroadcast ? stream : stream.asBroadcastStream();
}

String? normalizeSelectedBranchId(String? branchId) {
  final normalized = branchId?.trim() ?? '';
  return normalized.isEmpty ? null : normalized;
}

bool sameCalendarDay(DateTime? a, DateTime b) {
  if (a == null) return false;
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

/// Normalizes and cleans a list of branch IDs by trimming, deduplicating,
/// and sorting.
List<String> normalizeBranchIds(Iterable<dynamic>? branchIds) {
  if (branchIds == null) return const [];
  return branchIds
      .map((id) => id.toString().trim())
      .where((id) => id.isNotEmpty)
      .toSet()
      .toList()
    ..sort();
}

/// Compares two branch ID lists for identical scoped membership.
/// Robust against null, unsorted order, or duplicates (fixes A-EC-1).
bool sameBranchScope(Iterable<dynamic>? a, Iterable<dynamic>? b) {
  if (a == null && b == null) return true;
  if (a == null || b == null) return false;
  final normA = normalizeBranchIds(a);
  final normB = normalizeBranchIds(b);
  if (normA.length != normB.length) return false;
  for (var i = 0; i < normA.length; i++) {
    if (normA[i] != normB[i]) return false;
  }
  return true;
}

/// Extracts records from a Firestore snapshot filtered by allowed branches.
List<Map<String, dynamic>> recordsFromAttendanceSnapshot(
  QuerySnapshot snapshot,
  List<String> filterBranchIds, {
  bool isSuperAdmin = false,
}) {
  return AttendanceRowModel.recordsFromSnapshot(
    snapshot,
    filterBranchIds,
    isSuperAdmin: isSuperAdmin,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// WORKING DAYS & LEAVE CALCULATIONS
// ─────────────────────────────────────────────────────────────────────────────

/// Calculates the number of working days between start and end dates inclusive,
/// excluding specified weekend days (fixes A-EC-3).
int calculateWorkingDays(
  DateTime start,
  DateTime end, {
  Iterable<int> weekendDays = const [DateTime.friday, DateTime.saturday],
}) {
  final weekendSet = weekendDays.toSet();
  int count = 0;
  var current = DateTime(start.year, start.month, start.day);
  final last = DateTime(end.year, end.month, end.day);
  while (!current.isAfter(last)) {
    if (!weekendSet.contains(current.weekday)) {
      count++;
    }
    current = current.add(const Duration(days: 1));
  }
  return count;
}

/// Safely extracts total break minutes from an attendance record,
/// supporting both stored 'totalBreakMinutes' and summing the 'breaks' list.
int extractAttendanceBreakMinutes(Map<String, dynamic> record) {
  final stored = (record['totalBreakMinutes'] as num?)?.toInt();
  if (stored != null && stored > 0) return stored;
  final breaks = record['breaks'] as List?;
  if (breaks != null && breaks.isNotEmpty) {
    return breaks.fold<int>(
      0,
      (total, b) =>
          total +
          (((b is Map ? b['durationMinutes'] : null) as num?)?.toInt() ?? 0),
    );
  }
  return 0;
}

/// Formats break duration for display, e.g. "45m" or "1h 15m".
String formatBreakDuration(int minutes) {
  if (minutes <= 0) return '0m';
  if (minutes < 60) return '${minutes}m';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m > 0 ? '${h}h ${m}m' : '${h}h';
}

