import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import 'hr_safety.dart';
import 'offline_attendance_queue.dart';
import 'staff_service.dart';

class OfflineAttendanceSyncService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  Timer? _debounce;
  bool _isReconciling = false;
  DateTime? _lastRunAt;
  int _lastSyncedCount = 0;
  int _lastFailedCount = 0;

  bool get isReconciling => _isReconciling;
  DateTime? get lastRunAt => _lastRunAt;
  int get lastSyncedCount => _lastSyncedCount;
  int get lastFailedCount => _lastFailedCount;

  static const supportedOperationTypes = {
    'staff.add',
    'staff.update',
    'staff.deactivate',
    'staff.delete',
    'shift.add',
    'shift.update',
    'shift.delete',
    'attendance.clock_in',
    'attendance.clock_out',
    'attendance.mark_absent',
    'attendance.approve_unscheduled',
    'attendance.reject_unscheduled',
    'attendance.regularize',
    'attendance.approve_record',
  };

  static OfflineAttendanceReplayValidation validateQueuedOperationShape({
    required String type,
    required Map<String, dynamic> payload,
  }) {
    final cleanType = type.trim();
    if (cleanType.isEmpty) {
      return const OfflineAttendanceReplayValidation.blocked(
        'Queued attendance work is missing an operation type.',
        reason: 'payload_invalid',
      );
    }
    if (!supportedOperationTypes.contains(cleanType)) {
      return const OfflineAttendanceReplayValidation.blocked(
        'Queued attendance work uses an unsupported operation.',
        reason: 'unknown_operation',
      );
    }

    bool hasAny(List<String> keys) =>
        keys.any((key) => _str(payload[key]).trim().isNotEmpty);

    switch (cleanType) {
      case 'attendance.clock_in':
        if (!hasAny(['attendanceDocId']) ||
            !hasAny(['staffId', 'staffEmail']) ||
            _stringList(payload['branchIds']).isEmpty) {
          return const OfflineAttendanceReplayValidation.blocked(
            'Queued clock-in is missing staff, branch, or operation details.',
            reason: 'payload_invalid',
          );
        }
        break;
      case 'attendance.clock_out':
      case 'attendance.mark_absent':
        if (!hasAny(['attendanceDocId'])) {
          return const OfflineAttendanceReplayValidation.blocked(
            'Queued attendance work is missing the attendance record.',
            reason: 'payload_invalid',
          );
        }
        break;
      case 'attendance.approve_unscheduled':
      case 'attendance.reject_unscheduled':
      case 'attendance.regularize':
      case 'attendance.approve_record':
        if (!hasAny(['docId'])) {
          return const OfflineAttendanceReplayValidation.blocked(
            'Queued attendance action is missing the attendance record.',
            reason: 'payload_invalid',
          );
        }
        break;
      case 'shift.add':
        if (!hasAny(['staffId', 'staffEmail']) ||
            _stringList(payload['branchIds']).isEmpty ||
            _str(payload['startTime']).isEmpty ||
            _str(payload['endTime']).isEmpty) {
          return const OfflineAttendanceReplayValidation.blocked(
            'Queued shift is missing staff, branch, or time details.',
            reason: 'payload_invalid',
          );
        }
        break;
      case 'shift.update':
      case 'shift.delete':
        if (!hasAny(['shiftId'])) {
          return const OfflineAttendanceReplayValidation.blocked(
            'Queued shift action is missing the shift record.',
            reason: 'payload_invalid',
          );
        }
        break;
      case 'staff.update':
      case 'staff.deactivate':
      case 'staff.delete':
        if (!hasAny(['staffId'])) {
          return const OfflineAttendanceReplayValidation.blocked(
            'Queued staff action is missing the staff record.',
            reason: 'payload_invalid',
          );
        }
        break;
      case 'staff.add':
        if (_map(payload['data']).isEmpty) {
          return const OfflineAttendanceReplayValidation.blocked(
            'Queued staff creation is missing staff details.',
            reason: 'payload_invalid',
          );
        }
        break;
    }

    return const OfflineAttendanceReplayValidation.allowed();
  }

  void scheduleReconcile({
    required List<String> branchIds,
    required String performedBy,
  }) {
    final scope = OfflineAttendanceQueue.normalizeBranchIds(branchIds);
    if (scope.isEmpty) return;

    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 4), () {
      reconcilePendingOperations(branchIds: scope, performedBy: performedBy);
    });
  }

  Future<void> reconcilePendingOperations({
    required List<String> branchIds,
    required String performedBy,
  }) async {
    if (_isReconciling) return;
    if (!await ConnectionUtils.hasInternetConnection()) return;

    _isReconciling = true;
    notifyListeners();

    var synced = 0;
    var failed = 0;
    try {
      final allowedBranches = branchIds.toSet();
      final snap = await _db
          .collection(OfflineAttendanceQueue.collection)
          .where('status', isEqualTo: OfflineAttendanceQueue.pending)
          .limit(75)
          .get();
      final docs = snap.docs.toList()
        ..sort((a, b) {
          final da = HrSafety.date(a.data()['createdAt']) ?? DateTime(0);
          final db = HrSafety.date(b.data()['createdAt']) ?? DateTime(0);
          return da.compareTo(db);
        });

      for (final doc in docs) {
        final data = doc.data();
        final opBranches =
            OfflineAttendanceQueue.normalizeBranchIds(data['branchIds'] ?? []);
        if (opBranches.isNotEmpty &&
            !opBranches.any(allowedBranches.contains)) {
          await _markSkipped(
            doc.reference,
            status: OfflineAttendanceQueue.skippedBranchDenied,
            message:
                'Queued attendance work belongs to a branch outside the current scope.',
            reason: 'branch_denied',
          );
          synced++;
          continue;
        }

        final ok = await _processOperation(
          doc.reference,
          data,
          operationId: doc.id,
          performedBy: performedBy,
        );
        if (ok) {
          synced++;
        } else {
          failed++;
        }
      }
    } catch (e) {
      debugPrint('⚠️ Offline attendance reconcile failed: $e');
    } finally {
      // [FIX] Use Qatar timezone for the lastRunAt audit field
      _lastRunAt = TimeUtils.nowQatar();
      _lastSyncedCount = synced;
      _lastFailedCount = failed;
      _isReconciling = false;
      notifyListeners();
    }
  }

  Future<bool> _processOperation(
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, dynamic> data, {
    required String operationId,
    required String performedBy,
  }) async {
    final attempts = (data['attempts'] as num?)?.toInt() ?? 0;
    final nextAttempt = attempts + 1;
    // [FIX] Use Qatar time as the operation's processing timestamp so it aligns
    // with all other attendance timestamps in the system.
    final now = Timestamp.fromDate(TimeUtils.nowQatar());

    try {
      final type = data['type']?.toString() ?? '';
      final payload = _map(data['payload']);
      final shape = validateQueuedOperationShape(type: type, payload: payload);
      if (!shape.allowed) {
        await _markSkipped(
          ref,
          status: OfflineAttendanceQueue.skippedPayloadInvalid,
          message: shape.message,
          reason: shape.reason ?? 'payload_invalid',
        );
        return true;
      }
      if (await _markSkippedIfFeatureDisabled(ref, data)) {
        return true;
      }
      if (await _markSkippedIfDuplicateOperation(
        ref,
        data,
        operationId: operationId,
      )) {
        return true;
      }
      if (await _markSkippedIfPayrollLocked(ref, data)) {
        return true;
      }
      if (await _markSkippedIfStaffInactive(ref, data)) {
        return true;
      }
      await ref.update({
        'status': OfflineAttendanceQueue.processing,
        'attempts': nextAttempt,
        'processingAt': now,
        'processingBy': performedBy,
        'updatedAt': now,
        'lastError': null,
      });

      await _applyOperation(
        type,
        payload,
        operationId: operationId,
      );

      await ref.update({
        'status': OfflineAttendanceQueue.completed,
        'completedAt': FieldValue.serverTimestamp(),
        'completedBy': performedBy,
        'updatedAt': FieldValue.serverTimestamp(),
        'lastError': null,
      });
      return true;
    } catch (e, stack) {
      debugPrint(
          '⚠️ Offline attendance operation ${ref.id} failed: $e\n$stack');
      final shouldRetry = nextAttempt < 3 && _isRetryable(e);
      await ref.update({
        'status': shouldRetry
            ? OfflineAttendanceQueue.pending
            : OfflineAttendanceQueue.failed,
        'lastError': e.toString(),
        'failedAt': shouldRetry ? null : FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return false;
    }
  }

  Future<bool> _markSkippedIfFeatureDisabled(
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, dynamic> data,
  ) async {
    final type = data['type']?.toString() ?? '';
    if (!_requiresAttendanceFeature(type)) return false;
    try {
      await HrSafety.requireAttendanceEnabled(
        _db,
        action: 'replay queued attendance work',
      );
      return false;
    } on HrFeatureDisabledException catch (e) {
      if (e.reason != 'attendance_feature_disabled') rethrow;
      await _markSkipped(
        ref,
        status: OfflineAttendanceQueue.skippedFeatureDisabled,
        message: e.message,
        reason: e.reason,
      );
      return true;
    }
  }

  bool _requiresAttendanceFeature(String type) {
    return type.startsWith('attendance.') || type.startsWith('shift.');
  }

  Future<bool> _markSkippedIfDuplicateOperation(
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, dynamic> data, {
    required String operationId,
  }) async {
    final type = data['type']?.toString() ?? '';
    if (!type.startsWith('attendance.')) return false;
    final payload = _map(data['payload']);
    final docId = _attendanceDocIdForPayload(payload);
    if (docId.isEmpty) return false;
    if (!await _attendanceDocAlreadyHasOperation(docId, operationId)) {
      return false;
    }
    await _markSkipped(
      ref,
      status: OfflineAttendanceQueue.skippedDuplicateOperation,
      message: 'Queued attendance operation was already applied.',
      reason: 'duplicate_operation',
    );
    return true;
  }

  Future<bool> _markSkippedIfPayrollLocked(
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, dynamic> data,
  ) async {
    final type = data['type']?.toString() ?? '';
    if (!type.startsWith('attendance.')) return false;
    final payload = _map(data['payload']);
    final docId = _attendanceDocIdForPayload(payload);
    if (docId.isEmpty) return false;
    final snap = await _db.collection('attendance').doc(docId).get();
    final current = snap.data();
    if (current == null || !HrSafety.isPayrollLocked(current)) return false;
    await _markSkipped(
      ref,
      status: OfflineAttendanceQueue.skippedPayrollLocked,
      message: 'Attendance record is locked by payroll.',
      reason: 'payroll_locked',
    );
    return true;
  }

  Future<bool> _markSkippedIfStaffInactive(
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, dynamic> data,
  ) async {
    final type = data['type']?.toString() ?? '';
    if (!type.startsWith('attendance.')) return false;
    final payload = _map(data['payload']);
    var staffId = _staffIdForPayload(payload);

    if (staffId.isEmpty) {
      final docId = _attendanceDocIdForPayload(payload);
      if (docId.isNotEmpty) {
        final attendance = await _db.collection('attendance').doc(docId).get();
        final attendanceData = attendance.data();
        if (attendanceData != null) {
          staffId = _str(attendanceData['staffId']);
          if (staffId.isEmpty) staffId = _str(attendanceData['staffEmail']);
        }
      }
    }
    if (staffId.isEmpty) return false;

    final candidates = <String>{
      staffId,
      staffId.trim().toLowerCase(),
      staffId.replaceAll('/', '_'),
    }..removeWhere((id) => id.trim().isEmpty);

    DocumentSnapshot<Map<String, dynamic>>? staffSnap;
    for (final candidate in candidates) {
      final snap = await _db.collection('staff').doc(candidate).get();
      if (snap.exists) {
        staffSnap = snap;
        break;
      }
    }
    final staffData = staffSnap?.data();
    if (staffData == null) return false;
    if (staffData['isActive'] != false) return false;

    await _markSkipped(
      ref,
      status: OfflineAttendanceQueue.skippedStaffInactive,
      message: 'Staff member is inactive.',
      reason: 'staff_inactive',
    );
    return true;
  }

  Future<void> _markSkipped(
    DocumentReference<Map<String, dynamic>> ref, {
    required String status,
    required String message,
    required String reason,
  }) async {
    await ref.update({
      'status': status,
      'skippedAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      'lastError': message,
      'skipReason': reason,
    });
  }

  String _attendanceDocIdForPayload(Map<String, dynamic> payload) {
    final candidates = [
      payload['attendanceDocId'],
      payload['docId'],
    ];
    for (final candidate in candidates) {
      final value = candidate?.toString().trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  String _staffIdForPayload(Map<String, dynamic> payload) {
    final candidates = [
      payload['staffId'],
      payload['staffEmail'],
    ];
    for (final candidate in candidates) {
      final value = candidate?.toString().trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  Future<void> _applyOperation(
    String type,
    Map<String, dynamic> payload, {
    required String operationId,
  }) async {
    switch (type) {
      case 'staff.add':
        await StaffService().addStaff(
          _map(payload['data']),
          _str(payload['createdBy']),
        );
        return;
      case 'staff.update':
        await StaffService().updateStaff(
          _str(payload['staffId']),
          _map(payload['data']),
          _str(payload['updatedBy']),
        );
        return;
      case 'staff.deactivate':
        await StaffService().deactivateStaff(
          _str(payload['staffId']),
          _str(payload['updatedBy']),
        );
        return;
      case 'staff.delete':
        await StaffService().deleteStaff(_str(payload['staffId']));
        return;
      case 'shift.add':
        await StaffService().addShift(
          staffId: _str(payload['staffId']),
          staffEmail: _str(payload['staffEmail']),
          staffName: _str(payload['staffName']),
          branchIds: _stringList(payload['branchIds']),
          dayOfWeek: _int(payload['dayOfWeek'], fallback: 1),
          startTime: _str(payload['startTime']),
          endTime: _str(payload['endTime']),
          shiftType: _str(payload['shiftType']),
          isOff: payload['isOff'] == true,
          createdBy: _str(payload['createdBy']),
        );
        return;
      case 'shift.update':
        await StaffService().updateShift(
          _str(payload['shiftId']),
          _map(payload['data']),
        );
        return;
      case 'shift.delete':
        await StaffService().deleteShift(_str(payload['shiftId']));
        return;
      case 'attendance.clock_in':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['attendanceDocId']),
          operationId,
        )) {
          await _markAttendanceSynced(
            _str(payload['attendanceDocId']),
            operationId: operationId,
          );
          return;
        }
        await StaffService().clockIn(
          staffId: _str(payload['staffId']),
          staffEmail: _str(payload['staffEmail']),
          staffName: _str(payload['staffName']),
          branchIds: _stringList(payload['branchIds']),
          scheduledStart: _optionalStr(payload['scheduledStart']),
          scheduledEnd: _optionalStr(payload['scheduledEnd']),
          shiftId: _optionalStr(payload['shiftId']),
          overrideClockInTime: _dateTamperProof(payload['clockInAt']),
        );
        await _markAttendanceSynced(
          _str(payload['attendanceDocId']),
          operationId: operationId,
        );
        return;
      case 'attendance.clock_out':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['attendanceDocId']),
          operationId,
        )) {
          await _markAttendanceSynced(
            _str(payload['attendanceDocId']),
            operationId: operationId,
          );
          return;
        }
        await StaffService().clockOut(
          _str(payload['attendanceDocId']),
          notes: _optionalStr(payload['notes']),
          overrideClockOutTime: _dateTamperProof(payload['clockOutAt']),
        );
        await _markAttendanceSynced(
          _str(payload['attendanceDocId']),
          operationId: operationId,
        );
        return;
      case 'attendance.mark_absent':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['attendanceDocId']),
          operationId,
        )) {
          await _markAttendanceSynced(
            _str(payload['attendanceDocId']),
            operationId: operationId,
          );
          return;
        }
        await StaffService().markAbsent(
          staffId: _str(payload['staffId']),
          staffEmail: _str(payload['staffEmail']),
          staffName: _str(payload['staffName']),
          branchIds: _stringList(payload['branchIds']),
          scheduledStart: _str(payload['scheduledStart']),
          scheduledEnd: _str(payload['scheduledEnd']),
          shiftId: _str(payload['shiftId']),
          autoAbsentAfterMinutes:
              _int(payload['autoAbsentAfterMinutes'], fallback: 30),
          attendanceDate: _dateOrNull(payload['attendanceDate']),
        );
        await _markAttendanceSynced(
          _str(payload['attendanceDocId']),
          operationId: operationId,
        );
        return;
      case 'attendance.approve_unscheduled':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['docId']),
          operationId,
        )) {
          await _markAttendanceSynced(
            _str(payload['docId']),
            operationId: operationId,
          );
          return;
        }
        await StaffService().approveUnscheduledArrival(
          _str(payload['docId']),
          _str(payload['approvedBy']),
          note: _optionalStr(payload['note']),
          retroShiftStart: _optionalStr(payload['retroShiftStart']),
          retroShiftEnd: _optionalStr(payload['retroShiftEnd']),
          retroShiftId: _optionalStr(payload['retroShiftId']),
        );
        await _markAttendanceSynced(
          _str(payload['docId']),
          operationId: operationId,
        );
        return;
      case 'attendance.reject_unscheduled':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['docId']),
          operationId,
        )) {
          await _markAttendanceSynced(
            _str(payload['docId']),
            operationId: operationId,
          );
          return;
        }
        await StaffService().rejectUnscheduledArrival(
          _str(payload['docId']),
          _str(payload['rejectedBy']),
        );
        await _markAttendanceSynced(
          _str(payload['docId']),
          operationId: operationId,
        );
        return;
      case 'attendance.regularize':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['docId']),
          operationId,
        )) {
          await _markAttendanceSynced(
            _str(payload['docId']),
            operationId: operationId,
          );
          return;
        }
        await StaffService().regularizeRecord(
          docId: _str(payload['docId']),
          managerId: _str(payload['managerId']),
          reason: _str(payload['reason']),
          newClockIn: _dateOrNull(payload['newClockIn']),
          newClockOut: _dateOrNull(payload['newClockOut']),
          newStatus: _optionalStr(payload['newStatus']),
          newNote: _optionalStr(payload['newNote']),
          newScheduledStart: _optionalStr(payload['newScheduledStart']),
          newScheduledEnd: _optionalStr(payload['newScheduledEnd']),
        );
        await _markAttendanceSynced(
          _str(payload['docId']),
          operationId: operationId,
        );
        return;
      case 'attendance.approve_record':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['docId']),
          operationId,
        )) {
          await _markAttendanceSynced(
            _str(payload['docId']),
            operationId: operationId,
          );
          return;
        }
        await StaffService().approveAttendanceRecord(
          _str(payload['docId']),
          approvedBy: _optionalStr(payload['approvedBy']),
        );
        await _markAttendanceSynced(
          _str(payload['docId']),
          operationId: operationId,
        );
        return;
      default:
        throw Exception('Unknown offline attendance operation: $type');
    }
  }

  Future<bool> _attendanceDocAlreadyHasOperation(
    String docId,
    String operationId,
  ) async {
    if (docId.isEmpty) return false;
    final snap = await _db.collection('attendance').doc(docId).get();
    if (!snap.exists) return false;
    final data = snap.data() ?? {};
    final clientOps = data['offlineClientOperationIds'];
    final syncedOps = data['offlineSyncedOperationIds'];
    final allOps = <String>{
      if (clientOps is Iterable) ...clientOps.map((e) => e.toString()),
      if (syncedOps is Iterable) ...syncedOps.map((e) => e.toString()),
    };
    return allOps.contains(operationId);
  }

  Future<void> _markAttendanceSynced(
    String docId, {
    String? operationId,
  }) async {
    if (docId.isEmpty) return;
    await _db.collection('attendance').doc(docId).set({
      'offlineSyncStatus': 'synced',
      'offlineSyncedAt': FieldValue.serverTimestamp(),
      if (operationId != null && operationId.isNotEmpty)
        'offlineSyncedOperationIds': FieldValue.arrayUnion([operationId]),
    }, SetOptions(merge: true));
  }

  bool _isRetryable(Object error) {
    if (error is FirebaseException) {
      return const {
        'aborted',
        'cancelled',
        'deadline-exceeded',
        'internal',
        'resource-exhausted',
        'unavailable',
        'unknown',
      }.contains(error.code);
    }
    return ConnectionUtils.isOfflineError(error) ||
        error.toString().toLowerCase().contains('network');
  }

  /// Extracts and validates offline device timestamps, clamping them if the clock has been tampered with to show a future time.
  DateTime _dateTamperProof(dynamic value) {
    final clientTime = _date(value);
    // [FIX] Use Qatar timezone as the server reference for tamper detection —
    // prevents the +3h UTC offset from creating a false-positive tamper alarm.
    final serverTime = TimeUtils.nowQatar();
    // Allow up to 5 minutes of client clock drift (latency/transit delay), clamp to server sync time if set in future
    if (clientTime.isAfter(serverTime.add(const Duration(minutes: 5)))) {
      debugPrint(
          '⚠️ [OfflineSync-Security] Tampered client timestamp detected: $clientTime. Clamping to server sync time: $serverTime.');
      return serverTime;
    }
    return clientTime;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }
}

