import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import 'attendance_mutation_service.dart';
import 'hr_safety.dart';
import 'offline_attendance_queue.dart';
import 'staff_service.dart';

class OfflineAttendanceSyncService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final StaffService _staffService;
  final AttendanceMutationService _mutationService;

  OfflineAttendanceSyncService({
    StaffService? staffService,
    AttendanceMutationService? mutationService,
  })  : _staffService = staffService ?? StaffService(),
        _mutationService = mutationService ?? AttendanceMutationService();

  Timer? _debounce;
  bool _disposed = false;
  bool _isReconciling = false;
  DateTime? _lastRunAt;
  int _lastSyncedCount = 0;
  int _lastFailedCount = 0;
  int _pendingCount = 0;
  bool _justSynced = false;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  static int _operationSortOrder(String type) {
    switch (type.trim()) {
      case 'attendance.clock_in':
        return 0;
      case 'attendance.start_break':
        return 1;
      case 'attendance.end_break':
        return 2;
      case 'attendance.clock_out':
        return 3;
      default:
        return 99;
    }
  }

  bool get isReconciling => _isReconciling;
  DateTime? get lastRunAt => _lastRunAt;
  int get lastSyncedCount => _lastSyncedCount;
  int get lastFailedCount => _lastFailedCount;
  int get pendingCount => _pendingCount;
  bool get justSynced => _justSynced;

  /// Operations that require manager authority and are strictly blocked from client replay.
  static const privilegedOperationTypes = {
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

  /// Only authentic employee punch actions are allowed for offline queueing & replay.
  static const supportedOperationTypes = {
    'attendance.clock_in',
    'attendance.clock_out',
    'attendance.start_break',
    'attendance.end_break',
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
    if (privilegedOperationTypes.contains(cleanType)) {
      return const OfflineAttendanceReplayValidation.blocked(
        'Privileged operations cannot be replayed from the offline queue. Use online server actions.',
        reason: 'privileged_operation_denied',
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
      case 'attendance.start_break':
      case 'attendance.end_break':
      case 'attendance.clock_out':
        if (!hasAny(['attendanceDocId'])) {
          return const OfflineAttendanceReplayValidation.blocked(
            'Queued attendance work is missing the attendance record.',
            reason: 'payload_invalid',
          );
        }
        break;
      default:
        return const OfflineAttendanceReplayValidation.blocked(
          'Queued attendance work uses an unsupported operation.',
          reason: 'unknown_operation',
        );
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
    if (_isReconciling || _disposed) return;
    if (!await ConnectionUtils.hasInternetConnection()) return;

    _isReconciling = true;
    _safeNotify();

    var synced = 0;
    var failed = 0;
    var remainingPending = 0;
    try {
      // [OFF-01] Ensure any locally saved SharedPreferences queue items are synced to Firestore
      await OfflineAttendanceQueue.syncLocalQueueToFirestore();

      final allowedBranches =
          OfflineAttendanceQueue.normalizeBranchIds(branchIds).toSet();
      final caller = performedBy.trim().toLowerCase();
      final snap = await _db
          .collection(OfflineAttendanceQueue.collection)
          .where('status', isEqualTo: OfflineAttendanceQueue.pending)
          .limit(75)
          .get();
      final docs = snap.docs.toList()
        ..sort((a, b) {
          final da = HrSafety.date(a.data()['createdAt']) ?? DateTime(0);
          final db = HrSafety.date(b.data()['createdAt']) ?? DateTime(0);
          final cmp = da.compareTo(db);
          if (cmp != 0) return cmp;
          return _operationSortOrder(_str(a.data()['type']))
              .compareTo(_operationSortOrder(_str(b.data()['type'])));
        });

      _pendingCount = docs.length;
      remainingPending = docs.length;
      _safeNotify();

      for (final doc in docs) {
        final data = doc.data();
        final opBranches =
            OfflineAttendanceQueue.normalizeBranchIds(data['branchIds'] ?? []);
        final createdBy = _str(data['createdBy']).trim().toLowerCase();

        // Never delete or mark skipped foreign-branch or other-user operations.
        if (opBranches.isNotEmpty) {
          if (!opBranches.any(allowedBranches.contains)) {
            continue;
          }
        } else if (createdBy.isNotEmpty && caller.isNotEmpty && createdBy != caller) {
          continue;
        }

        final outcome = await _processOperation(
          doc.reference,
          data,
          operationId: doc.id,
          performedBy: performedBy,
        );
        switch (outcome) {
          case _ReplayOutcome.synced:
            synced++;
            remainingPending--;
            break;
          case _ReplayOutcome.terminalFailed:
            failed++;
            remainingPending--;
            break;
          case _ReplayOutcome.retryPending:
            failed++;
            break;
        }
      }

      // Sweep stale failed ops older than 14 days (BE-06)
      unawaited(_archiveStaleFailedOperations());
    } catch (e) {
      debugPrint('⚠️ Offline attendance reconcile failed: $e');
    } finally {
      // [FIX] Use Qatar timezone for the lastRunAt audit field
      _lastRunAt = TimeUtils.nowQatar();
      _lastSyncedCount = synced;
      _lastFailedCount = failed;
      _pendingCount = remainingPending < 0 ? 0 : remainingPending;
      _isReconciling = false;
      if (synced > 0) {
        _justSynced = true;
        Future.delayed(const Duration(seconds: 3), () {
          if (_disposed) return;
          _justSynced = false;
          _safeNotify();
        });
      }
      _safeNotify();
    }
  }

  Future<_ReplayOutcome> _processOperation(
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
      // BE-06 / OFF-02: Check exponential retry backoff timestamp
      final nextRetryAt = HrSafety.date(data['nextRetryAt']);
      if (nextRetryAt != null && nextRetryAt.isAfter(TimeUtils.nowQatar())) {
        return _ReplayOutcome.retryPending;
      }

      final type = data['type']?.toString() ?? '';
      final payload = _map(data['payload']);
      final shape = validateQueuedOperationShape(type: type, payload: payload);
      if (!shape.allowed) {
        final skipStatus = shape.reason == 'privileged_operation_denied'
            ? OfflineAttendanceQueue.skippedPrivilegedOperation
            : OfflineAttendanceQueue.skippedPayloadInvalid;
        await _markSkipped(
          ref,
          status: skipStatus,
          message: shape.message,
          reason: shape.reason ?? 'payload_invalid',
        );
        return _ReplayOutcome.synced;
      }
      if (await _markSkippedIfFeatureDisabled(ref, data)) {
        return _ReplayOutcome.synced;
      }
      if (await _markSkippedIfDuplicateOperation(
        ref,
        data,
        operationId: operationId,
      )) {
        return _ReplayOutcome.synced;
      }
      if (await _markSkippedIfPayrollLocked(ref, data)) {
        return _ReplayOutcome.synced;
      }
      if (await _markSkippedIfStaffInactive(ref, data)) {
        return _ReplayOutcome.synced;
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
      await OfflineAttendanceQueue.removeFromLocalQueue(ref.id);
      return _ReplayOutcome.synced;
    } catch (e, stack) {
      debugPrint(
          '⚠️ Offline attendance operation ${ref.id} failed: $e\n$stack');
      final shouldRetry = nextAttempt < 4 && _isRetryable(e);
      // BE-06 / OFF-02: Exponential backoff delay (2^attempts * 15 seconds)
      final backoffSeconds = (1 << nextAttempt) * 15;
      final retryAt = TimeUtils.nowQatar().add(Duration(seconds: backoffSeconds));

      await ref.update({
        'status': shouldRetry
            ? OfflineAttendanceQueue.pending
            : OfflineAttendanceQueue.failed,
        'attempts': nextAttempt,
        'nextRetryAt': shouldRetry ? Timestamp.fromDate(retryAt) : null,
        'lastError': e.toString(),
        'failedAt': shouldRetry ? null : FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      if (!shouldRetry) {
        await OfflineAttendanceQueue.removeFromLocalQueue(ref.id);
        return _ReplayOutcome.terminalFailed;
      }
      return _ReplayOutcome.retryPending;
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
    await OfflineAttendanceQueue.removeFromLocalQueue(ref.id);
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
    if (privilegedOperationTypes.contains(type)) {
      throw UnsupportedError(
        'Privileged operation "$type" is blocked from offline execution to prevent privilege escalation.',
      );
    }

    switch (type) {
      case 'attendance.clock_in':
        final docId = _str(payload['attendanceDocId']);
        if (await _attendanceDocAlreadyHasOperation(
          docId,
          operationId,
        )) {
          await _markAttendanceSynced(
            docId,
            operationId: operationId,
          );
          return;
        }
        // Guard against approved leave overwrite
        if (docId.isNotEmpty) {
          final existingAtt =
              await _db.collection('attendance').doc(docId).get();
          if (existingAtt.exists) {
            final st =
                existingAtt.data()?['status']?.toString().toLowerCase() ?? '';
            if (st == 'approved_leave' || st == 'unpaid_leave') {
              debugPrint(
                  '⚠️ [OfflineSync] Skipping clock_in for $docId due to existing approved leave record.');
              await _markAttendanceSynced(
                docId,
                operationId: operationId,
              );
              return;
            }
          }
        }
        try {
          final branchList = _stringList(payload['branchIds']);
          final primaryBranch = branchList.isNotEmpty ? branchList.first : '';
          bool usedCloudFunction = false;
          try {
            // Route through Cloud Functions with authentic offline timestamp preserved
            final punchTime = _dateTamperProof(payload['clockInAt']);
            await _mutationService.clockIn(
              staffId: _str(payload['staffId']),
              branchId: primaryBranch,
              employeePin: _optionalStr(payload['employeePin']),
              terminalDeviceId: _optionalStr(payload['terminalDeviceId']),
              latitude: payload['latitude'] is num ? (payload['latitude'] as num).toDouble() : null,
              longitude: payload['longitude'] is num ? (payload['longitude'] as num).toDouble() : null,
              accuracy: payload['accuracy'] is num ? (payload['accuracy'] as num).toDouble() : null,
              offlineQueuedPunchTime: punchTime,
            );
            usedCloudFunction = true;
          } catch (funcErr) {
            final errText = funcErr.toString().toLowerCase();
            final isAuthOrPerm = (funcErr is FirebaseException &&
                    const {'permission-denied', 'unauthenticated'}
                        .contains(funcErr.code)) ||
                errText.contains('permission-denied') ||
                errText.contains('permission denied') ||
                errText.contains('unauthenticated') ||
                errText.contains('missing or insufficient permissions');
            if (isAuthOrPerm) {
              rethrow;
            }
            debugPrint('ℹ️ [OfflineSync] Cloud Function clock-in fallback to StaffService: $funcErr');
          }

          if (!usedCloudFunction) {
            await _staffService.clockIn(
              staffId: _str(payload['staffId']),
              staffEmail: _str(payload['staffEmail']),
              staffName: _str(payload['staffName']),
              branchIds: branchList,
              scheduledStart: _optionalStr(payload['scheduledStart']),
              scheduledEnd: _optionalStr(payload['scheduledEnd']),
              shiftId: _optionalStr(payload['shiftId']),
              overrideClockInTime: _dateTamperProof(payload['clockInAt']),
              latitude: payload['latitude'] is num ? (payload['latitude'] as num).toDouble() : null,
              longitude: payload['longitude'] is num ? (payload['longitude'] as num).toDouble() : null,
              accuracy: payload['accuracy'] is num ? (payload['accuracy'] as num).toDouble() : null,
            );
          }
        } catch (e) {
          if (e.toString().contains('already clocked in')) {
            debugPrint('ℹ️ [OfflineSync] Staff $docId was already clocked in, treating as synced.');
          } else {
            rethrow;
          }
        }
        await _markAttendanceSynced(
          docId,
          operationId: operationId,
        );
        return;
      case 'attendance.start_break':
        final startBreakDocId = _str(payload['attendanceDocId']);
        if (await _attendanceDocAlreadyHasOperation(
          startBreakDocId,
          operationId,
        )) {
          await _markAttendanceSynced(
            startBreakDocId,
            operationId: operationId,
          );
          return;
        }
        try {
          bool usedCloudFunction = false;
          final breakStartPunch = _dateTamperProof(payload['breakStartAt']);
          try {
            await _mutationService.startBreak(
              attendanceDocId: startBreakDocId,
              breakType: _str(payload['breakType']).isNotEmpty
                  ? _str(payload['breakType'])
                  : 'meal',
              note: _optionalStr(payload['note']),
              offlineQueuedPunchTime: breakStartPunch,
            );
            usedCloudFunction = true;
          } catch (funcErr) {
            final errText = funcErr.toString().toLowerCase();
            final isAuthOrPerm = (funcErr is FirebaseException &&
                    const {'permission-denied', 'unauthenticated'}
                        .contains(funcErr.code)) ||
                errText.contains('permission-denied') ||
                errText.contains('permission denied') ||
                errText.contains('unauthenticated') ||
                errText.contains('already on break') ||
                errText.contains('already clocked out');
            if (isAuthOrPerm) rethrow;
            debugPrint('ℹ️ [OfflineSync] Cloud Function startBreak fallback: $funcErr');
          }
          if (!usedCloudFunction) {
            await _staffService.startBreak(
              startBreakDocId,
              breakType: _str(payload['breakType']).isNotEmpty
                  ? _str(payload['breakType'])
                  : 'meal',
              note: _optionalStr(payload['note']),
            );
          }
        } catch (e) {
          if (e.toString().contains('already on a break') ||
              e.toString().contains('already on break')) {
            debugPrint('ℹ️ [OfflineSync] Staff $startBreakDocId already on break, treating as synced.');
          } else {
            rethrow;
          }
        }
        await _markAttendanceSynced(
          startBreakDocId,
          operationId: operationId,
        );
        return;
      case 'attendance.end_break':
        final endBreakDocId = _str(payload['attendanceDocId']);
        if (await _attendanceDocAlreadyHasOperation(
          endBreakDocId,
          operationId,
        )) {
          await _markAttendanceSynced(
            endBreakDocId,
            operationId: operationId,
          );
          return;
        }
        try {
          bool usedCloudFunction = false;
          final breakEndPunch = _dateTamperProof(payload['breakEndAt']);
          try {
            await _mutationService.endBreak(
              attendanceDocId: endBreakDocId,
              offlineQueuedPunchTime: breakEndPunch,
            );
            usedCloudFunction = true;
          } catch (funcErr) {
            final errText = funcErr.toString().toLowerCase();
            final isAuthOrPerm = (funcErr is FirebaseException &&
                    const {'permission-denied', 'unauthenticated'}
                        .contains(funcErr.code)) ||
                errText.contains('permission-denied') ||
                errText.contains('permission denied') ||
                errText.contains('unauthenticated') ||
                errText.contains('not currently on a break');
            if (isAuthOrPerm) rethrow;
            debugPrint('ℹ️ [OfflineSync] Cloud Function endBreak fallback: $funcErr');
          }
          if (!usedCloudFunction) {
            await _staffService.endBreak(endBreakDocId);
          }
        } catch (e) {
          if (e.toString().contains('not currently on a break')) {
            debugPrint('ℹ️ [OfflineSync] Break for $endBreakDocId was already ended, treating as synced.');
          } else {
            rethrow;
          }
        }
        await _markAttendanceSynced(
          endBreakDocId,
          operationId: operationId,
        );
        return;
      case 'attendance.clock_out':
        final clockOutDocId = _str(payload['attendanceDocId']);
        if (await _attendanceDocAlreadyHasOperation(
          clockOutDocId,
          operationId,
        )) {
          await _markAttendanceSynced(
            clockOutDocId,
            operationId: operationId,
          );
          return;
        }
        try {
          bool usedCloudFunction = false;
          final clockOutPunch = _dateTamperProof(payload['clockOutAt']);
          try {
            await _mutationService.clockOut(
              attendanceDocId: clockOutDocId,
              notes: _optionalStr(payload['notes']),
              offlineQueuedPunchTime: clockOutPunch,
            );
            usedCloudFunction = true;
          } catch (funcErr) {
            final errText = funcErr.toString().toLowerCase();
            final isAuthOrPerm = (funcErr is FirebaseException &&
                    const {'permission-denied', 'unauthenticated'}
                        .contains(funcErr.code)) ||
                errText.contains('permission-denied') ||
                errText.contains('permission denied') ||
                errText.contains('unauthenticated') ||
                errText.contains('locked by payroll') ||
                errText.contains('already clocked out');
            if (isAuthOrPerm) rethrow;
            debugPrint('ℹ️ [OfflineSync] Cloud Function clockOut fallback: $funcErr');
          }
          if (!usedCloudFunction) {
            await _staffService.clockOut(
              clockOutDocId,
              notes: _optionalStr(payload['notes']),
              overrideClockOutTime: clockOutPunch,
            );
          }
        } catch (e) {
          if (e.toString().toLowerCase().contains('already clocked out')) {
            debugPrint('ℹ️ [OfflineSync] Staff $clockOutDocId was already clocked out, treating as synced.');
          } else {
            rethrow;
          }
        }
        await _markAttendanceSynced(
          clockOutDocId,
          operationId: operationId,
        );
        return;
      default:
        throw UnsupportedError('Unsupported offline attendance operation: $type');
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
    // Only treat an operation as already applied when server/sync replay recorded it in
    // offlineSyncedOperationIds — never skip solely on optimistic offlineClientOperationIds.
    final syncedOps = data['offlineSyncedOperationIds'];
    final allOps = <String>{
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

  /// Extracts and validates offline device timestamps, clamping them if the clock has been tampered with to show a future time or excessive past drift.
  DateTime _dateTamperProof(dynamic value) {
    final clientTime = _date(value);
    // [FIX] Use Qatar timezone as the server reference for tamper detection —
    // prevents the +3h UTC offset from creating a false-positive tamper alarm.
    final serverTime = TimeUtils.nowQatar();
    // 1. Future time drift: Allow up to 5 minutes of client clock drift, clamp to server sync time if set in future
    if (clientTime.isAfter(serverTime.add(const Duration(minutes: 5)))) {
      debugPrint(
          '⚠️ [OfflineSync-Security] Future client timestamp detected: $clientTime. Clamping to server sync time: $serverTime.');
      return serverTime;
    }
    // 2. Excessive past time drift (BE-05): Clamp to 72 hours (3 days) cutoff to prevent stale replay,
    // while allowing full weekend offline operations to preserve their authentic calendar date.
    if (serverTime.difference(clientTime) > const Duration(hours: 72)) {
      debugPrint(
          '⚠️ [OfflineSync-Security] Excessive past client timestamp (>72h): $clientTime. Clamping to 72h cutoff.');
      return serverTime.subtract(const Duration(hours: 72));
    }

    // 3. Qatar calendar boundary check (SEC-06):
    // Replayed timestamp must align with valid recent calendar days (today, yesterday, or 2 days ago in Qatar time).
    final serverDateOnly = DateTime(serverTime.year, serverTime.month, serverTime.day);
    final clientDateOnly = DateTime(clientTime.year, clientTime.month, clientTime.day);
    if (serverDateOnly.difference(clientDateOnly).inDays > 3) {
      debugPrint(
          '⚠️ [OfflineSync-Security] Replayed timestamp crosses excessive calendar days. Clamping to 72h.');
      return serverTime.subtract(const Duration(hours: 72));
    }

    return clientTime;
  }

  /// Archive failed queue items older than 14 days to keep queue collection lean (resolves BE-06).
  Future<void> _archiveStaleFailedOperations() async {
    try {
      final cutoff = TimeUtils.nowQatar().subtract(const Duration(days: 14));
      final cutoffTs = Timestamp.fromDate(cutoff);
      final staleSnap = await _db
          .collection(OfflineAttendanceQueue.collection)
          .where('status', isEqualTo: OfflineAttendanceQueue.failed)
          .where('failedAt', isLessThan: cutoffTs)
          .limit(25)
          .get();

      for (final doc in staleSnap.docs) {
        await _db.collection('offline_queue_archive').doc(doc.id).set({
          ...doc.data(),
          'archivedAt': FieldValue.serverTimestamp(),
        });
        await doc.reference.delete();
      }
    } catch (e) {
      debugPrint('⚠️ Stale offline queue archive sweep failed: $e');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    super.dispose();
  }
}

enum _ReplayOutcome { synced, retryPending, terminalFailed }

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

DateTime _date(dynamic value) => _dateOrNull(value) ?? TimeUtils.nowQatar();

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
