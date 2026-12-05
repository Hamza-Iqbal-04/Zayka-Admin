import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import 'attendance_config_service.dart';
import 'attendance_read_model.dart';
import 'hr_safety.dart';

class AttendanceActionGuard {
  const AttendanceActionGuard._();

  static AttendanceGuardResult validateConfig({
    required int gracePeriodMinutes,
    required int earlyArrivalMinutes,
    required int overtimeTriggerMinutes,
    required int autoAbsentAfterMinutes,
    required int veryLateThresholdMinutes,
    required int maxHoursPerDay,
  }) {
    final issues = <String>[];

    void range(String label, int value, int min, int max) {
      if (value < min || value > max) {
        issues.add('$label must be between $min and $max.');
      }
    }

    range('Grace period', gracePeriodMinutes, 0, 240);
    range('Early arrival window', earlyArrivalMinutes, 0, 240);
    range('Overtime buffer', overtimeTriggerMinutes, 0, 240);
    range('Auto-absent window', autoAbsentAfterMinutes, 1, 1440);
    range('Very late threshold', veryLateThresholdMinutes, 1, 1440);
    range('Maximum hours per day', maxHoursPerDay, 1, 72);

    if (veryLateThresholdMinutes < gracePeriodMinutes) {
      issues.add('Very late threshold must be greater than the grace period.');
    }
    if (autoAbsentAfterMinutes < gracePeriodMinutes) {
      issues.add('Auto-absent window must be greater than the grace period.');
    }

    return AttendanceGuardResult(
      allowed: issues.isEmpty,
      message: issues.join('\n'),
      reason: issues.isEmpty ? null : 'attendance_config_invalid',
    );
  }

  static AttendanceGuardResult validateLoadedConfig(
    AttendanceConfigService config,
  ) {
    if (!config.isLoaded) {
      return const AttendanceGuardResult(
        allowed: false,
        message:
            'Attendance rules are still loading. Please wait a moment and try again.',
        reason: 'attendance_config_not_loaded',
      );
    }
    return validateConfig(
      gracePeriodMinutes: config.gracePeriodMinutes,
      earlyArrivalMinutes: config.earlyArrivalMinutes,
      overtimeTriggerMinutes: config.overtimeTriggerMinutes,
      autoAbsentAfterMinutes: config.autoAbsentAfterMinutes,
      veryLateThresholdMinutes: config.veryLateThresholdMinutes,
      maxHoursPerDay: config.maxHoursPerDay,
    );
  }

