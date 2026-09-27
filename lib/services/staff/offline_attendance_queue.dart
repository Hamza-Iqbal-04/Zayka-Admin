import 'package:cloud_firestore/cloud_firestore.dart';
import '../../Widgets/TimeUtils.dart';

class OfflineAttendanceQueue {
  static const collection = 'offline_attendance_operations';
  static const pending = 'pending';
  static const processing = 'processing';
  static const completed = 'completed';
  static const failed = 'failed';
  static const skippedFeatureDisabled = 'skipped_feature_disabled';
  static const skippedPayrollLocked = 'skipped_payroll_locked';
  static const skippedBranchDenied = 'skipped_branch_denied';
  static const skippedStaffInactive = 'skipped_staff_inactive';
  static const skippedPayloadInvalid = 'skipped_payload_invalid';
  static const skippedDuplicateOperation = 'skipped_duplicate_operation';
  static const skippedPrivilegedOperation = 'skipped_privileged_operation';

  static const skippedStatuses = {
    skippedFeatureDisabled,
    skippedPayrollLocked,
    skippedBranchDenied,
    skippedStaffInactive,
    skippedPayloadInvalid,
    skippedDuplicateOperation,
    skippedPrivilegedOperation,
  };

  static const privilegedTypes = {
    'staff.add',
    'staff.update',
    'staff.deactivate',
    'staff.delete',
    'shift.add',
    'shift.update',
    'shift.delete',
    'attendance.approve_unscheduled',
    'attendance.reject_unscheduled',
    'attendance.regularize',
    'attendance.approve_record',
    'attendance.mark_absent',
  };

  static Future<String> queueOperation({
    required String type,
    required Map<String, dynamic> payload,
    Iterable<dynamic> branchIds = const [],
    String? createdBy,
    String? description,
    String? idempotencyKey,
  }) async {
    if (privilegedTypes.contains(type.trim())) {
      throw UnsupportedError(
        'Privileged operation "$type" cannot be queued offline. Privileged mutations require online server authorization.',
      );
    }
    final normalizedBranches = normalizeBranchIds(branchIds);
    final ref = FirebaseFirestore.instance.collection(collection).doc();
    // [C-4 FIX] Use TimeUtils.nowQatar() so all queue timestamps are in restaurant
    // timezone, not the device's local time (which may be wrong on non-QAT devices).
    final now = Timestamp.fromDate(TimeUtils.nowQatar());

    await ref.set({
      'type': type,
      'payload': _sanitize(payload),
      'branchIds': normalizedBranches,
      'status': pending,
      'attempts': 0,
      'description': description ?? type,
      'createdBy': createdBy ?? '',
      'idempotencyKey': idempotencyKey ?? ref.id,
      'createdAt': now,
      'updatedAt': now,
      'lastError': null,
    });

    return ref.id;
  }

  static List<String> normalizeBranchIds(Iterable<dynamic> ids) {
    return ids
        .map((id) => id.toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  static dynamic _sanitize(dynamic value) {
    if (value == null ||
        value is String ||
        value is num ||
        value is bool ||
        value is Timestamp) {
      return value;
    }
    if (value is DateTime) return Timestamp.fromDate(value);
    if (value is Iterable) return value.map(_sanitize).toList();
    if (value is Map) {
      return value.map(
        (key, child) => MapEntry(key.toString(), _sanitize(child)),
      );
    }
    return value.toString();
  }
}
