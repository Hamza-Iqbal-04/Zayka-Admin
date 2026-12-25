import 'package:flutter/material.dart';

/// Type-safe central enum for all Attendance Statuses across Zayka Admin.
/// Resolves [ARCH-05] and provides unified labels, colors, icons, and bucket classifications.
enum AttendanceStatus {
  present('present', 'PRESENT', Color(0xFF22C55E), Icons.check_circle_rounded),
  early('early', 'EARLY', Color(0xFF3B82F6), Icons.access_time),
  late('late', 'LATE', Color(0xFFF59E0B), Icons.timer_off_rounded),
  veryLate('very_late', 'VERY LATE', Color(0xFFEF4444), Icons.warning_rounded),
  absent('absent', 'ABSENT', Color(0xFF6B7280), Icons.person_off_rounded),
  earlyLeave('early_leave', 'EARLY LEAVE', Color(0xFFF97316), Icons.logout_rounded),
  overtime('overtime', 'OVERTIME', Color(0xFF8B5CF6), Icons.more_time),
  partialShift('partial_shift', 'PARTIAL', Color(0xFFEC4899), Icons.incomplete_circle),
  unscheduledPresent('unscheduled_present', 'UNSCHEDULED', Color(0xFFFCD34D), Icons.help_rounded),
  regularized('regularized', 'REGULARIZED', Color(0xFF14B8A6), Icons.edit_note),
  approvedLeave('approved_leave', 'ON LEAVE', Color(0xFF0EA5E9), Icons.event_available_rounded),
  unpaidLeave('unpaid_leave', 'UNPAID LEAVE', Color(0xFFDC2626), Icons.money_off_rounded),
  suspicious('suspicious', 'SUSPICIOUS', Color(0xFFDC2626), Icons.report_problem_rounded),
  autoClosed('auto_closed', 'AUTO CLOSED', Color(0xFF7C3AED), Icons.lock_clock),
  dayOff('day_off', 'DAY OFF', Color(0xFF94A3B8), Icons.weekend_rounded),
  scheduled('scheduled', 'SCHEDULED', Color(0xFF38BDF8), Icons.schedule_rounded),
  restaurantClosed('restaurant_closed', 'CLOSED', Color(0xFF64748B), Icons.store_mall_directory_outlined),
  rejected('rejected', 'REJECTED', Color(0xFF9CA3AF), Icons.cancel_rounded),
  cancelledLeaveReview('cancelled_leave_review', 'REVIEW REQUIRED', Color(0xFFF97316), Icons.event_busy_rounded),
  unknown('unknown', 'UNKNOWN', Color(0xFF6B7280), Icons.help_outline_rounded);

  final String code;
  final String label;
  final Color color;
  final IconData icon;

  const AttendanceStatus(this.code, this.label, this.color, this.icon);

  /// Safe parser from any string or dynamic value with fallback to [unknown].
  static AttendanceStatus fromString(dynamic value, {AttendanceStatus fallback = AttendanceStatus.unknown}) {
    if (value == null) return fallback;
    final str = value.toString().trim().toLowerCase();
    for (final s in AttendanceStatus.values) {
      if (s.code == str || s.name.toLowerCase() == str) {
        return s;
      }
    }
    return fallback;
  }

  /// Alias for [fromString] to support code parsing.
  static AttendanceStatus fromCode(dynamic value, {AttendanceStatus fallback = AttendanceStatus.unknown}) =>
      fromString(value, fallback: fallback);

  /// Whether this record belongs to the primary "Present" bucket.
  /// Mutually exclusive classification preventing double counting ([UI-02]).
  bool get isPresentBucket {
    switch (this) {
      case AttendanceStatus.present:
      case AttendanceStatus.early:
      case AttendanceStatus.earlyLeave:
      case AttendanceStatus.regularized:
      case AttendanceStatus.late:
      case AttendanceStatus.veryLate:
      case AttendanceStatus.partialShift:
      case AttendanceStatus.overtime:
      case AttendanceStatus.suspicious:
      case AttendanceStatus.autoClosed:
        return true;
      case AttendanceStatus.absent:
      case AttendanceStatus.approvedLeave:
      case AttendanceStatus.unpaidLeave:
      case AttendanceStatus.unscheduledPresent:
      case AttendanceStatus.dayOff:
      case AttendanceStatus.scheduled:
      case AttendanceStatus.restaurantClosed:
      case AttendanceStatus.rejected:
      case AttendanceStatus.cancelledLeaveReview:
      case AttendanceStatus.unknown:
        return false;
    }
  }

  /// Whether this status represents a late arrival.
  bool get isLateArrival =>
      this == AttendanceStatus.late ||
      this == AttendanceStatus.veryLate ||
      this == AttendanceStatus.partialShift;

  /// Whether this status represents overtime.
  bool get isOvertime => this == AttendanceStatus.overtime;

  /// Whether this status is on approved or unpaid leave.
  bool get isLeave =>
      this == AttendanceStatus.approvedLeave ||
      this == AttendanceStatus.unpaidLeave;

  /// Whether this status is an unscheduled pending arrival.
  bool get isPendingApproval => this == AttendanceStatus.unscheduledPresent;

  /// Set of all valid status codes for display.
  static Set<String> get allCodes =>
      AttendanceStatus.values.map((e) => e.code).toSet();
}