  static Future<AttendanceGuardResult> validateLatestRecord({
    required FirebaseFirestore db,
    required String docId,
    required String actionLabel,
    List<String> branchIds = const [],
    Set<String>? allowedStatuses,
    bool requireOpenSession = false,
    bool requireClockInMissing = false,
  }) async {
    final cleanDocId = docId.trim();
    if (cleanDocId.isEmpty) {
      return AttendanceGuardResult.blocked(
        'Attendance record is unavailable. Please refresh and try again.',
        reason: 'missing_attendance_doc_id',
      );
    }

    try {
      final snap = await db.collection('attendance').doc(cleanDocId).get();
      if (!snap.exists) {
        return AttendanceGuardResult.blocked(
          'This attendance record no longer exists. Please refresh.',
          reason: 'attendance_record_missing',
        );
      }

      final data = HrSafety.map(snap.data());
      if (data.isEmpty) {
        return AttendanceGuardResult.blocked(
          'This attendance record could not be read safely. Please refresh.',
          reason: 'attendance_record_malformed',
        );
      }

      if (branchIds.isNotEmpty &&
          !AttendanceRowModel.matchesBranches(data, branchIds)) {
        return AttendanceGuardResult.blocked(
          'This attendance record belongs to another branch.',
          reason: 'attendance_branch_denied',
        );
      }

      if (HrSafety.isPayrollLocked(data)) {
        return AttendanceGuardResult.blocked(
          'This record is locked because payroll has already been prepared.',
          reason: 'attendance_payroll_locked',
        );
      }

      final date = HrSafety.date(data['clockIn']) ??
          HrSafety.date(data['clockOut']) ??
          _dateFromPlainString(data['date']?.toString() ?? '');
      if (date != null) {
        List<String> branches = HrSafety.stringList(data['branchIds']);
        if (branches.isEmpty) {
          final single =
              HrSafety.text(data['branchId'] ?? data['restaurantId']).trim();
          if (single.isNotEmpty) branches = [single];
        }

        for (final branchId in branches) {
          final isLocked = await checkPayrollLockedForBranch(
            db: db,
            month: date.month,
            year: date.year,
            branchId: branchId,
          );
          if (isLocked) {
            return AttendanceGuardResult.blocked(
              'This record is locked because payroll has already been prepared and locked for this branch/period.',
              reason: 'attendance_payroll_locked',
            );
          }
        }
      }

      final status = AttendanceRowModel.normalizeStatus(
        data['status'],
        fallback: '',
      );
      const closedStatuses = {
        'rejected',
        'day_off',
        'restaurant_closed',
      };
      if (closedStatuses.contains(status)) {
        return AttendanceGuardResult.blocked(
          'This attendance record is already closed and cannot be changed.',
          reason: 'attendance_record_closed',
        );
      }

      // [P0 FIX: Approved Leave Collision & Quota Theft Guard]
      if (status == 'approved_leave' || status == 'unpaid_leave') {
        return AttendanceGuardResult.blocked(
          'Staff member has an approved leave record for this date. Cancel or regularize leave before recording attendance.',
          reason: 'attendance_leave_collision',
        );
      }

      if (allowedStatuses != null &&
          allowedStatuses.isNotEmpty &&
          !allowedStatuses.contains(status)) {
        return AttendanceGuardResult.blocked(
          'This attendance action is no longer available for the latest status.',
          reason: 'attendance_stale_action',
        );
      }

      final hasClockIn = HrSafety.date(data['clockIn']) != null;
      final hasClockOut = HrSafety.date(data['clockOut']) != null;
      if (requireOpenSession && (!hasClockIn || hasClockOut)) {
        return AttendanceGuardResult.blocked(
          'This open session was already closed. Please refresh.',
          reason: 'attendance_session_not_open',
        );
      }
      if (requireClockInMissing && hasClockIn && !hasClockOut) {
        return AttendanceGuardResult.blocked(
          'This staff member already has an active clock-in for this record.',
          reason: 'attendance_already_clocked_in',
        );
      }

      return const AttendanceGuardResult.allowed();
    } catch (e, stack) {
      debugPrint(
        'Attendance latest-record validation failed for $actionLabel/$docId: $e\n$stack',
      );
      return AttendanceGuardResult.blocked(
        'Attendance could not be verified before this action. Please retry.',
        reason: 'attendance_latest_check_failed',
      );
    }
  }

  static AttendanceGuardResult validateLeaveData({
    required Map<String, dynamic> data,
    required String actionLabel,
    List<String> branchIds = const [],
    Set<String>? allowedStatuses,
  }) {
    if (data.isEmpty) {
      return AttendanceGuardResult.blocked(
        'This leave request could not be read safely. Please refresh.',
        reason: 'leave_request_malformed',
      );
    }

    final staffId = HrSafety.text(data['staffId']).trim();
    final startDate = HrSafety.date(data['startDate']) ??
        _dateFromPlainString(HrSafety.text(data['startDate']));
    final endDate = HrSafety.date(data['endDate']) ??
        _dateFromPlainString(HrSafety.text(data['endDate']));
    if (staffId.isEmpty ||
        startDate == null ||
        endDate == null ||
        endDate.isBefore(startDate)) {
      return AttendanceGuardResult.blocked(
        'This leave request has incomplete details. Please refresh.',
        reason: 'leave_request_malformed',
      );
    }

    if (branchIds.isNotEmpty) {
      final requestBranches = HrSafety.stringList(data['branchIds']);
      if (requestBranches.isNotEmpty &&
          !requestBranches.any(branchIds.toSet().contains)) {
        return AttendanceGuardResult.blocked(
          'This leave request belongs to another branch.',
          reason: 'leave_branch_denied',
        );
      }
    }

    final status =
        HrSafety.normalizeStatus(data['status'], fallback: 'pending');
    if (allowedStatuses != null &&
        allowedStatuses.isNotEmpty &&
        !allowedStatuses.contains(status)) {
      return AttendanceGuardResult.blocked(
        'This leave action is no longer available for the latest status.',
        reason: 'leave_stale_action',
      );
    }

    return const AttendanceGuardResult.allowed();
  }