class OfflineAttendanceReplayValidation {
  final bool allowed;
  final String message;
  final String? reason;

  const OfflineAttendanceReplayValidation({
    required this.allowed,
    required this.message,
    this.reason,
  });

  const OfflineAttendanceReplayValidation.allowed()
      : allowed = true,
        message = '',
        reason = null;

  const OfflineAttendanceReplayValidation.blocked(
    this.message, {
    this.reason,
  }) : allowed = false;
}

Map<String, dynamic> _map(dynamic value) {
  if (value is Map<String, dynamic>) return Map<String, dynamic>.from(value);
  if (value is Map) return value.map((k, v) => MapEntry(k.toString(), v));
  return <String, dynamic>{};
}

List<String> _stringList(dynamic value) {
  if (value is Iterable) {
    return value
        .map((id) => id.toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
  }
  final single = value?.toString().trim() ?? '';
  return single.isEmpty ? <String>[] : <String>[single];
}

String _str(dynamic value) => value?.toString() ?? '';

String? _optionalStr(dynamic value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

int _int(dynamic value, {required int fallback}) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

DateTime _date(dynamic value) => _dateOrNull(value) ?? DateTime.now();

DateTime? _dateOrNull(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is num) {
    try {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt());
    } catch (_) {
      return null;
    }
  }
  if (value is String) return DateTime.tryParse(value);
  return null;
}
