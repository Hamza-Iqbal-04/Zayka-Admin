import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Screens/core/ConnectionUtils.dart';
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
          final da =
              (a.data()['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
          final db =
              (b.data()['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
          return da.compareTo(db);
        });

      for (final doc in docs) {
        final data = doc.data();
        final opBranches =
            OfflineAttendanceQueue.normalizeBranchIds(data['branchIds'] ?? []);
        if (opBranches.isNotEmpty &&
            !opBranches.any(allowedBranches.contains)) {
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
      _lastRunAt = DateTime.now();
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
    final now = Timestamp.fromDate(DateTime.now());

    try {
      await ref.update({
        'status': OfflineAttendanceQueue.processing,
        'attempts': nextAttempt,
        'processingAt': now,
        'processingBy': performedBy,
        'updatedAt': now,
        'lastError': null,
      });

      await _applyOperation(
        data['type']?.toString() ?? '',
        _map(data['payload']),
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
          await _markAttendanceSynced(_str(payload['attendanceDocId']));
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
        await _markAttendanceSynced(_str(payload['attendanceDocId']));
        return;
      case 'attendance.clock_out':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['attendanceDocId']),
          operationId,
        )) {
          await _markAttendanceSynced(_str(payload['attendanceDocId']));
          return;
        }
        await StaffService().clockOut(
          _str(payload['attendanceDocId']),
          notes: _optionalStr(payload['notes']),
          overrideClockOutTime: _dateTamperProof(payload['clockOutAt']),
        );
        await _markAttendanceSynced(_str(payload['attendanceDocId']));
        return;
      case 'attendance.mark_absent':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['attendanceDocId']),
          operationId,
        )) {
          await _markAttendanceSynced(_str(payload['attendanceDocId']));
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
        await _markAttendanceSynced(_str(payload['attendanceDocId']));
        return;
      case 'attendance.approve_unscheduled':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['docId']),
          operationId,
        )) {
          await _markAttendanceSynced(_str(payload['docId']));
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
        await _markAttendanceSynced(_str(payload['docId']));
        return;
      case 'attendance.reject_unscheduled':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['docId']),
          operationId,
        )) {
          await _markAttendanceSynced(_str(payload['docId']));
          return;
        }
        await StaffService().rejectUnscheduledArrival(
          _str(payload['docId']),
          _str(payload['rejectedBy']),
        );
        await _markAttendanceSynced(_str(payload['docId']));
        return;
      case 'attendance.regularize':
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
        await _markAttendanceSynced(_str(payload['docId']));
        return;
      case 'attendance.approve_record':
        if (await _attendanceDocAlreadyHasOperation(
          _str(payload['docId']),
          operationId,
        )) {
          await _markAttendanceSynced(_str(payload['docId']));
          return;
        }
        await StaffService().approveAttendanceRecord(
          _str(payload['docId']),
          approvedBy: _optionalStr(payload['approvedBy']),
        );
        await _markAttendanceSynced(_str(payload['docId']));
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
    final ops = snap.data()?['offlineClientOperationIds'];
    return ops is Iterable &&
        ops.map((e) => e.toString()).contains(operationId);
  }

  Future<void> _markAttendanceSynced(String docId) async {
    if (docId.isEmpty) return;
    await _db.collection('attendance').doc(docId).set({
      'offlineSyncStatus': 'synced',
      'offlineSyncedAt': FieldValue.serverTimestamp(),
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
    final serverTime = DateTime.now();
    // Allow up to 5 minutes of client clock drift (latency/transit delay), clamp to server sync time if set in future
    if (clientTime.isAfter(serverTime.add(const Duration(minutes: 5)))) {
      debugPrint('⚠️ [OfflineSync-Security] Tampered client timestamp detected: $clientTime. Clamping to server sync time: $serverTime.');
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
  if (value is String) return DateTime.tryParse(value);
  return null;
}