  static Future<AttendanceGuardResult> validateLatestLeaveRequest({
    required FirebaseFirestore db,
    required String requestId,
    required String actionLabel,
    List<String> branchIds = const [],
    Set<String>? allowedStatuses,
    bool blockIfAttendancePayrollLocked = false,
  }) async {
    final cleanRequestId = requestId.trim();
    if (cleanRequestId.isEmpty) {
      return AttendanceGuardResult.blocked(
        'Leave request is unavailable. Please refresh and try again.',
        reason: 'missing_leave_request_id',
      );
    }

    try {
      final snap =
          await db.collection('leave_requests').doc(cleanRequestId).get();
      if (!snap.exists) {
        return AttendanceGuardResult.blocked(
          'This leave request no longer exists. Please refresh.',
          reason: 'leave_request_missing',
        );
      }

      final data = HrSafety.map(snap.data());
      final basic = validateLeaveData(
        data: data,
        actionLabel: actionLabel,
        branchIds: branchIds,
        allowedStatuses: allowedStatuses,
      );
      if (!basic.allowed) return basic;

      if (blockIfAttendancePayrollLocked) {
        final attSnap = await db
            .collection('attendance')
            .where('leaveRequestId', isEqualTo: cleanRequestId)
            .limit(50)
            .get();
        for (final doc in attSnap.docs) {
          if (HrSafety.isPayrollLocked(HrSafety.map(doc.data()))) {
            return AttendanceGuardResult.blocked(
              'This leave request touches attendance already locked by payroll.',
              reason: 'leave_payroll_locked',
            );
          }
        }

        final startDate = HrSafety.date(data['startDate']) ?? _dateFromPlainString(HrSafety.text(data['startDate']));
        final endDate = HrSafety.date(data['endDate']) ?? _dateFromPlainString(HrSafety.text(data['endDate']));
        final staffBranchIds = HrSafety.stringList(data['branchIds'] ?? data['restaurantIds']);
        final staffId = HrSafety.text(data['staffId']).trim();

        if (startDate != null && endDate != null && staffId.isNotEmpty) {
          List<String> branches = [];
          if (staffBranchIds.isNotEmpty) {
            branches = staffBranchIds;
          } else {
            try {
              final staffDoc = await db.collection('staff').doc(staffId).get();
              if (staffDoc.exists) {
                branches = HrSafety.stringList(staffDoc.data()?['branchIds']);
              }
            } catch (_) {}
          }
          if (branches.isEmpty && branchIds.isNotEmpty) {
            branches = branchIds;
          }

          if (branches.isNotEmpty) {
            // BE-03: Batch checks across month-year ranges to avoid N+1 serial round-trips
            final distinctMonthYears = <String, DateTime>{};
            var cur = DateTime(startDate.year, startDate.month, 1);
            final endLimit = DateTime(endDate.year, endDate.month + 1, 1);
            while (cur.isBefore(endLimit)) {
              distinctMonthYears['${cur.year}_${cur.month}'] = cur;
              cur = DateTime(cur.year, cur.month + 1, 1);
            }

            final checkedLocks = <String, bool>{};
            for (final entry in distinctMonthYears.entries) {
              final dt = entry.value;
              for (final bId in branches) {
                final cacheKey = '${bId}_${dt.year}_${dt.month}';
                if (checkedLocks[cacheKey] == true) continue;
                final isLocked = await checkPayrollLockedForBranch(
                  db: db,
                  month: dt.month,
                  year: dt.year,
                  branchId: bId,
                );
                checkedLocks[cacheKey] = isLocked;
                if (isLocked) {
                  return AttendanceGuardResult.blocked(
                    'This leave request spans dates locked by an approved payroll run for Branch $bId.',
                    reason: 'leave_payroll_locked',
                  );
                }
              }
            }
          }
        }
      }

      return const AttendanceGuardResult.allowed();
    } catch (e, stack) {
      debugPrint(
        'Attendance latest-leave validation failed for $actionLabel/$requestId: $e\n$stack',
      );
      return AttendanceGuardResult.blocked(
        'Leave request could not be verified before this action. Please retry.',
        reason: 'leave_latest_check_failed',
      );
    }
  }

  /// Sanitizes branch ID for safe document lookup and query filtering
  static String cleanBranchId(String branchId) =>
      branchId.trim().replaceAll('/', '_');

  static Future<bool> checkPayrollLockedForBranch({
    required FirebaseFirestore db,
    required int month,
    required int year,
    required String branchId,
  }) async {
    final clean = cleanBranchId(branchId);
    if (clean.isEmpty) return false;
    try {
      // BE-02: Push branch filter to server with arrayContains
      Query<Map<String, dynamic>> query = db
          .collection('payroll_runs')
          .where('month', isEqualTo: month)
          .where('year', isEqualTo: year);

      QuerySnapshot<Map<String, dynamic>> snap;
      try {
        snap = await query.where('branchIds', arrayContains: clean).get();
        if (snap.docs.isEmpty) {
          // Check for single branchId field in legacy runs
          final fallbackSnap = await query.where('branchId', isEqualTo: clean).get();
          if (fallbackSnap.docs.isNotEmpty) {
            snap = fallbackSnap;
          }
        }
      } catch (_) {
        snap = await query.get();
      }

      for (final doc in snap.docs) {
        final data = doc.data();
        final status = data['status']?.toString().toLowerCase().trim() ?? '';
        if (status == 'cancelled' ||
            status == 'voided' ||
            status == 'deleted' ||
            status == 'reopened' ||
            status == 'unlocked') {
          continue;
        }
        final runBranches = data['branchIds'];
        if (runBranches is List) {
          if (runBranches.map((b) => b.toString().trim()).contains(clean)) {
            return true;
          }
        } else if (data['branchId']?.toString().trim() == clean) {
          return true;
        }
      }
    } catch (e) {
      debugPrint('⚠️ [AttendanceActionGuard] error checking payroll lock: $e');
    }
    return false;
  }

  static String friendlyError(Object error) {
    debugPrint('Attendance action failed: $error');
    if (error is HrFeatureDisabledException) return error.message;
    final message = error.toString().toLowerCase();
    if (message.contains('permission') || message.contains('denied')) {
      return 'You do not have permission to perform this attendance action.';
    }
    if (message.contains('payroll') && message.contains('lock')) {
      return 'This attendance record is locked because payroll has already been prepared.';
    }
    if (message.contains('leave') && message.contains('handled')) {
      return 'This leave request was already handled. Please refresh.';
    }
    if (message.contains('leave') && message.contains('overlaps')) {
      return 'This leave request overlaps another leave or locked attendance record.';
    }
    if (message.contains('already') || message.contains('stale')) {
      return 'This record was already updated. Please refresh and try again.';
    }
    if (message.contains('network') ||
        message.contains('unavailable') ||
        message.contains('timeout')) {
      return 'Attendance could not be updated right now. Check the connection and try again.';
    }
    return 'Attendance could not be updated safely. Please refresh and try again.';
  }

  static DateTime? _dateFromPlainString(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final iso = DateTime.tryParse(trimmed);
    if (iso != null) return iso;
    final parts = trimmed.split('-');
    if (parts.length < 3) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return null;
    return DateTime(year, month, day);
  }
}

class AttendanceGuardResult implements Exception {
  final bool allowed;
  final String message;
  final String? reason;

  const AttendanceGuardResult({
    required this.allowed,
    required this.message,
    this.reason,
  });

  const AttendanceGuardResult.allowed()
      : allowed = true,
        message = '',
        reason = null;

  const AttendanceGuardResult.blocked(
    this.message, {
    this.reason,
  }) : allowed = false;

  void throwIfBlocked() {
    if (allowed) return;
    throw this;
  }

  @override
  String toString() => message;
}
