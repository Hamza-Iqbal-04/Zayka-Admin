import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../Widgets/TimeUtils.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../core/branch_query_snapshot_helper.dart';
import '../firestore_index_logger.dart';
import 'hr_safety.dart';
import 'offline_attendance_queue.dart';

/// Centralized service for all Staff Management operations.
/// Handles staff CRUD, shift scheduling, attendance tracking, and metrics.
class StaffService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  static String displayError(dynamic error) {
    final raw = error?.toString().trim() ?? 'Unknown error';
    const prefix = 'Exception: ';
    final message =
        raw.startsWith(prefix) ? raw.substring(prefix.length).trim() : raw;
    final normalized = message.toLowerCase();

    if (normalized.contains('already has a completed attendance record')) {
      return 'This staff member already clocked out for this attendance date. To change the time or status, open Attendance and regularize the existing record.';
    }
    if (normalized.contains('already clocked in')) {
      return 'This staff member is already clocked in.';
    }
    if (normalized.contains('open attendance session')) {
      return '$message Please clock out or force-close the old session before starting another one.';
    }
    if (normalized.contains('not scheduled to work today')) {
      return 'This staff member is not scheduled today. Enable Allow Unscheduled Clock-Ins in Attendance Settings, or assign a shift first.';
    }
    if (normalized.contains('attendance is not available') ||
        normalized.contains('attendance_feature_disabled') ||
        normalized.contains('feature configuration')) {
      return 'Attendance is not available right now. Please enable Attendance for this tier or refresh after setup is complete.';
    }
    if (normalized.contains('locked by payroll') ||
        normalized.contains('payroll-locked')) {
      return 'This attendance record is locked because payroll has already been prepared. Use a manager correction instead of editing it directly.';
    }
    if (normalized.contains('attendance record must be assigned to a branch') ||
        normalized.contains('no branch')) {
      return 'No branch is assigned for this attendance action.';
    }
    if (normalized.contains('permission-denied') ||
        normalized.contains('missing or insufficient permissions')) {
      return 'Permission denied. Please contact your administrator.';
    }
    if (normalized.contains('failed-precondition') ||
        normalized.contains('requires an index') ||
        normalized.contains('index')) {
      return 'Attendance lookup is not ready yet. Please deploy the required Firestore index and try again.';
    }
    if (normalized.contains('unavailable') ||
        normalized.contains('deadline-exceeded') ||
        normalized.contains('network') ||
        normalized.contains('timeout')) {
      return 'Network issue while updating attendance. Please check the connection and try again.';
    }

    return message;
  }

  Stream<T> _shareStream<T>(Stream<T> stream) {
    return stream.isBroadcast ? stream : stream.asBroadcastStream();
  }

  void _assertAttendanceNotPayrollLocked(
    Map<String, dynamic> data, {
    required String action,
  }) {
    if (!HrSafety.isPayrollLocked(data)) return;
    throw Exception(
      'This attendance record is locked by payroll. Create a manager correction before you $action.',
    );
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> _branchSnapshotStream({
    required Query<Map<String, dynamic>> baseQuery,
    required List<String> branchIds,
    String? selectedBranchId,
    String field = 'branchIds',
    BranchDocFilter? filter,
    BranchDocComparator? sort,
    String operation = 'StaffService.branchSnapshotStream',
  }) {
    final scoped = _scopeBranchIds(
      selectedBranchId: selectedBranchId,
      branchIds: branchIds,
    );
    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: baseQuery,
      branchIds: scoped,
      isSuperAdmin: scoped.isEmpty,
      field: field,
      filter: filter,
      sort: sort,
      operation: operation,
    );
  }

  bool _isDevAdminData(Map<String, dynamic> data) {
    final role = (data['role'] ?? '')
        .toString()
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-]+'), '_');
    return role == 'dev_admin' || role == 'devadmin';
  }

  Stream<T> _withFirestoreIndexLogging<T>(
    Stream<T> stream,
    String operation,
  ) {
    return stream.handleError(
      (Object error, StackTrace stackTrace) {
        FirestoreIndexLogger.logIfMissingIndex(
          error,
          operation: operation,
          stackTrace: stackTrace,
        );
      },
      test: FirestoreIndexLogger.isMissingIndexError,
    );
  }

  Future<QuerySnapshot<Map<String, dynamic>>> _getQueryWithIndexLogging(
    Query<Map<String, dynamic>> query,
    String operation,
  ) async {
    try {
      return await query.get();
    } on FirebaseException catch (e, stackTrace) {
      FirestoreIndexLogger.logIfMissingIndex(
        e,
        operation: operation,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // STAFF CRUD
  // ---------------------------------------------------------------------------

  /// Stream all staff filtered by branch IDs.
  Stream<QuerySnapshot> getStaffStream({
    required List<String> branchIds,
    String? selectedBranchId,
  }) {
    final filterBranchIds = _scopeBranchIds(
      selectedBranchId: selectedBranchId,
      branchIds: branchIds,
    );
    final query = _db.collection('staff').orderBy('name').limit(500);
    return _shareStream(BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      filter: (doc) => !_isDevAdminData(doc.data()),
      sort: _sortByName,
      operation: 'StaffService.getStaffStream',
    ));
  }

  Future<void> addStaff(Map<String, dynamic> data, String createdBy) async {
    final email = (data['email'] as String).trim().toLowerCase();
    if (_isDevAdminData(data)) {
      throw Exception(
          'Developer administrator accounts must be created outside the app.');
    }
    final String staffType = data['role'] == 'driver' ? 'driver' : 'staff';
    var branchIds = _normalizeBranchIds(
        (data['branchIds'] as List? ?? []).map((id) => id.toString()));
    if (staffType == 'driver' && branchIds.length > 1) {
      branchIds = [branchIds.first];
    }
    if (branchIds.isEmpty) {
      throw Exception('Staff member must be assigned to at least one branch.');
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineAttendanceQueue.queueOperation(
        type: 'staff.add',
        branchIds: branchIds,
        createdBy: createdBy,
        description: 'Add staff $email',
        idempotencyKey: 'staff_add_${_safeDocIdSegment(email)}',
        payload: {
          'data': data,
          'createdBy': createdBy,
        },
      );
      return;
    }
    final docRef = _db.collection('staff').doc(_safeDocIdSegment(email));
    final existing = await docRef.get();

    if (existing.exists) {
      throw Exception('Staff member with email "$email" already exists.');
    }

    final hasSalary = data.containsKey('salary');
    final salary = hasSalary ? _doubleFromValue(data['salary']) : 0.0;

    final Map<String, dynamic> staffData = {
      'name': data['name'],
      'email': email,
      'phone': data['phone'] ?? '',
      'role': data['role'],
      'qid': data['qid'] ?? '',
      'passportNumber': data['passportNumber'] ?? '',
      if (hasSalary) 'salary': salary,
      'roleFields': data['roleFields'] ?? {},
      'isActive': true,
      'branchIds': branchIds,
      'permissions': data['permissions'] ?? {},
      'createdAt': FieldValue.serverTimestamp(),
      'joiningDate': data['joiningDate'] ?? FieldValue.serverTimestamp(),
      'createdBy': createdBy,
      'lastUpdated': FieldValue.serverTimestamp(),
      'staffType': staffType,
    };

    if (staffType == 'driver') {
      staffData.addAll({
        'assignedOrderId': '',
        'currentLocation': const GeoPoint(0, 0),
        'fcmToken': '',
        'isAvailable': true,
        'profileImageUrl': '',
        'rating': 0.0,
        'ratingCount': 0,
        'status': 'online',
        'totalDeliveries': 0,
        'totalRatings': 0,
        'vehicle': {
          'type': (data['roleFields'] as Map?)?['vehicleType'] ?? 'car',
          'number': (data['roleFields'] as Map?)?['vehiclePlateNumber'] ?? '',
        },
      });
    }

    final batch = _db.batch();
    batch.set(docRef, staffData);
    if (hasSalary) {
      batch.set(
        _db.collection('staff_compensation_history').doc(),
        _buildCompensationHistory(
          staffId: email,
          staffEmail: email,
          staffName: data['name']?.toString() ?? email,
          salary: salary,
          branchIds: branchIds,
          changedBy: createdBy,
          reason: 'staff_created',
        ),
      );
    }
    await batch.commit();
  }

  Future<void> updateStaff(
      String staffId, Map<String, dynamic> data, String updatedBy) async {
    if (_isDevAdminData(data)) {
      throw Exception(
          'Developer administrator accounts cannot be edited here.');
    }
    final String staffType = data['role'] == 'driver' ? 'driver' : 'staff';
    var branchIds = _normalizeBranchIds(
        (data['branchIds'] as List? ?? []).map((id) => id.toString()));
    if (staffType == 'driver' && branchIds.length > 1) {
      branchIds = [branchIds.first];
    }
    if (branchIds.isEmpty) {
      throw Exception('Staff member must be assigned to at least one branch.');
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineAttendanceQueue.queueOperation(
        type: 'staff.update',
        branchIds: branchIds,
        createdBy: updatedBy,
        description: 'Update staff $staffId',
        idempotencyKey: 'staff_update_${_safeDocIdSegment(staffId)}',
        payload: {
          'staffId': staffId,
          'data': data,
          'updatedBy': updatedBy,
        },
      );
      return;
    }

    final docRef = _db.collection('staff').doc(staffId);
    final existing = await docRef.get();
    final existingData = existing.data() ?? {};
    if (_isDevAdminData(existingData)) {
      throw Exception(
          'Developer administrator accounts cannot be edited here.');
    }
    final previousSalary = _doubleFromValue(existingData['salary']);
    final hasSalary = data.containsKey('salary');
    final salary =
        hasSalary ? _doubleFromValue(data['salary']) : previousSalary;

    final Map<String, dynamic> updateData = {
      'name': data['name'],
      'phone': data['phone'] ?? '',
      'role': data['role'],
      'qid': data['qid'] ?? '',
      'passportNumber': data['passportNumber'] ?? '',
      if (hasSalary) 'salary': salary,
      'roleFields': data['roleFields'] ?? {},
      'isActive': data['isActive'],
      'branchIds': branchIds,
      'permissions': data['permissions'] ?? {},
      if (data.containsKey('joiningDate')) 'joiningDate': data['joiningDate'],
      'lastUpdated': FieldValue.serverTimestamp(),
      'lastUpdatedBy': updatedBy,
      'staffType': staffType,
    };

    if (staffType == 'driver') {
      updateData['vehicle'] = {
        'type': (data['roleFields'] as Map?)?['vehicleType'] ?? 'car',
        'number': (data['roleFields'] as Map?)?['vehiclePlateNumber'] ?? '',
      };
    }

    final batch = _db.batch();
    batch.update(docRef, updateData);
    if (hasSalary && (salary - previousSalary).abs() >= 0.01) {
      batch.set(
        _db.collection('staff_compensation_history').doc(),
        _buildCompensationHistory(
          staffId: staffId,
          staffEmail: existingData['email']?.toString() ?? staffId,
          staffName: data['name']?.toString() ??
              existingData['name']?.toString() ??
              staffId,
          salary: salary,
          previousSalary: previousSalary,
          branchIds: branchIds,
          changedBy: updatedBy,
          reason: 'salary_updated',
        ),
      );
    }
    await batch.commit();
  }

  /// Deactivate a staff member (soft delete).
  Future<void> deactivateStaff(String staffId, String updatedBy) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineAttendanceQueue.queueOperation(
        type: 'staff.deactivate',
        createdBy: updatedBy,
        description: 'Deactivate staff $staffId',
        idempotencyKey: 'staff_deactivate_${_safeDocIdSegment(staffId)}',
        payload: {
          'staffId': staffId,
          'updatedBy': updatedBy,
        },
      );
      return;
    }
    final docRef = _db.collection('staff').doc(staffId);
    final existing = await docRef.get();
    if (existing.exists && _isDevAdminData(existing.data() ?? {})) {
      throw Exception(
          'Developer administrator accounts cannot be deactivated here.');
    }
    await docRef.update({
      'isActive': false,
      'lastUpdated': FieldValue.serverTimestamp(),
      'lastUpdatedBy': updatedBy,
    });
  }

  /// Hard-delete a staff member. Use with caution.
  Future<void> deleteStaff(String staffId) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineAttendanceQueue.queueOperation(
        type: 'staff.delete',
        description: 'Delete staff $staffId',
        idempotencyKey: 'staff_delete_${_safeDocIdSegment(staffId)}',
        payload: {'staffId': staffId},
      );
      return;
    }
    final docRef = _db.collection('staff').doc(staffId);
    final existing = await docRef.get();
    if (existing.exists && _isDevAdminData(existing.data() ?? {})) {
      throw Exception(
          'Developer administrator accounts cannot be deleted here.');
    }

    final attendanceSnap = await _db
        .collection('attendance')
        .where('staffId', isEqualTo: staffId)
        .limit(1)
        .get();
    final leaveSnap = await _db
        .collection('leave_requests')
        .where('staffId', isEqualTo: staffId)
        .limit(1)
        .get();

    if (attendanceSnap.docs.isNotEmpty || leaveSnap.docs.isNotEmpty) {
      throw Exception(
          'This staff member has historical payroll, leave, or attendance records and cannot be hard-deleted. '
          'Please deactivate (soft-delete) their account instead to preserve financial audit history.');
    }

    await docRef.delete();
  }

  // ---------------------------------------------------------------------------
  // SHIFT SCHEDULING
  // ---------------------------------------------------------------------------

  /// Stream shifts filtered by branch. Returns all 7-day schedules.
  Stream<QuerySnapshot> getShiftsStream(
      {String? selectedBranchId, List<String>? branchIds}) {
    final query =
        _db.collection('shifts').orderBy('staffName').orderBy('dayOfWeek');
    return _shareStream(_branchSnapshotStream(
      baseQuery: query,
      branchIds: branchIds ?? const [],
      selectedBranchId: selectedBranchId,
      sort: _sortShiftDocs,
      operation: 'StaffService.getShiftsStream',
    ));
  }

  /// Get shifts for a specific staff member.
  Stream<QuerySnapshot> getShiftsForStaff(String staffId) {
    return _shareStream(_db
        .collection('shifts')
        .where('staffId', isEqualTo: staffId)
        .orderBy('dayOfWeek')
        .snapshots());
  }

  /// Add a shift.
  Future<void> addShift({
    required String staffId,
    required String staffEmail,
    required String staffName,
    required List<String> branchIds,
    required int dayOfWeek,
    required String startTime,
    required String endTime,
    required String shiftType,
    required bool isOff,
    required String createdBy,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'manage shifts');
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) {
      throw Exception('Shift must be assigned to at least one branch.');
    }
    _validateShiftInputs(
      dayOfWeek: dayOfWeek,
      startTime: startTime,
      endTime: endTime,
      isOff: isOff,
    );
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineAttendanceQueue.queueOperation(
        type: 'shift.add',
        branchIds: normalizedBranchIds,
        createdBy: createdBy,
        description: 'Add shift for $staffName',
        idempotencyKey:
            'shift_add_${_safeDocIdSegment(staffId)}_$dayOfWeek',
        payload: {
          'staffId': staffId,
          'staffEmail': staffEmail,
          'staffName': staffName,
          'branchIds': normalizedBranchIds,
          'dayOfWeek': dayOfWeek,
          'startTime': startTime,
          'endTime': endTime,
          'shiftType': shiftType,
          'isOff': isOff,
          'createdBy': createdBy,
        },
      );
      return;
    }

    // Check for existing shift on same day for same staff
    final existing = await _db
        .collection('shifts')
        .where('staffId', isEqualTo: staffId)
        .where('dayOfWeek', isEqualTo: dayOfWeek)
        .get();

    if (existing.docs.isNotEmpty) {
      // Update existing instead of creating duplicate
      await existing.docs.first.reference.update({
        'startTime': startTime,
        'endTime': endTime,
        'shiftType': shiftType,
        'isOff': isOff,
        'branchIds': normalizedBranchIds,
        'lastUpdated': FieldValue.serverTimestamp(),
      });
      await syncShiftToTodayAttendance(
        staffId: staffId,
        dayOfWeek: dayOfWeek,
        newStart: startTime,
        newEnd: endTime,
        branchIds: normalizedBranchIds,
        updatedBy: createdBy,
      );
      return;
    }

    await _db.collection('shifts').add({
      'staffId': staffId,
      'staffEmail': staffEmail,
      'staffName': staffName,
      'branchIds': normalizedBranchIds,
      'dayOfWeek': dayOfWeek,
      'startTime': startTime,
      'endTime': endTime,
      'shiftType': shiftType,
      'isOff': isOff,
      'createdAt': FieldValue.serverTimestamp(),
      'createdBy': createdBy,
    });

    await syncShiftToTodayAttendance(
      staffId: staffId,
      dayOfWeek: dayOfWeek,
      newStart: startTime,
      newEnd: endTime,
      branchIds: normalizedBranchIds,
      updatedBy: createdBy,
    );
  }

  /// Delete a shift.
  Future<void> deleteShift(String shiftId) async {
    await _assertAttendanceFeatureEnabled(action: 'delete shifts');
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineAttendanceQueue.queueOperation(
        type: 'shift.delete',
        description: 'Delete shift $shiftId',
        idempotencyKey: 'shift_delete_$shiftId',
        payload: {'shiftId': shiftId},
      );
      return;
    }
    await _db.collection('shifts').doc(shiftId).delete();
  }

  /// Update a shift.
  Future<void> updateShift(String shiftId, Map<String, dynamic> data) async {
    await _assertAttendanceFeatureEnabled(action: 'update shifts');
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineAttendanceQueue.queueOperation(
        type: 'shift.update',
        branchIds: data['branchIds'] is List ? data['branchIds'] as List : [],
        description: 'Update shift $shiftId',
        idempotencyKey: 'shift_update_$shiftId',
        payload: {
          'shiftId': shiftId,
          'data': data,
        },
      );
      return;
    }
    final doc = await _db.collection('shifts').doc(shiftId).get();
    if (!doc.exists) return;

    final oldData = doc.data()!;
    final startTime = (data['startTime'] as String?) ??
        (oldData['startTime'] as String?) ??
        '';
    final endTime =
        (data['endTime'] as String?) ?? (oldData['endTime'] as String?) ?? '';
    final dayOfWeek =
        (data['dayOfWeek'] as int?) ?? (oldData['dayOfWeek'] as int?) ?? 1;
    final isOff =
        (data['isOff'] as bool?) ?? (oldData['isOff'] as bool?) ?? false;
    final normalizedBranchIds = _normalizeBranchIds(
      ((data['branchIds'] ?? oldData['branchIds']) as List? ?? [])
          .map((id) => id.toString()),
    );
    if (normalizedBranchIds.isEmpty) {
      throw Exception('Shift must be assigned to at least one branch.');
    }
    _validateShiftInputs(
      dayOfWeek: dayOfWeek,
      startTime: startTime,
      endTime: endTime,
      isOff: isOff,
    );

    await _db.collection('shifts').doc(shiftId).update({
      ...data,
      'branchIds': normalizedBranchIds,
      'lastUpdated': FieldValue.serverTimestamp(),
    });

    final staffId = oldData['staffId'] as String;

    await syncShiftToTodayAttendance(
      staffId: staffId,
      dayOfWeek: dayOfWeek,
      newStart: startTime,
      newEnd: endTime,
      branchIds: normalizedBranchIds,
      updatedBy: 'system_auto_sync',
    );
  }

  Future<void> syncShiftToTodayAttendance({
    required String staffId,
    required int dayOfWeek,
    required String newStart,
    required String newEnd,
    required String updatedBy,
    List<String>? branchIds,
  }) async {
    final todayDow = TimeUtils.nowQatar().weekday;
    if (dayOfWeek != todayDow) return; // Only sync if the shift is for today

    final todayStr = _todayString();
    final snap = await _db
        .collection('attendance')
        .where('staffId', isEqualTo: staffId)
        .where('date', isEqualTo: todayStr)
        .limit(1)
        .get();

    if (snap.docs.isNotEmpty) {
      final docId = snap.docs.first.id;
      final data = snap.docs.first.data();

      final oldStart = data['scheduledStart'] as String? ?? '';
      final oldEnd = data['scheduledEnd'] as String? ?? '';
      final normalizedBranchIds = _normalizeBranchIds(branchIds ?? const []);
      final oldBranchIds = _normalizeBranchIds(
          (data['branchIds'] as List? ?? []).map((id) => id.toString()));
      final scheduleUnchanged = oldStart == newStart && oldEnd == newEnd;
      final branchesUnchanged = normalizedBranchIds.isEmpty ||
          (oldBranchIds.length == normalizedBranchIds.length &&
              oldBranchIds.every(normalizedBranchIds.contains));
      if (scheduleUnchanged && branchesUnchanged) return;

      if (HrSafety.isPayrollLocked(data)) {
        debugPrint(
            '⚠️ Skipping schedule sync for $staffId: attendance is payroll locked');
        return;
      }

      // [H-5 FIX] Use a direct field update instead of regularizeRecord() so
      // schedule-auto-syncs do NOT create immutable audit-trail entries that
      // would appear as manager corrections in payroll reports.
      try {
        final directUpdates = <String, dynamic>{
          'lastUpdated': FieldValue.serverTimestamp(),
          'scheduleAutoSyncedAt': FieldValue.serverTimestamp(),
          'scheduleAutoSyncedBy': updatedBy,
        };
        if (!scheduleUnchanged) {
          directUpdates['scheduledStart'] = newStart;
          directUpdates['scheduledEnd'] = newEnd;
        }
        if (normalizedBranchIds.isNotEmpty) {
          directUpdates['branchIds'] = normalizedBranchIds;
        }
        await _db.collection('attendance').doc(docId).update(directUpdates);
        debugPrint(
            '✅ Synced schedule update to today attendance record for $staffId');
      } catch (e) {
        debugPrint('⚠️ Failed to sync schedule to attendance: $e');
      }
    }
  }

  /// Returns ALL shift docs for the given [branchId] (or all if null).
  /// Caller must filter to the days in range — done client-side because
  /// Firestore `whereIn` on `dayOfWeek` is limited to 30 values max and
  /// day-of-week values 1-7 are well within that limit.
  Future<List<Map<String, dynamic>>> getShiftsForBranch({
    String? branchId,
  }) async {
    Query q = _db.collection('shifts');
    if (branchId != null && branchId.isNotEmpty) {
      q = q.where('branchIds', arrayContains: branchId);
    }
    final snap = await q.get();
    return snap.docs
        .map((d) => {
              ...(d.data() as Map<String, dynamic>),
              '_shiftDocId': d.id,
            })
        .toList();
  }

  // ---------------------------------------------------------------------------
  // ATTENDANCE CONFIG
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> getAttendanceConfig() async {
    final doc = await _db.collection('attendance_config').doc('default').get();
    if (!doc.exists) {
      return {
        'grace_period_minutes': 10,
        'early_arrival_minutes': 15,
        'overtime_trigger_minutes': 10,
        'auto_absent_after_minutes': 30,
        'very_late_threshold_minutes': 60,
        'allow_unscheduled': true,
      };
    }
    return doc.data()!;
  }

  // ---------------------------------------------------------------------------
  // CLOCK-IN — full status decision tree
  // ---------------------------------------------------------------------------

  /// Clock in a staff member with full shift-based status computation.
  ///
  /// Status outcomes:
  ///   `early`           — clocked in before (shiftStart - earlyArrivalWindow)
  ///   `present`         — clocked in within grace period
  ///   `late`            — clocked in after grace period
  ///   `very_late`       — clocked in past the very-late threshold
  ///   `unscheduled_present` — no shift found and allowUnscheduled = true
  ///
  /// Throws if already clocked in, or if not scheduled and allowUnscheduled=false.
  Future<void> clockIn({
    required String staffId,
    required String staffEmail,
    required String staffName,
    required List<String> branchIds,
    String? scheduledStart,
    String? scheduledEnd,
    String? shiftId,
    DateTime? overrideClockInTime,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'clock in');
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) {
      throw Exception('Attendance record must be assigned to a branch.');
    }
    // [BUG-9 FIX] _getNetworkTimeQatar now returns a _NetworkTimeResult that
    // includes a flag indicating whether the NTP call failed and we fell back
    // to the device clock. We store this on the attendance doc so managers can
    // filter records that may have been written with a tampered device clock.
    final ntpResult = overrideClockInTime != null
        ? _NetworkTimeResult(overrideClockInTime, isDeviceFallback: false)
        : await _getNetworkTimeQatar();
    final now = ntpResult.time;
    final clockInIsDeviceFallback = ntpResult.isDeviceFallback;

    if (!await ConnectionUtils.hasInternetConnection()) {
      await _clockInOffline(
        staffId: staffId,
        staffEmail: staffEmail,
        staffName: staffName,
        branchIds: normalizedBranchIds,
        scheduledStart: scheduledStart,
        scheduledEnd: scheduledEnd,
        shiftId: shiftId,
        clockInAt: now,
      );
      return;
    }

    // Guard: any previous open session must be closed before a new clock-in.
    final openSessions = await _getQueryWithIndexLogging(
      _db
          .collection('attendance')
          .where('staffId', isEqualTo: staffId)
          .where('clockOut', isNull: true),
      'StaffService.clockIn.openSessions',
    );
    final activeOpenSessions = openSessions.docs.where((d) {
      final data = d.data();
      final status = data['status'] as String? ?? '';
      return data['clockIn'] != null &&
          status != 'absent' &&
          status != 'rejected';
    }).toList();
    if (activeOpenSessions.isNotEmpty) {
      final openDoc = activeOpenSessions.first;
      final openDate = openDoc.data()['date'] as String? ?? 'a prior date';
      if (openDate == _dateString(now)) {
        throw Exception('$staffName is already clocked in.');
      }
      // Resolve stale session from prior date inline instead of throwing and blocking the employee
      await _autoClockOutStaleSessionInline(staleDoc: openDoc, now: now);
    }

    // Fetch config
    final cfg = await getAttendanceConfig();
    final gracePeriod = _configInt(
      cfg,
      'grace_period_minutes',
      10,
      min: 0,
      max: 240,
    );
    final earlyWindow = _configInt(
      cfg,
      'early_arrival_minutes',
      15,
      min: 0,
      max: 240,
    );
    final veryLateThreshold = _configInt(
      cfg,
      'very_late_threshold_minutes',
      60,
      min: gracePeriod,
      max: 1440,
    );
    final allowUnscheduled = cfg['allow_unscheduled'] as bool? ?? true;

    final schedule = await _resolveClockInSchedule(
      staffId: staffId,
      branchIds: normalizedBranchIds,
      clockInAt: now,
      scheduledStart: scheduledStart,
      scheduledEnd: scheduledEnd,
      shiftId: shiftId,
      earlyWindowMinutes: earlyWindow,
      maxLateMinutes: veryLateThreshold,
    );
    final attendanceDate = schedule.attendanceDate;

    final targetDocId = _attendanceDocId(staffId, attendanceDate);
    final targetRef = _db.collection('attendance').doc(targetDocId);

    await _db.runTransaction((transaction) async {
      final existingDoc = await transaction.get(targetRef);
      if (existingDoc.exists) {
        final existingData = existingDoc.data() ?? {};
        final status = existingData['status'] as String? ?? '';
        final hasClockIn = existingData['clockIn'] != null;
        final hasClockOut = existingData['clockOut'] != null;
        _assertAttendanceNotPayrollLocked(
          existingData,
          action: 'clock in again for that date',
        );

        if (hasClockIn && hasClockOut && status != 'rejected') {
          throw Exception(
              '$staffName already has a completed attendance record for $attendanceDate. Please regularize that record instead of creating another one.');
        }
        if (hasClockIn &&
            !hasClockOut &&
            status != 'absent' &&
            status != 'rejected') {
          throw Exception('$staffName is already clocked in.');
        }
      }

      final Map<String, dynamic> attendanceData;

      if (!schedule.hasSchedule) {
        if (!allowUnscheduled) {
          throw Exception(
              '$staffName is not scheduled to work today. Clock-in blocked by policy.');
        }
        attendanceData = {
          'staffId': staffId,
          'staffEmail': staffEmail,
          'staffName': staffName,
          'branchIds': normalizedBranchIds,
          'date': attendanceDate,
          'clockIn': overrideClockInTime != null
              ? Timestamp.fromDate(overrideClockInTime)
              : FieldValue.serverTimestamp(),
          'clockOut': null,
          'status': 'unscheduled_present',
          'lateMinutes': 0,
          'earlyLeaveMinutes': 0,
          'overtimeMinutes': 0,
          'totalHoursWorked': 0.0,
          'scheduledStart': '',
          'scheduledEnd': '',
          'shiftId': null,
          'isApproved': false,
          'approvedBy': null,
          'note': '',
          'isAutoAbsent': false,
          // [BUG-9 FIX] Flag records where device clock was used as fallback.
          if (clockInIsDeviceFallback) 'clockInSourceIsDeviceFallback': true,
        };
      } else {
        final shiftStart = schedule.shiftStart;
        if (shiftStart == null) {
          throw Exception(
              'Shift start time is invalid for $staffName. Please fix the schedule before clock-in.');
        }
        if ((schedule.scheduledEnd ?? '').isNotEmpty &&
            !_isValidClockTime(schedule.scheduledEnd)) {
          throw Exception(
              'Shift end time is invalid for $staffName. Please fix the schedule before clock-in.');
        }

        final diffMinutes = now.difference(shiftStart).inMinutes;
        String status;
        int lateMinutes = 0;

        if (diffMinutes < -earlyWindow) {
          status = 'early';
        } else if (diffMinutes <= gracePeriod) {
          status = 'present';
        } else if (diffMinutes <= veryLateThreshold) {
          status = 'late';
          lateMinutes = diffMinutes - gracePeriod;
        } else {
          status = 'very_late';
          lateMinutes = diffMinutes - gracePeriod;
        }

        attendanceData = {
          'staffId': staffId,
          'staffEmail': staffEmail,
          'staffName': staffName,
          'branchIds': normalizedBranchIds,
          'date': attendanceDate,
          'clockIn': overrideClockInTime != null
              ? Timestamp.fromDate(overrideClockInTime)
              : FieldValue.serverTimestamp(),
          'clockOut': null,
          'status': status,
          'lateMinutes': lateMinutes,
          'earlyLeaveMinutes': 0,
          'overtimeMinutes': 0,
          'totalHoursWorked': 0.0,
          'scheduledStart': schedule.scheduledStart,
          'scheduledEnd': schedule.scheduledEnd ?? '',
          'shiftId': schedule.shiftId,
          'isApproved': true,
          'approvedBy': null,
          'note': '',
          'isAutoAbsent': false,
          // [BUG-9 FIX] Flag records where device clock was used as fallback.
          if (clockInIsDeviceFallback) 'clockInSourceIsDeviceFallback': true,
        };
      }

      final isAbsent = existingDoc.exists &&
          existingDoc.data()?['status'] == 'absent' &&
          existingDoc.data()?['clockIn'] == null;

      if (isAbsent) {
        transaction.update(targetRef, {
          ...attendanceData,
          'lastUpdated': FieldValue.serverTimestamp(),
        });
      } else {
        attendanceData['createdAt'] = overrideClockInTime != null
            ? Timestamp.fromDate(overrideClockInTime)
            : FieldValue.serverTimestamp();
        transaction.set(targetRef, attendanceData);
      }
    });
  }

  Future<void> _clockInOffline({
    required String staffId,
    required String staffEmail,
    required String staffName,
    required List<String> branchIds,
    String? scheduledStart,
    String? scheduledEnd,
    String? shiftId,
    required DateTime clockInAt,
  }) async {
    final cfg = await _getAttendanceConfigCached();
    final gracePeriod = _configInt(
      cfg,
      'grace_period_minutes',
      10,
      min: 0,
      max: 240,
    );
    final earlyWindow = _configInt(
      cfg,
      'early_arrival_minutes',
      15,
      min: 0,
      max: 240,
    );
    final veryLateThreshold = _configInt(
      cfg,
      'very_late_threshold_minutes',
      60,
      min: gracePeriod,
      max: 1440,
    );
    final allowUnscheduled = cfg['allow_unscheduled'] as bool? ?? true;

    final schedule = await _resolveClockInSchedule(
      staffId: staffId,
      branchIds: branchIds,
      clockInAt: clockInAt,
      scheduledStart: scheduledStart,
      scheduledEnd: scheduledEnd,
      shiftId: shiftId,
      earlyWindowMinutes: earlyWindow,
      maxLateMinutes: veryLateThreshold,
      useCache: true,
    );
    final attendanceDate = schedule.attendanceDate;
    final docId = _attendanceDocId(staffId, attendanceDate);
    final docRef = _db.collection('attendance').doc(docId);
    final existing = await _cachedDoc(docRef);
    if (existing.exists) {
      final data = existing.data() as Map<String, dynamic>? ?? {};
      _assertAttendanceNotPayrollLocked(
        data,
        action: 'queue clock-in for that date',
      );
      if (data['clockIn'] != null && data['clockOut'] == null) {
        throw Exception('$staffName is already clocked in.');
      }
      if (data['clockIn'] != null && data['clockOut'] != null) {
        throw Exception(
            '$staffName already has a completed attendance record for $attendanceDate. Please regularize that record instead of creating another one.');
      }
    }

    // [C-3 FIX] Scan cached docs for any open session from a prior date and
    // auto-close it inline — mirrors the online path's stale-session resolution.
    // Without this, an employee could accumulate duplicate open sessions while
    // offline if they forgot to clock out yesterday.
    try {
      final openSessionQuery = _db
          .collection('attendance')
          .where('staffId', isEqualTo: staffId);
      // Try cache first (same pattern as _cachedDoc); fall back to server.
      // Note: Firestore does not support isNull in offline cache queries,
      // so we query all records for this staff and filter client-side.
      QuerySnapshot openSnap;
      try {
        openSnap = await openSessionQuery.get(
            const GetOptions(source: Source.cache));
      } catch (_) {
        openSnap = await openSessionQuery.get();
      }
      for (final openDoc in openSnap.docs) {
        final openData = openDoc.data() as Map<String, dynamic>? ?? {};
        final openDate = openData['date'] as String? ?? '';
        final openStatus = openData['status'] as String? ?? '';
        final hasClockIn = openData['clockIn'] != null;
        final hasClockOut = openData['clockOut'] != null;
        // Only auto-close prior-date sessions that are still open with a clock-in
        if (hasClockIn &&
            !hasClockOut &&
            openDate.isNotEmpty &&
            openDate != attendanceDate &&
            openStatus != 'absent' &&
            openStatus != 'rejected' &&
            openStatus != 'auto_closed') {
          final staleRef = _db.collection('attendance').doc(openDoc.id);
          final staleClockIn = HrSafety.date(openData['clockIn']);
          final staleClose = staleClockIn != null
              ? staleClockIn.add(const Duration(hours: 24))
              : clockInAt;
          final autoClockOut =
              staleClose.isAfter(clockInAt) ? clockInAt : staleClose;
          await staleRef.set({
            'clockOut': Timestamp.fromDate(autoClockOut),
            'status': 'auto_closed',
            'isSuspicious': true,
            'note':
                'Auto force-closed offline: stale session from $openDate resolved during new clock-in.',
            'lastUpdated': Timestamp.fromDate(clockInAt),
            'offlineUpdated': true,
            'offlineSyncStatus': 'pending_upload',
          }, SetOptions(merge: true));
          debugPrint(
              '🔒 [OfflineClockIn] Auto-closed stale session ${openDoc.id} for $staffName');
        }
      }
    } catch (e) {
      // Non-fatal: failure to close a stale session should not block the new clock-in.
      debugPrint('⚠️ [OfflineClockIn] Failed to scan for stale sessions: $e');
    }

    String status;
    int lateMinutes = 0;
    bool isApproved;
    if (!schedule.hasSchedule) {
      if (!allowUnscheduled) {
        throw Exception(
            '$staffName is not scheduled to work today. Clock-in blocked by policy.');
      }
      status = 'unscheduled_present';
      isApproved = false;
    } else {
      final shiftStart = schedule.shiftStart;
      if (shiftStart == null) {
        throw Exception(
            'Shift start time is invalid for $staffName. Please fix the schedule before clock-in.');
      }
      if ((schedule.scheduledEnd ?? '').isNotEmpty &&
          !_isValidClockTime(schedule.scheduledEnd)) {
        throw Exception(
            'Shift end time is invalid for $staffName. Please fix the schedule before clock-in.');
      }

      final diffMinutes = clockInAt.difference(shiftStart).inMinutes;
      if (diffMinutes < -earlyWindow) {
        status = 'early';
      } else if (diffMinutes <= gracePeriod) {
        status = 'present';
      } else if (diffMinutes <= veryLateThreshold) {
        status = 'late';
        lateMinutes = diffMinutes - gracePeriod;
      } else {
        status = 'very_late';
        lateMinutes = diffMinutes - gracePeriod;
      }
      isApproved = true;
    }

    final opId = await OfflineAttendanceQueue.queueOperation(
      type: 'attendance.clock_in',
      branchIds: branchIds,
      createdBy: staffEmail,
      description: 'Clock in $staffName',
      idempotencyKey: 'clock_in_${_safeDocIdSegment(staffId)}_$attendanceDate',
      payload: {
        'attendanceDocId': docId,
        'staffId': staffId,
        'staffEmail': staffEmail,
        'staffName': staffName,
        'branchIds': branchIds,
        'scheduledStart': schedule.scheduledStart ?? '',
        'scheduledEnd': schedule.scheduledEnd ?? '',
        'shiftId': schedule.shiftId,
        'clockInAt': clockInAt,
        'date': attendanceDate,
      },
    );

    final nowTs = Timestamp.fromDate(clockInAt);
    await docRef.set({
      'staffId': staffId,
      'staffEmail': staffEmail,
      'staffName': staffName,
      'branchIds': branchIds,
      'date': attendanceDate,
      'clockIn': nowTs,
      'clockOut': null,
      'status': status,
      'lateMinutes': lateMinutes,
      'earlyLeaveMinutes': 0,
      'overtimeMinutes': 0,
      'totalHoursWorked': 0.0,
      'scheduledStart': schedule.scheduledStart ?? '',
      'scheduledEnd': schedule.scheduledEnd ?? '',
      'shiftId': schedule.shiftId,
      'isApproved': isApproved,
      'approvedBy': null,
      'note': '',
      'isAutoAbsent': false,
      'createdAt': nowTs,
      'lastUpdated': nowTs,
      'offlineCreated': true,
      'offlineSyncStatus': 'pending_upload',
      'offlineClientClockIn': nowTs,
      'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
    }, SetOptions(merge: true));
  }

  // ---------------------------------------------------------------------------
  // CLOCK-OUT — overnight-safe, capped, server-timestamp-accurate
  // ---------------------------------------------------------------------------

  /// Clock out a staff member.
  ///
  /// Industry-grade fixes applied:
  ///  1. `shiftEnd` is built relative to the **clock-in date**, not today, so
  ///     overnight shifts (e.g. 22:00 → 06:00) are handled correctly.
  ///  2. `totalHoursWorked` is derived from the stored `clockIn` Timestamp
  ///     against restaurant time (best available client-side), then capped at
  ///     [maxHoursPerDay] (default 16h). Sessions exceeding the cap are flagged
  ///     `suspicious` so a manager can review.
  ///  3. `clockOut` is written as `FieldValue.serverTimestamp()` for consistency.
  Future<void> clockOut(
    String attendanceDocId, {
    String? notes,

    /// Override the clock-out time (used by auto-force-close).
    DateTime? overrideClockOutTime,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'clock out');
    if (!await ConnectionUtils.hasInternetConnection()) {
      await _clockOutOffline(
        attendanceDocId,
        notes: notes,
        overrideClockOutTime: overrideClockOutTime,
      );
      return;
    }

    final cfg = await getAttendanceConfig();
    final docRef = _db.collection('attendance').doc(attendanceDocId);

    await _db.runTransaction((transaction) async {
      final doc = await transaction.get(docRef);
      if (!doc.exists) throw Exception('Attendance record not found.');

      final data = doc.data() as Map<String, dynamic>;
      _assertAttendanceNotPayrollLocked(data, action: 'clock out');
      if (data['clockOut'] != null) {
        // Already clocked out — idempotent guard.
        return;
      }

      final now = overrideClockOutTime ?? TimeUtils.nowQatar();
      final updateData = await _buildClockOutUpdateData(
        attendanceDocId: attendanceDocId,
        data: data,
        clockOutAt: now,
        notes: notes,
        useServerTimestamp: overrideClockOutTime == null,
        attendanceConfig: cfg,
      );

      transaction.update(docRef, updateData);
    });
  }

  Future<void> _clockOutOffline(
    String attendanceDocId, {
    String? notes,
    DateTime? overrideClockOutTime,
  }) async {
    final docRef = _db.collection('attendance').doc(attendanceDocId);
    final doc = await _cachedDoc(docRef);
    if (!doc.exists) throw Exception('Attendance record not found offline.');

    final data = doc.data() as Map<String, dynamic>;
    _assertAttendanceNotPayrollLocked(data, action: 'queue clock-out');
    if (data['clockOut'] != null) return;
    final clockInAt = HrSafety.date(data['clockIn']);
    if (clockInAt == null) {
      throw Exception('Cannot clock out without a clock-in time.');
    }

    final clockOutAt = overrideClockOutTime ?? TimeUtils.nowQatar();
    final branchIds = _normalizeBranchIds(
      (data['branchIds'] as List? ?? const []).map((id) => id.toString()),
    );
    final opId = await OfflineAttendanceQueue.queueOperation(
      type: 'attendance.clock_out',
      branchIds: branchIds,
      createdBy: (data['staffEmail'] ?? '').toString(),
      description: 'Clock out ${data['staffName'] ?? attendanceDocId}',
      idempotencyKey: 'clock_out_$attendanceDocId',
      payload: {
        'attendanceDocId': attendanceDocId,
        'clockOutAt': clockOutAt,
        'notes': notes,
        'branchIds': branchIds,
      },
    );

    final updateData = await _buildClockOutUpdateData(
      attendanceDocId: attendanceDocId,
      data: data,
      clockOutAt: clockOutAt,
      notes: notes,
      useServerTimestamp: false,
    );
    updateData.addAll({
      'offlineUpdated': true,
      'offlineSyncStatus': 'pending_upload',
      'offlineClientClockOut': Timestamp.fromDate(clockOutAt),
      'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
      'lastUpdated': Timestamp.fromDate(clockOutAt),
    });

    await docRef.set(updateData, SetOptions(merge: true));
  }

  Future<Map<String, dynamic>> _buildClockOutUpdateData({
    required String attendanceDocId,
    required Map<String, dynamic> data,
    required DateTime clockOutAt,
    required String? notes,
    required bool useServerTimestamp,
    Map<String, dynamic>? attendanceConfig,
  }) async {
    final clockInDt = HrSafety.date(data['clockIn']);
    final scheduledEnd = (data['scheduledEnd'] as String?) ?? '';
    final scheduledStart = (data['scheduledStart'] as String?) ?? '';
    final cfg = attendanceConfig ??
        (useServerTimestamp
            ? await getAttendanceConfig()
            : await _getAttendanceConfigCached());
    final overtimeTrigger = _configInt(
      cfg,
      'overtime_trigger_minutes',
      10,
      min: 0,
      max: 240,
    );
    final maxHoursPerDay = _configInt(
      cfg,
      'max_hours_per_day',
      16,
      min: 1,
      max: 72,
    );

    double totalHoursWorked = 0.0;
    bool isSuspicious = false;
    if (clockInDt != null) {
      final rawDiff = clockOutAt.difference(clockInDt);
      final rawHours = rawDiff.inSeconds / 3600.0;
      if (rawHours > maxHoursPerDay) {
        totalHoursWorked = maxHoursPerDay.toDouble();
        isSuspicious = true;
        debugPrint(
            '⚠️ [ClockOut] Session $attendanceDocId exceeded $maxHoursPerDay h '
            '(raw: ${rawHours.toStringAsFixed(3)} h). Capped & flagged suspicious.');
      } else {
        totalHoursWorked = rawHours < 0 ? 0.0 : rawHours;
      }
    }

    int earlyLeaveMinutes = 0;
    int overtimeMinutes = 0;
    String updatedStatus = data['status'] as String? ?? 'present';
    if (scheduledEnd.isNotEmpty && clockInDt != null) {
      final clockInDate = clockInDt;
      final shiftEnd = _shiftEndOnClockInDate(
        clockInDate: clockInDate,
        scheduledStart: scheduledStart,
        scheduledEnd: scheduledEnd,
      );

      if (shiftEnd != null) {
        final diffFromEnd = clockOutAt.difference(shiftEnd).inMinutes;
        if (diffFromEnd < 0) {
          earlyLeaveMinutes = diffFromEnd.abs();
          final wasLate =
              updatedStatus == 'late' || updatedStatus == 'very_late';
          updatedStatus = wasLate ? 'partial_shift' : 'early_leave';
        } else if (diffFromEnd > overtimeTrigger) {
          overtimeMinutes = diffFromEnd - overtimeTrigger;
          if (!isSuspicious) updatedStatus = 'overtime';
        }
      }
    }

    final updateData = <String, dynamic>{
      'clockOut': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(clockOutAt),
      'totalHoursWorked': totalHoursWorked,
      'earlyLeaveMinutes': earlyLeaveMinutes,
      'overtimeMinutes': overtimeMinutes,
      'status': isSuspicious ? 'suspicious' : updatedStatus,
      'isSuspicious': isSuspicious,
    };
    if (notes != null && notes.isNotEmpty) updateData['note'] = notes;
    return updateData;
  }

  // ---------------------------------------------------------------------------
  // AUTO FORCE-CLOCKOUT — resolves sessions open > 24 hours
  // ---------------------------------------------------------------------------

  /// Finds all attendance sessions that have a clockIn but no clockOut from
  /// MORE than [maxOpenHours] hours ago and force-closes them.
  ///
  /// Clock-out time is set to `clockIn + scheduledShiftDuration` (or
  /// `clockIn + maxOpenHours` if no scheduled shift is available).
  /// Status is set to `auto_closed` and the record is flagged `isSuspicious`
  /// for manager review.
  ///
  /// Call this from the AutoAbsentService periodic timer.
  Future<int> autoForceClockOutStaleSessions({
    int maxOpenHours = 24,
    List<String>? branchIds,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'close stale sessions');
    int closedCount = 0;
    final now = TimeUtils.nowQatar();
    final cutoff = now.subtract(Duration(hours: maxOpenHours));
    final normalizedBranchIds = _normalizeBranchIds(branchIds ?? const []);

    // Fetch open sessions older than the cutoff.
    // Firestore does not support isNull queries, so we filter client-side.
    final query = _db
        .collection('attendance')
        .where('clockIn', isLessThanOrEqualTo: Timestamp.fromDate(cutoff));

    final List<DocumentSnapshot<Map<String, dynamic>>> docs;
    try {
      docs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: query,
        branchIds: normalizedBranchIds,
        isSuperAdmin: normalizedBranchIds.isEmpty,
        operation: 'StaffService.autoForceClockOutStaleSessions',
      );
    } catch (e) {
      debugPrint('⚠️ [AutoClose] Failed to fetch stale sessions: $e');
      return 0;
    }

    for (final doc in docs) {
      final d = doc.data();
      if (d == null) continue;
      if (normalizedBranchIds.isNotEmpty &&
          !_hasBranchOverlap(d['branchIds'], normalizedBranchIds)) {
        continue;
      }

      // Skip if already clocked out or is an absent/auto-closed record.
      if (d['clockOut'] != null) continue;
      if (d['clockIn'] == null) continue;
      if (d['status'] == 'absent') continue;

      final clockInDt = HrSafety.date(d['clockIn']);
      if (clockInDt == null) continue;

      // Derive a reasonable auto-clockout time:
      // Use scheduled end if available, else clockIn + maxOpenHours.
      DateTime autoClockOut;
      final scheduledEnd = (d['scheduledEnd'] as String?) ?? '';
      final scheduledStart = (d['scheduledStart'] as String?) ?? '';

      if (scheduledEnd.isNotEmpty) {
        final scheduledClockOut = _shiftEndOnClockInDate(
          clockInDate: clockInDt,
          scheduledStart: scheduledStart,
          scheduledEnd: scheduledEnd,
        );
        if (scheduledClockOut != null) {
          autoClockOut = scheduledClockOut;
          // Make sure auto-clockout is in the past.
          if (autoClockOut.isAfter(now)) {
            autoClockOut = now;
          }
        } else {
          autoClockOut = clockInDt.add(Duration(hours: maxOpenHours));
        }
      } else {
        autoClockOut = clockInDt.add(Duration(hours: maxOpenHours));
        if (autoClockOut.isAfter(now)) {
          autoClockOut = now;
        }
      }

      final name = d['staffName'] as String? ?? 'Unknown';
      debugPrint('🔒 [AutoClose] Force-closing stale session for $name '
          '(clockIn: ${clockInDt.toIso8601String()}, '
          'autoClockOut: ${autoClockOut.toIso8601String()})');

      // [C-2 FIX] Per-doc try/catch: one failure must NOT abort remaining docs.
      // Previously the catch was around the whole loop which caused partial
      // failures to silently skip all remaining stale sessions.
      try {
        await clockOut(
          doc.id,
          notes:
              'Auto force-closed: session open > $maxOpenHours h without clock-out.',
          overrideClockOutTime: autoClockOut,
        );
        closedCount++;
      } catch (e) {
        final msg = e.toString().toLowerCase();
        final isIdempotent = msg.contains('already clocked out') ||
            msg.contains('attendance record not found') ||
            msg.contains('record not found');
        if (isIdempotent) {
          debugPrint(
              '⚠️ [AutoClose] Idempotent skip for ${doc.id}: $e');
        } else {
          debugPrint(
              '⚠️ [AutoClose] Non-idempotent error for ${doc.id}: $e');
        }
        // Continue to next doc regardless — never abort the loop.
      }
    }

    return closedCount;
  }

  /// Force-closes a stale session from a prior date inline before registering a new clock-in.
  Future<void> _autoClockOutStaleSessionInline({
    required DocumentSnapshot staleDoc,
    required DateTime now,
  }) async {
    final d = staleDoc.data() as Map<String, dynamic>? ?? {};
    final clockInDt = HrSafety.date(d['clockIn']);
    if (clockInDt == null) return;

    DateTime autoClockOut;
    final scheduledEnd = (d['scheduledEnd'] as String?) ?? '';
    final scheduledStart = (d['scheduledStart'] as String?) ?? '';

    if (scheduledEnd.isNotEmpty) {
      final scheduledClockOut = _shiftEndOnClockInDate(
        clockInDate: clockInDt,
        scheduledStart: scheduledStart,
        scheduledEnd: scheduledEnd,
      );
      if (scheduledClockOut != null) {
        autoClockOut = scheduledClockOut;
        if (autoClockOut.isAfter(now)) {
          autoClockOut = now;
        }
      } else {
        autoClockOut = clockInDt.add(const Duration(hours: 24));
      }
    } else {
      autoClockOut = clockInDt.add(const Duration(hours: 24));
      if (autoClockOut.isAfter(now)) {
        autoClockOut = now;
      }
    }

    debugPrint(
        '🔒 [AutoClose-Inline] Force-closing stale session ${staleDoc.id} inline.');
    try {
      await clockOut(
        staleDoc.id,
        notes: 'Auto force-closed inline: forgot to clock out yesterday.',
        overrideClockOutTime: autoClockOut,
      );
    } catch (e) {
      debugPrint(
          '⚠️ [AutoClose-Inline] Failed to force-close stale session ${staleDoc.id}: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // ATTENDANCE STREAMS & QUERIES
  // ---------------------------------------------------------------------------

  /// Stream today's attendance records, optionally filtered by branch.
  Stream<QuerySnapshot> getTodayAttendanceStream(
      {String? selectedBranchId, List<String>? branchIds, String? staffId}) {
    final today = _todayString();
    final filterBranchIds = _scopeBranchIds(
      selectedBranchId: selectedBranchId,
      branchIds: branchIds ?? const [],
    );
    if (staffId != null && staffId.isNotEmpty) {
      return _shareStream(_withFirestoreIndexLogging(
        _db
            .collection('attendance')
            .where('staffId', isEqualTo: staffId)
            .where('date', isEqualTo: today)
            .snapshots(),
        'StaffService.getTodayAttendanceStream.staff',
      ));
    }

    final query = _db
        .collection('attendance')
        .where('date', isEqualTo: today)
        .orderBy('clockIn', descending: true);
    return _shareStream(_withFirestoreIndexLogging(
      BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: query,
        branchIds: filterBranchIds,
        isSuperAdmin: filterBranchIds.isEmpty,
        sort: _sortAttendanceByClockInDesc,
        operation: 'StaffService.getTodayAttendanceStream.branch',
      ),
      'StaffService.getTodayAttendanceStream.branch',
    ));
  }

  /// Stream attendance records for a specific date.
  Stream<QuerySnapshot> getAttendanceByDate(
    String dateStr, {
    String? selectedBranchId,
    List<String>? branchIds,
  }) {
    final filterBranchIds = _scopeBranchIds(
      selectedBranchId: selectedBranchId,
      branchIds: branchIds ?? const [],
    );
    final query =
        _db.collection('attendance').where('date', isEqualTo: dateStr);

    return _shareStream(_withFirestoreIndexLogging(
      BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: query,
        branchIds: filterBranchIds,
        isSuperAdmin: filterBranchIds.isEmpty,
        sort: _sortAttendanceByClockInDesc,
        operation: 'StaffService.getAttendanceByDate',
      ),
      'StaffService.getAttendanceByDate',
    ));
  }

  /// Stream attendance records within a date range, optionally filtered by branch.
  Stream<QuerySnapshot> getAttendanceByDateRange(
    DateTime start,
    DateTime end, {
    String? selectedBranchId,
    List<String>? branchIds,
  }) {
    final startStr = _dateString(start);
    final endStr = _dateString(end);
    final filterBranchIds = _scopeBranchIds(
      selectedBranchId: selectedBranchId,
      branchIds: branchIds ?? const [],
    );

    final query = _db
        .collection('attendance')
        .where('date', isGreaterThanOrEqualTo: startStr)
        .where('date', isLessThanOrEqualTo: endStr);

    return _shareStream(_withFirestoreIndexLogging(
      BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: query,
        branchIds: filterBranchIds,
        isSuperAdmin: filterBranchIds.isEmpty,
        sort: _sortAttendanceByDateDesc,
        operation: 'StaffService.getAttendanceByDateRange',
      ),
      'StaffService.getAttendanceByDateRange',
    ));
  }

  /// Stream pending approvals (unscheduled arrivals that need manager action).
  Stream<QuerySnapshot> getPendingApprovalsStream({
    String? selectedBranchId,
    List<String>? branchIds,
  }) {
    final filterBranchIds = _scopeBranchIds(
      selectedBranchId: selectedBranchId,
      branchIds: branchIds ?? const [],
    );
    final query = _db
        .collection('attendance')
        .where('status', isEqualTo: 'unscheduled_present')
        .where('isApproved', isEqualTo: false);

    return _shareStream(_withFirestoreIndexLogging(
      BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: query,
        branchIds: filterBranchIds,
        isSuperAdmin: filterBranchIds.isEmpty,
        sort: _sortAttendanceByClockInDesc,
        operation: 'StaffService.getPendingApprovalsStream',
      ),
      'StaffService.getPendingApprovalsStream',
    ));
  }

  /// Stream attendance records that have a clockIn but no clockOut from a
  /// PREVIOUS date — "stale" open sessions that were never properly closed.
  /// Keep the Firestore query intentionally simple: production Firestore often
  /// rejects compound stale-session queries unless every branch/index variant
  /// exists. We query by clockIn date and filter the rest client-side.
  Stream<List<Map<String, dynamic>>> getStaleClockedInStream({
    String? selectedBranchId,
    List<String>? branchIds,
  }) {
    final today = _todayString();
    final now = TimeUtils.nowQatar();
    final startOfToday = DateTime(now.year, now.month, now.day);
    final filterBranchIds = _scopeBranchIds(
      selectedBranchId: selectedBranchId,
      branchIds: branchIds ?? const [],
    );

    Query query = _db
        .collection('attendance')
        .where('clockIn', isLessThan: Timestamp.fromDate(startOfToday));

    return _shareStream(_mapStaleClockedInStream(
      query: query,
      today: today,
      startOfToday: startOfToday,
      filterBranchIds: filterBranchIds,
    ));
  }

  Stream<List<Map<String, dynamic>>> _mapStaleClockedInStream({
    required Query query,
    required String today,
    required DateTime startOfToday,
    required List<String> filterBranchIds,
  }) async* {
    try {
      await for (final snap in query.snapshots()) {
        final sessions = <Map<String, dynamic>>[];
        for (final doc in snap.docs) {
          final data = doc.data();
          if (data is! Map<String, dynamic>) continue;
          final record = {...data, '_docId': doc.id};
          if (_isStaleOpenSession(
            record,
            today: today,
            startOfToday: startOfToday,
            filterBranchIds: filterBranchIds,
          )) {
            sessions.add(record);
          }
        }
        sessions.sort((a, b) {
          final aDate = HrSafety.date(a['clockIn']) ?? startOfToday;
          final bDate = HrSafety.date(b['clockIn']) ?? startOfToday;
          return aDate.compareTo(bDate);
        });
        yield sessions;
      }
    } catch (e, st) {
      FirestoreIndexLogger.logIfMissingIndex(
        e,
        operation: 'StaffService.getStaleClockedInStream',
        stackTrace: st,
      );
      debugPrint('⚠️ [Attendance] Stale-session stream unavailable: $e\n$st');
      yield const <Map<String, dynamic>>[];
    }
  }

  static bool _isStaleOpenSession(
    Map<String, dynamic> record, {
    required String today,
    required DateTime startOfToday,
    required List<String> filterBranchIds,
  }) {
    final clockIn = HrSafety.date(record['clockIn']);
    if (clockIn == null) return false;
    if (!clockIn.isBefore(startOfToday)) return false;
    if (record['clockOut'] != null) return false;

    final status = (record['status'] ?? '').toString().trim().toLowerCase();
    if (status == 'absent' || status == 'rejected' || status == 'auto_closed') {
      return false;
    }

    final date = (record['date'] ?? '').toString().trim();
    if (date.isNotEmpty && date.compareTo(today) >= 0) return false;

    return _hasBranchOverlap(record['branchIds'], filterBranchIds);
  }

  // ---------------------------------------------------------------------------
  // PENDING APPROVAL ACTIONS
  // ---------------------------------------------------------------------------

  /// Approve an unscheduled clock-in.
  Future<void> approveUnscheduledArrival(
    String docId,
    String approvedBy, {
    String? note,
    String? retroShiftStart,
    String? retroShiftEnd,
    String? retroShiftId,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'approve attendance');
    final docRef = _db.collection('attendance').doc(docId);
    if (!await ConnectionUtils.hasInternetConnection()) {
      if (retroShiftStart != null && !_isValidClockTime(retroShiftStart)) {
        throw Exception('Scheduled start time is invalid.');
      }
      if (retroShiftEnd != null && !_isValidClockTime(retroShiftEnd)) {
        throw Exception('Scheduled end time is invalid.');
      }
      final cached = await _cachedDoc(docRef);
      if (cached.exists) {
        _assertAttendanceNotPayrollLocked(
          cached.data() as Map<String, dynamic>? ?? {},
          action: 'queue attendance approval',
        );
      }
      final branchIds = cached.exists
          ? _normalizeBranchIds(((cached.data()
                      as Map<String, dynamic>?)?['branchIds'] as List? ??
                  const [])
              .map((id) => id.toString()))
          : const <String>[];
      final opId = await OfflineAttendanceQueue.queueOperation(
        type: 'attendance.approve_unscheduled',
        branchIds: branchIds,
        createdBy: approvedBy,
        description: 'Approve unscheduled attendance $docId',
        idempotencyKey: 'approve_unscheduled_$docId',
        payload: {
          'docId': docId,
          'approvedBy': approvedBy,
          'note': note,
          'retroShiftStart': retroShiftStart,
          'retroShiftEnd': retroShiftEnd,
          'retroShiftId': retroShiftId,
        },
      );

      final cfg = await _getAttendanceConfigCached();
      final gracePeriod = _configInt(
        cfg,
        'grace_period_minutes',
        10,
        min: 0,
        max: 240,
      );
      final earlyWindow = _configInt(
        cfg,
        'early_arrival_minutes',
        15,
        min: 0,
        max: 240,
      );
      final veryLateThreshold = _configInt(
        cfg,
        'very_late_threshold_minutes',
        60,
        min: gracePeriod,
        max: 1440,
      );
      final overtimeTrigger = _configInt(
        cfg,
        'overtime_trigger_minutes',
        10,
        min: 0,
        max: 240,
      );

      String approvedStatus = 'present';
      int lateMinutes = 0;
      int earlyLeaveMinutes = 0;
      int overtimeMinutes = 0;

      final cachedData = cached.exists
          ? (cached.data() as Map<String, dynamic>? ?? {})
          : <String, dynamic>{};
      final clockInDt = HrSafety.date(cachedData['clockIn']);
      final clockOutDt = HrSafety.date(cachedData['clockOut']);

      if (clockInDt != null &&
          retroShiftStart != null &&
          retroShiftStart.isNotEmpty) {
        final shiftStart = _timeOnDate(clockInDt, retroShiftStart);
        if (shiftStart != null) {
          final diffMinutes = clockInDt.difference(shiftStart).inMinutes;
          if (diffMinutes < -earlyWindow) {
            approvedStatus = 'early';
          } else if (diffMinutes <= gracePeriod) {
            approvedStatus = 'present';
          } else if (diffMinutes <= veryLateThreshold) {
            approvedStatus = 'late';
            lateMinutes = diffMinutes - gracePeriod;
          } else {
            approvedStatus = 'very_late';
            lateMinutes = diffMinutes - gracePeriod;
          }
        }
      }

      if (clockInDt != null &&
          clockOutDt != null &&
          retroShiftEnd != null &&
          retroShiftEnd.isNotEmpty) {
        final shiftEnd = _shiftEndOnClockInDate(
          clockInDate: clockInDt,
          scheduledStart: retroShiftStart ?? '',
          scheduledEnd: retroShiftEnd,
        );
        if (shiftEnd != null) {
          final diffFromEnd = clockOutDt.difference(shiftEnd).inMinutes;
          if (diffFromEnd < 0) {
            earlyLeaveMinutes = diffFromEnd.abs();
            final wasLate =
                approvedStatus == 'late' || approvedStatus == 'very_late';
            approvedStatus = wasLate ? 'partial_shift' : 'early_leave';
          } else if (diffFromEnd > overtimeTrigger) {
            overtimeMinutes = diffFromEnd - overtimeTrigger;
            approvedStatus = 'overtime';
          }
        }
      }

      await docRef.set({
        'isApproved': true,
        'approvedBy': approvedBy,
        'status': approvedStatus,
        'lateMinutes': lateMinutes,
        'earlyLeaveMinutes': earlyLeaveMinutes,
        'overtimeMinutes': overtimeMinutes,
        if (note != null && note.isNotEmpty) 'note': note,
        if (retroShiftStart != null) 'scheduledStart': retroShiftStart,
        if (retroShiftEnd != null) 'scheduledEnd': retroShiftEnd,
        if (retroShiftId != null) 'shiftId': retroShiftId,
        'offlineUpdated': true,
        'offlineSyncStatus': 'pending_upload',
        'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
        'lastUpdated': Timestamp.fromDate(TimeUtils.nowQatar()),
      }, SetOptions(merge: true));
      return;
    }
    final snap = await docRef.get();
    if (!snap.exists) throw Exception('Attendance record not found.');
    final data = snap.data() as Map<String, dynamic>;
    _assertAttendanceNotPayrollLocked(data, action: 'approve attendance');
    final status = HrSafety.normalizeStatus(data['status']);
    final isApproved = data['isApproved'] as bool? ?? false;
    if (isApproved && status != 'unscheduled_present') return;
    if (status == 'rejected') {
      throw Exception('Rejected clock-in records cannot be approved.');
    }
    if (retroShiftStart != null && !_isValidClockTime(retroShiftStart)) {
      throw Exception('Scheduled start time is invalid.');
    }
    if (retroShiftEnd != null && !_isValidClockTime(retroShiftEnd)) {
      throw Exception('Scheduled end time is invalid.');
    }

    final cfg = await getAttendanceConfig();
    final gracePeriod = _configInt(
      cfg,
      'grace_period_minutes',
      10,
      min: 0,
      max: 240,
    );
    final earlyWindow = _configInt(
      cfg,
      'early_arrival_minutes',
      15,
      min: 0,
      max: 240,
    );
    final veryLateThreshold = _configInt(
      cfg,
      'very_late_threshold_minutes',
      60,
      min: gracePeriod,
      max: 1440,
    );
    final overtimeTrigger = _configInt(
      cfg,
      'overtime_trigger_minutes',
      10,
      min: 0,
      max: 240,
    );

    String approvedStatus = 'present';
    int lateMinutes = 0;
    int earlyLeaveMinutes = 0;
    int overtimeMinutes = 0;

    final clockInDt = HrSafety.date(data['clockIn']);
    final clockOutDt = HrSafety.date(data['clockOut']);

    if (clockInDt != null &&
        retroShiftStart != null &&
        retroShiftStart.isNotEmpty) {
      final shiftStart = _timeOnDate(clockInDt, retroShiftStart);
      if (shiftStart != null) {
        final diffMinutes = clockInDt.difference(shiftStart).inMinutes;
        if (diffMinutes < -earlyWindow) {
          approvedStatus = 'early';
        } else if (diffMinutes <= gracePeriod) {
          approvedStatus = 'present';
        } else if (diffMinutes <= veryLateThreshold) {
          approvedStatus = 'late';
          lateMinutes = diffMinutes - gracePeriod;
        } else {
          approvedStatus = 'very_late';
          lateMinutes = diffMinutes - gracePeriod;
        }
      }
    }

    if (clockInDt != null &&
        clockOutDt != null &&
        retroShiftEnd != null &&
        retroShiftEnd.isNotEmpty) {
      final shiftEnd = _shiftEndOnClockInDate(
        clockInDate: clockInDt,
        scheduledStart: retroShiftStart ?? '',
        scheduledEnd: retroShiftEnd,
      );
      if (shiftEnd != null) {
        final diffFromEnd = clockOutDt.difference(shiftEnd).inMinutes;
        if (diffFromEnd < 0) {
          earlyLeaveMinutes = diffFromEnd.abs();
          final wasLate =
              approvedStatus == 'late' || approvedStatus == 'very_late';
          approvedStatus = wasLate ? 'partial_shift' : 'early_leave';
        } else if (diffFromEnd > overtimeTrigger) {
          overtimeMinutes = diffFromEnd - overtimeTrigger;
          approvedStatus = 'overtime';
        }
      }
    }

    final updates = <String, dynamic>{
      'isApproved': true,
      'approvedBy': approvedBy,
      'status': approvedStatus,
      'lateMinutes': lateMinutes,
      'earlyLeaveMinutes': earlyLeaveMinutes,
      'overtimeMinutes': overtimeMinutes,
      'lastUpdated': FieldValue.serverTimestamp(),
    };
    if (note != null && note.isNotEmpty) updates['note'] = note;
    if (retroShiftStart != null) updates['scheduledStart'] = retroShiftStart;
    if (retroShiftEnd != null) updates['scheduledEnd'] = retroShiftEnd;
    if (retroShiftId != null) updates['shiftId'] = retroShiftId;
    await docRef.update(updates);
  }

  /// Reject and delete an unscheduled clock-in record.
  Future<void> rejectUnscheduledArrival(String docId, String rejectedBy) async {
    await _assertAttendanceFeatureEnabled(action: 'reject attendance');
    final docRef = _db.collection('attendance').doc(docId);
    if (!await ConnectionUtils.hasInternetConnection()) {
      final cached = await _cachedDoc(docRef);
      final data = cached.data() as Map<String, dynamic>? ?? {};
      _assertAttendanceNotPayrollLocked(
        data,
        action: 'queue attendance rejection',
      );
      final branchIds = _normalizeBranchIds(
          (data['branchIds'] as List? ?? const []).map((id) => id.toString()));
      final clockIn = data['clockIn'];
      final opId = await OfflineAttendanceQueue.queueOperation(
        type: 'attendance.reject_unscheduled',
        branchIds: branchIds,
        createdBy: rejectedBy,
        description: 'Reject unscheduled attendance $docId',
        idempotencyKey: 'reject_unscheduled_$docId',
        payload: {
          'docId': docId,
          'rejectedBy': rejectedBy,
        },
      );
      await docRef.set({
        'isApproved': false,
        'approvedBy': rejectedBy,
        'status': 'rejected',
        'note': 'Rejected by $rejectedBy',
        'clockOut': clockIn is Timestamp
            ? clockIn
            : Timestamp.fromDate(TimeUtils.nowQatar()),
        'totalHoursWorked': 0.0,
        'lateMinutes': 0,
        'earlyLeaveMinutes': 0,
        'overtimeMinutes': 0,
        'offlineUpdated': true,
        'offlineSyncStatus': 'pending_upload',
        'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
        'lastUpdated': Timestamp.fromDate(TimeUtils.nowQatar()),
      }, SetOptions(merge: true));
      return;
    }
    final snap = await docRef.get();
    if (!snap.exists) return;
    final data = snap.data() as Map<String, dynamic>;
    _assertAttendanceNotPayrollLocked(data, action: 'reject attendance');
    if (HrSafety.normalizeStatus(data['status']) == 'rejected') return;
    final clockIn = data['clockIn'];
    await docRef.update({
      'isApproved': false,
      'approvedBy': rejectedBy,
      'status': 'rejected',
      'note': 'Rejected by $rejectedBy',
      'clockOut': clockIn is Timestamp ? clockIn : FieldValue.serverTimestamp(),
      'totalHoursWorked': 0.0,
      'lateMinutes': 0,
      'earlyLeaveMinutes': 0,
      'overtimeMinutes': 0,
      'lastUpdated': FieldValue.serverTimestamp(),
    });
  }

  Future<void> approveAttendanceRecord(
    String docId, {
    String? approvedBy,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'approve attendance');
    final docRef = _db.collection('attendance').doc(docId);
    if (!await ConnectionUtils.hasInternetConnection()) {
      final cached = await _cachedDoc(docRef);
      if (cached.exists) {
        _assertAttendanceNotPayrollLocked(
          cached.data() as Map<String, dynamic>? ?? {},
          action: 'queue attendance approval',
        );
      }
      final branchIds = cached.exists
          ? _normalizeBranchIds(((cached.data()
                      as Map<String, dynamic>?)?['branchIds'] as List? ??
                  const [])
              .map((id) => id.toString()))
          : const <String>[];
      final opId = await OfflineAttendanceQueue.queueOperation(
        type: 'attendance.approve_record',
        branchIds: branchIds,
        createdBy: approvedBy,
        description: 'Approve attendance record $docId',
        idempotencyKey: 'approve_attendance_$docId',
        payload: {
          'docId': docId,
          'approvedBy': approvedBy,
        },
      );
      await docRef.set({
        'status': 'present',
        'note': 'Approved by manager',
        'approvedBy': approvedBy,
        'offlineUpdated': true,
        'offlineSyncStatus': 'pending_upload',
        'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
        'lastUpdated': Timestamp.fromDate(TimeUtils.nowQatar()),
      }, SetOptions(merge: true));
      return;
    }

    final snap = await docRef.get();
    if (!snap.exists) throw Exception('Attendance record not found.');
    _assertAttendanceNotPayrollLocked(
      snap.data() as Map<String, dynamic>,
      action: 'approve attendance',
    );

    await docRef.update({
      'status': 'present',
      'note': 'Approved by manager',
      if (approvedBy != null && approvedBy.isNotEmpty) 'approvedBy': approvedBy,
      'lastUpdated': FieldValue.serverTimestamp(),
    });
  }

  // ---------------------------------------------------------------------------
  // REGULARIZATION — full audit trail + derived-field recomputation
  // ---------------------------------------------------------------------------

  /// Regularize an attendance record with mandatory reason + audit trail.
  ///
  /// Industry-grade: when new clockIn/clockOut times are provided, ALL derived
  /// fields (totalHoursWorked, lateMinutes, earlyLeaveMinutes, overtimeMinutes)
  /// are **recomputed** so that payroll deductions stay accurate.
  Future<void> regularizeRecord({
    required String docId,
    required String managerId,
    required String reason,
    DateTime? newClockIn,
    DateTime? newClockOut,
    String? newStatus,
    String? newNote,
    String? newScheduledStart,
    String? newScheduledEnd,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'regularize attendance');
    final docRef = _db.collection('attendance').doc(docId);
    if (!await ConnectionUtils.hasInternetConnection()) {
      if (reason.trim().isEmpty) {
        throw Exception('A reason is required to regularize attendance.');
      }
      if (newScheduledStart != null &&
          newScheduledStart.isNotEmpty &&
          !_isValidClockTime(newScheduledStart)) {
        throw Exception('Scheduled start time is invalid.');
      }
      if (newScheduledEnd != null &&
          newScheduledEnd.isNotEmpty &&
          !_isValidClockTime(newScheduledEnd)) {
        throw Exception('Scheduled end time is invalid.');
      }
      final cached = await _cachedDoc(docRef);
      if (cached.exists) {
        _assertAttendanceNotPayrollLocked(
          cached.data() as Map<String, dynamic>? ?? {},
          action: 'queue attendance regularization',
        );
      }
      final branchIds = cached.exists
          ? _normalizeBranchIds(((cached.data()
                      as Map<String, dynamic>?)?['branchIds'] as List? ??
                  const [])
              .map((id) => id.toString()))
          : const <String>[];
      // [BUG-6 FIX] The idempotency key must be deterministic based on the
      // intended edit state — not on the current millisecond — so that offline
      // queue replays after a network blip do not create duplicate corrections.
      final clockInMs = newClockIn?.millisecondsSinceEpoch ?? 0;
      final clockOutMs = newClockOut?.millisecondsSinceEpoch ?? 0;
      final statusKey = newStatus ?? 'unchanged';
      await OfflineAttendanceQueue.queueOperation(
        type: 'attendance.regularize',
        branchIds: branchIds,
        createdBy: managerId,
        description: 'Regularize attendance $docId',
        idempotencyKey:
            'regularize_${docId}_${clockInMs}_${clockOutMs}_$statusKey',
        payload: {
          'docId': docId,
          'managerId': managerId,
          'reason': reason,
          'newClockIn': newClockIn,
          'newClockOut': newClockOut,
          'newStatus': newStatus,
          'newNote': newNote,
          'newScheduledStart': newScheduledStart,
          'newScheduledEnd': newScheduledEnd,
        },
      );
      await docRef.set({
        'offlineUpdated': true,
        'offlineSyncStatus': 'pending_upload',
        'lastUpdated': Timestamp.fromDate(TimeUtils.nowQatar()),
        'note': newNote ?? 'Regularization queued offline: $reason',
      }, SetOptions(merge: true));
      return;
    }
    if (newScheduledStart != null &&
        newScheduledStart.isNotEmpty &&
        !_isValidClockTime(newScheduledStart)) {
      throw Exception('Scheduled start time is invalid.');
    }
    if (newScheduledEnd != null &&
        newScheduledEnd.isNotEmpty &&
        !_isValidClockTime(newScheduledEnd)) {
      throw Exception('Scheduled end time is invalid.');
    }

    final cfg = await getAttendanceConfig();
    final gracePeriod = _configInt(
      cfg,
      'grace_period_minutes',
      10,
      min: 0,
      max: 240,
    );
    final overtimeTrigger = _configInt(
      cfg,
      'overtime_trigger_minutes',
      10,
      min: 0,
      max: 240,
    );
    final maxHoursPerDay = _configInt(
      cfg,
      'max_hours_per_day',
      16,
      min: 1,
      max: 72,
    );

    await _db.runTransaction((transaction) async {
      final snap = await transaction.get(docRef);
      if (!snap.exists) throw Exception('Attendance record not found.');

      final original = Map<String, dynamic>.from(snap.data() as Map);
      _assertAttendanceNotPayrollLocked(
        original,
        action: 'regularize attendance',
      );

      final attendanceDate = _attendanceDateFromRecord(original);
      final normalizedNewClockIn =
          _normalizeClockEditToDate(newClockIn, attendanceDate);
      DateTime? normalizedNewClockOut =
          _normalizeClockEditToDate(newClockOut, attendanceDate);

      // ── Resolve effective clockIn/clockOut ──────────────────────────────────
      final effectiveClockIn =
          normalizedNewClockIn ?? HrSafety.date(original['clockIn']);
      DateTime? effectiveClockOut =
          normalizedNewClockOut ?? HrSafety.date(original['clockOut']);
      if (effectiveClockIn != null &&
          effectiveClockOut != null &&
          effectiveClockOut.isBefore(effectiveClockIn)) {
        effectiveClockOut = effectiveClockOut.add(const Duration(days: 1));
        if (normalizedNewClockOut != null) {
          normalizedNewClockOut = normalizedNewClockOut.add(
            const Duration(days: 1),
          );
        }
      }

      // ── Recompute derived fields when times have changed ────────────────────
      double? recomputedHours;
      int? recomputedLateMinutes;
      int? recomputedEarlyLeaveMinutes;
      int? recomputedOvertimeMinutes;
      bool recomputedSuspicious = false;

      if (effectiveClockIn != null && effectiveClockOut != null) {
        final diff = effectiveClockOut.difference(effectiveClockIn);
        final rawHours = diff.inSeconds < 0 ? 0.0 : diff.inSeconds / 3600.0;
        if (rawHours > maxHoursPerDay) {
          recomputedHours = maxHoursPerDay.toDouble();
          recomputedSuspicious = true;
        } else {
          recomputedHours = rawHours;
        }

        final scheduledStart =
            newScheduledStart ?? (original['scheduledStart'] as String?) ?? '';
        final scheduledEnd =
            newScheduledEnd ?? (original['scheduledEnd'] as String?) ?? '';

        // Recompute lateMinutes.
        if (scheduledStart.isNotEmpty) {
          final shiftStart = _timeOnDate(effectiveClockIn, scheduledStart);
          if (shiftStart != null) {
            final diffFromStart =
                effectiveClockIn.difference(shiftStart).inMinutes;
            recomputedLateMinutes =
                diffFromStart > gracePeriod ? diffFromStart - gracePeriod : 0;
          }
        }

        // Recompute early-leave and overtime.
        if (scheduledEnd.isNotEmpty) {
          final shiftEnd = _shiftEndOnClockInDate(
            clockInDate: effectiveClockIn,
            scheduledStart: scheduledStart,
            scheduledEnd: scheduledEnd,
          );
          if (shiftEnd != null) {
            final diffFromEnd =
                effectiveClockOut.difference(shiftEnd).inMinutes;
            if (diffFromEnd < 0) {
              recomputedEarlyLeaveMinutes = diffFromEnd.abs();
              recomputedOvertimeMinutes = 0;
            } else if (diffFromEnd > overtimeTrigger) {
              recomputedOvertimeMinutes = diffFromEnd - overtimeTrigger;
              recomputedEarlyLeaveMinutes = 0;
            } else {
              recomputedEarlyLeaveMinutes = 0;
              recomputedOvertimeMinutes = 0;
            }
          }
        }
      }

      // ── Build update payload ────────────────────────────────────────────────
      final updates = <String, dynamic>{
        'status':
            recomputedSuspicious ? 'suspicious' : newStatus ?? 'regularized',
        'regularizedBy': managerId,
        'regularizedAt': FieldValue.serverTimestamp(),
        'isSuspicious': recomputedSuspicious,
      };

      if (normalizedNewClockIn != null) {
        updates['clockIn'] = Timestamp.fromDate(normalizedNewClockIn);
      }
      if (normalizedNewClockOut != null) {
        updates['clockOut'] = Timestamp.fromDate(normalizedNewClockOut);
      }
      if (recomputedHours != null) {
        updates['totalHoursWorked'] = recomputedHours;
      }
      if (recomputedLateMinutes != null) {
        updates['lateMinutes'] = recomputedLateMinutes;
      }
      if (recomputedEarlyLeaveMinutes != null) {
        updates['earlyLeaveMinutes'] = recomputedEarlyLeaveMinutes;
      }
      if (recomputedOvertimeMinutes != null) {
        updates['overtimeMinutes'] = recomputedOvertimeMinutes;
      }
      if (newNote != null && newNote.isNotEmpty) updates['note'] = newNote;
      if (newScheduledStart != null) {
        updates['scheduledStart'] = newScheduledStart;
      }
      if (newScheduledEnd != null) {
        updates['scheduledEnd'] = newScheduledEnd;
      }

      transaction.update(docRef, updates);

      // ── Immutable audit sub-document ────────────────────────────────────────
      final auditRef = docRef.collection('audit_trail').doc();
      transaction.set(auditRef, {
        'changedBy': managerId,
        'changedAt': FieldValue.serverTimestamp(),
        'reason': reason,
        'originalValues': {
          'clockIn': original['clockIn'],
          'clockOut': original['clockOut'],
          'status': original['status'],
          'note': original['note'],
          'lateMinutes': original['lateMinutes'],
          'earlyLeaveMinutes': original['earlyLeaveMinutes'],
          'overtimeMinutes': original['overtimeMinutes'],
          'totalHoursWorked': original['totalHoursWorked'],
        },
        'newValues': updates,
      });
    });
  }

  // ---------------------------------------------------------------------------
  // AUTO-ABSENT (called by AttendanceAutoAbsentService)
  // ---------------------------------------------------------------------------

  /// Mark an employee as absent for today if no record exists.
  Future<bool> markAbsent({
    required String staffId,
    required String staffEmail,
    required String staffName,
    required List<String> branchIds,
    required String scheduledStart,
    required String scheduledEnd,
    required String shiftId,
    required int autoAbsentAfterMinutes,
    DateTime? attendanceDate,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'mark attendance absent');
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) {
      throw Exception('Attendance record must be assigned to a branch.');
    }
    if (!_isValidClockTime(scheduledStart) ||
        !_isValidClockTime(scheduledEnd)) {
      throw Exception('Scheduled shift time is invalid.');
    }
    final targetDate =
        attendanceDate != null ? _dateString(attendanceDate) : _todayString();
    final attendanceDocId = _attendanceDocId(staffId, targetDate);

    if (!await ConnectionUtils.hasInternetConnection()) {
      final docRef = _db.collection('attendance').doc(attendanceDocId);
      final cached = await _cachedDoc(docRef);
      if (cached.exists) {
        _assertAttendanceNotPayrollLocked(
          cached.data() as Map<String, dynamic>? ?? {},
          action: 'queue absent marking',
        );
        return false;
      }

      final opId = await OfflineAttendanceQueue.queueOperation(
        type: 'attendance.mark_absent',
        branchIds: normalizedBranchIds,
        createdBy: 'system_auto',
        description: 'Mark $staffName absent',
        idempotencyKey: 'mark_absent_${_safeDocIdSegment(staffId)}_$targetDate',
        payload: {
          'attendanceDocId': attendanceDocId,
          'staffId': staffId,
          'staffEmail': staffEmail,
          'staffName': staffName,
          'branchIds': normalizedBranchIds,
          'scheduledStart': scheduledStart,
          'scheduledEnd': scheduledEnd,
          'shiftId': shiftId,
          'autoAbsentAfterMinutes': autoAbsentAfterMinutes,
          'attendanceDate': attendanceDate,
        },
      );

      final nowTs = Timestamp.fromDate(TimeUtils.nowQatar());
      await docRef.set({
        'staffId': staffId,
        'staffEmail': staffEmail,
        'staffName': staffName,
        'branchIds': normalizedBranchIds,
        'date': targetDate,
        'clockIn': null,
        'clockOut': null,
        'status': 'absent',
        'lateMinutes': 0,
        'earlyLeaveMinutes': 0,
        'overtimeMinutes': 0,
        'totalHoursWorked': 0.0,
        'scheduledStart': scheduledStart,
        'scheduledEnd': scheduledEnd,
        'shiftId': shiftId,
        'isApproved': true,
        'approvedBy': 'system_auto',
        'note':
            'Auto-marked absent: no clock-in after $autoAbsentAfterMinutes min.',
        'createdAt': nowTs,
        'isAutoAbsent': true,
        'offlineCreated': true,
        'offlineSyncStatus': 'pending_upload',
        'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
      }, SetOptions(merge: true));
      return true;
    }

    // [C-1 FIX] Wrap the check-then-write inside a Firestore transaction to
    // eliminate the TOCTOU race condition. Previously, a concurrent clock-in
    // between the pre-flight query and the .set() call could be overwritten
    // with 'absent'. The transaction serialises both reads and the write.
    bool wasAbsentMarked = false;
    await _db.runTransaction((transaction) async {
      final targetRef = _db.collection('attendance').doc(attendanceDocId);
      final snap = await transaction.get(targetRef);

      if (snap.exists) {
        // A record already exists — could be a clock-in, a leave record, etc.
        // Do NOT overwrite it. Check payroll lock and bail.
        final existingData = HrSafety.map(snap.data());
        _assertAttendanceNotPayrollLocked(
          existingData,
          action: 'mark absent',
        );
        // Already has a record for this shift/date — idempotent.
        wasAbsentMarked = false;
        return;
      }

      // No record exists — safe to create the absent record.
      transaction.set(targetRef, {
        'staffId': staffId,
        'staffEmail': staffEmail,
        'staffName': staffName,
        'branchIds': normalizedBranchIds,
        'date': targetDate,
        'clockIn': null,
        'clockOut': null,
        'status': 'absent',
        'lateMinutes': 0,
        'earlyLeaveMinutes': 0,
        'overtimeMinutes': 0,
        'totalHoursWorked': 0.0,
        'scheduledStart': scheduledStart,
        'scheduledEnd': scheduledEnd,
        'shiftId': shiftId,
        'isApproved': true,
        'approvedBy': 'system_auto',
        'note':
            'Auto-marked absent: no clock-in after $autoAbsentAfterMinutes min.',
        'createdAt': FieldValue.serverTimestamp(),
        'isAutoAbsent': true,
      });
      wasAbsentMarked = true;
    });
    return wasAbsentMarked;
  }

  // ---------------------------------------------------------------------------
  // METRICS (computed from live data)
  // ---------------------------------------------------------------------------

  /// Get total active staff count for given branches.
  Stream<int> getTotalActiveStaffCount(List<String> branchIds) {
    final filterBranchIds = _normalizeBranchIds(branchIds);
    final query = _db.collection('staff').where('isActive', isEqualTo: true);
    return _shareStream(BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      operation: 'StaffService.getTotalActiveStaffCount',
    ).map((snap) => snap.docs.where((doc) {
          final data = doc.data();
          return !_isDevAdminData(data) &&
              (filterBranchIds.isEmpty ||
                  _hasBranchOverlap(data['branchIds'], filterBranchIds));
        }).length));
  }

  /// Get total staff count (active + inactive).
  Stream<int> getTotalStaffCount(List<String> branchIds) {
    final filterBranchIds = _normalizeBranchIds(branchIds);
    final query = _db.collection('staff');
    return _shareStream(BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      operation: 'StaffService.getTotalStaffCount',
    ).map((snap) => snap.docs.where((doc) {
          final data = doc.data();
          return !_isDevAdminData(data) &&
              (filterBranchIds.isEmpty ||
                  _hasBranchOverlap(data['branchIds'], filterBranchIds));
        }).length));
  }

  /// Get count of staff clocked in today (clockOut == null = active session).
  Stream<int> getClockedInTodayCount(
      {String? selectedBranchId, List<String>? branchIds}) {
    final today = _todayString();
    final filterBranchIds =
        selectedBranchId != null && selectedBranchId.isNotEmpty
            ? _normalizeBranchIds([selectedBranchId])
            : _normalizeBranchIds(branchIds ?? const []);
    // Firestore does not support isNull queries — fetch all today's records
    // and count the ones where clockOut is still null (active session).
    final query = _db.collection('attendance').where('date', isEqualTo: today);

    return _shareStream(BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      operation: 'StaffService.getClockedInTodayCount',
    ).map((snap) => snap.docs.where((d) {
          final data = d.data();
          final matchesBranch = filterBranchIds.isEmpty ||
              _hasBranchOverlap(data['branchIds'], filterBranchIds);
          return matchesBranch &&
              data['clockIn'] != null &&
              data['clockOut'] == null;
        }).length));
  }

  /// Get total attendance count for today — includes staff who have clocked out.
  Stream<int> getTotalAttendanceToday(
      {String? selectedBranchId, List<String>? branchIds}) {
    final today = _todayString();
    final filterBranchIds =
        selectedBranchId != null && selectedBranchId.isNotEmpty
            ? _normalizeBranchIds([selectedBranchId])
            : _normalizeBranchIds(branchIds ?? const []);
    final query = _db.collection('attendance').where('date', isEqualTo: today);

    return _shareStream(BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      operation: 'StaffService.getTotalAttendanceToday',
    ).map((snap) => snap.docs.where((doc) {
          final data = doc.data();
          return filterBranchIds.isEmpty ||
              _hasBranchOverlap(data['branchIds'], filterBranchIds);
        }).length));
  }

  /// Get today's shift count.
  Stream<int> getTodayShiftCount(
      {String? selectedBranchId, List<String>? branchIds}) {
    final todayDow = TimeUtils.nowQatar().weekday; // 1=Mon, 7=Sun
    final filterBranchIds =
        selectedBranchId != null && selectedBranchId.isNotEmpty
            ? _normalizeBranchIds([selectedBranchId])
            : _normalizeBranchIds(branchIds ?? const []);
    final query = _db
        .collection('shifts')
        .where('dayOfWeek', isEqualTo: todayDow)
        .where('isOff', isEqualTo: false);

    return _shareStream(BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      operation: 'StaffService.getTodayShiftCount',
    ).map((snap) => snap.docs.where((doc) {
          final data = doc.data();
          return filterBranchIds.isEmpty ||
              _hasBranchOverlap(data['branchIds'], filterBranchIds);
        }).length));
  }

  // ---------------------------------------------------------------------------
  // DRIVERS (from 'staff' collection with staffType == 'driver')
  // ---------------------------------------------------------------------------

  Stream<QuerySnapshot> getDriversStream({
    required List<String> branchIds,
    String? selectedBranchId,
  }) {
    final filterBranchIds = _scopeBranchIds(
      selectedBranchId: selectedBranchId,
      branchIds: branchIds,
    );
    final query =
        _db.collection('staff').where('staffType', isEqualTo: 'driver');
    return _shareStream(BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query.orderBy('name'),
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      filter: (doc) => !_isDevAdminData(doc.data()),
      sort: _sortByName,
      operation: 'StaffService.getDriversStream',
    ));
  }

  /// Get count of active (online/on_delivery) drivers.
  Stream<int> getActiveDriverCount(List<String> branchIds) {
    final filterBranchIds = _normalizeBranchIds(branchIds);
    final query = _db
        .collection('staff')
        .where('staffType', isEqualTo: 'driver')
        .where('status', whereIn: ['online', 'on_delivery']);
    return _shareStream(BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      operation: 'StaffService.getActiveDriverCount',
    ).map((snap) => snap.docs.where((doc) {
          final data = doc.data();
          return filterBranchIds.isEmpty ||
              _hasBranchOverlap(data['branchIds'], filterBranchIds);
        }).length));
  }

  /// Get total driver count for given branches.
  Stream<int> getTotalDriverCount(List<String> branchIds) {
    final filterBranchIds = _normalizeBranchIds(branchIds);
    final query =
        _db.collection('staff').where('staffType', isEqualTo: 'driver');
    return _shareStream(BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      operation: 'StaffService.getTotalDriverCount',
    ).map((snap) => snap.docs.where((doc) {
          final data = doc.data();
          return filterBranchIds.isEmpty ||
              _hasBranchOverlap(data['branchIds'], filterBranchIds);
        }).length));
  }

  // ---------------------------------------------------------------------------
  // HELPERS
  // ---------------------------------------------------------------------------

  int _sortByName(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b,
  ) {
    final an = (a.data()['name'] ?? a.data()['staffName'] ?? a.id)
        .toString()
        .toLowerCase();
    final bn = (b.data()['name'] ?? b.data()['staffName'] ?? b.id)
        .toString()
        .toLowerCase();
    return an.compareTo(bn);
  }

  int _sortShiftDocs(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b,
  ) {
    final an = (a.data()['staffName'] ?? a.data()['name'] ?? a.id)
        .toString()
        .toLowerCase();
    final bn = (b.data()['staffName'] ?? b.data()['name'] ?? b.id)
        .toString()
        .toLowerCase();
    final nameCompare = an.compareTo(bn);
    if (nameCompare != 0) return nameCompare;
    final ad = (a.data()['dayOfWeek'] as num?)?.toInt() ?? 99;
    final bd = (b.data()['dayOfWeek'] as num?)?.toInt() ?? 99;
    return ad.compareTo(bd);
  }

  int _sortAttendanceByClockInDesc(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b,
  ) {
    return _timestampMs(b.data()['clockIn'])
        .compareTo(_timestampMs(a.data()['clockIn']));
  }

  int _sortAttendanceByDateDesc(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b,
  ) {
    final dateCompare = (b.data()['date'] ?? '')
        .toString()
        .compareTo((a.data()['date'] ?? '').toString());
    if (dateCompare != 0) return dateCompare;
    return _sortAttendanceByClockInDesc(a, b);
  }

  int _timestampMs(dynamic value) {
    if (value is Timestamp) return value.millisecondsSinceEpoch;
    if (value is DateTime) return value.millisecondsSinceEpoch;
    if (value is num) return value.toInt();
    return 0;
  }

  Future<DocumentSnapshot> _cachedDoc(DocumentReference ref) async {
    try {
      return await ref.get(const GetOptions(source: Source.cache));
    } catch (_) {
      return ref.get();
    }
  }

  Future<Map<String, dynamic>> _getAttendanceConfigCached() async {
    try {
      final doc = await _db
          .collection('attendance_config')
          .doc('default')
          .get(const GetOptions(source: Source.cache));
      if (doc.exists) return Map<String, dynamic>.from(doc.data() as Map);
    } catch (_) {
      // Fall through to hard-coded defaults. Offline attendance must keep moving.
    }
    return {
      'grace_period_minutes': 10,
      'early_arrival_minutes': 15,
      'overtime_trigger_minutes': 10,
      'auto_absent_after_minutes': 30,
      'very_late_threshold_minutes': 60,
      'allow_unscheduled': true,
      'max_hours_per_day': 16,
    };
  }

  Future<_ResolvedClockInSchedule> _resolveClockInSchedule({
    required String staffId,
    required List<String> branchIds,
    required DateTime clockInAt,
    String? scheduledStart,
    String? scheduledEnd,
    String? shiftId,
    required int earlyWindowMinutes,
    required int maxLateMinutes,
    bool useCache = false,
  }) async {
    final cleanStart = scheduledStart?.trim() ?? '';
    final cleanEnd = scheduledEnd?.trim() ?? '';
    if (cleanStart.isNotEmpty) {
      final startDate = _attendanceDateForProvidedSchedule(
        clockInAt: clockInAt,
        scheduledStart: cleanStart,
        scheduledEnd: cleanEnd,
        earlyWindowMinutes: earlyWindowMinutes,
        maxLateMinutes: maxLateMinutes,
      );
      return _ResolvedClockInSchedule(
        scheduledStart: cleanStart,
        scheduledEnd: cleanEnd,
        shiftId: shiftId,
        attendanceDate: _dateString(startDate),
        shiftStart: _timeOnDate(startDate, cleanStart),
      );
    }

    final shift = useCache
        ? await _findCachedShiftForClockIn(
            staffId: staffId,
            branchIds: branchIds,
            clockInAt: clockInAt,
            earlyWindowMinutes: earlyWindowMinutes,
            maxLateMinutes: maxLateMinutes,
          )
        : await _findShiftForClockIn(
            staffId: staffId,
            branchIds: branchIds,
            clockInAt: clockInAt,
            earlyWindowMinutes: earlyWindowMinutes,
            maxLateMinutes: maxLateMinutes,
          );
    if (shift == null) {
      return _ResolvedClockInSchedule(
        attendanceDate: _dateString(clockInAt),
      );
    }

    final start = (shift['startTime'] ?? '').toString();
    final end = (shift['endTime'] ?? '').toString();
    final dayOfWeek =
        (shift['dayOfWeek'] as num?)?.toInt() ?? clockInAt.weekday;
    final startDate = _dateForWeekdayOnOrBefore(clockInAt, dayOfWeek);
    return _ResolvedClockInSchedule(
      scheduledStart: start,
      scheduledEnd: end,
      shiftId: (shift['_docId'] ?? shift['id'])?.toString(),
      attendanceDate: _dateString(startDate),
      shiftStart: _timeOnDate(startDate, start),
    );
  }

  Future<Map<String, dynamic>?> _findShiftForClockIn({
    required String staffId,
    required List<String> branchIds,
    required DateTime clockInAt,
    required int earlyWindowMinutes,
    required int maxLateMinutes,
  }) async {
    final weekdays = <int>{
      clockInAt.weekday,
      _previousWeekday(clockInAt.weekday),
    }.toList();
    final snap = await _getQueryWithIndexLogging(
      _db
          .collection('shifts')
          .where('staffId', isEqualTo: staffId)
          .where('dayOfWeek', whereIn: weekdays)
          .where('isOff', isEqualTo: false),
      'StaffService.clockIn.shiftLookup',
    );
    return _selectBestShiftForClockIn(
      snap.docs.map((doc) => {...doc.data(), '_docId': doc.id}),
      branchIds: branchIds,
      clockInAt: clockInAt,
      earlyWindowMinutes: earlyWindowMinutes,
      maxLateMinutes: maxLateMinutes,
    );
  }

  Future<Map<String, dynamic>?> _findCachedShiftForClockIn({
    required String staffId,
    required List<String> branchIds,
    required DateTime clockInAt,
    required int earlyWindowMinutes,
    required int maxLateMinutes,
  }) async {
    try {
      final weekdays = <int>{
        clockInAt.weekday,
        _previousWeekday(clockInAt.weekday),
      }.toList();
      final snap = await _db
          .collection('shifts')
          .where('staffId', isEqualTo: staffId)
          .where('dayOfWeek', whereIn: weekdays)
          .where('isOff', isEqualTo: false)
          .get(const GetOptions(source: Source.cache));
      return _selectBestShiftForClockIn(
        snap.docs.map((doc) => {...doc.data(), '_docId': doc.id}),
        branchIds: branchIds,
        clockInAt: clockInAt,
        earlyWindowMinutes: earlyWindowMinutes,
        maxLateMinutes: maxLateMinutes,
      );
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic>? _selectBestShiftForClockIn(
    Iterable<Map<String, dynamic>> shifts, {
    required List<String> branchIds,
    required DateTime clockInAt,
    required int earlyWindowMinutes,
    required int maxLateMinutes,
  }) {
    final candidates = <_ShiftCandidate>[];
    for (final shift in shifts) {
      if (!_hasBranchOverlap(shift['branchIds'], branchIds)) continue;
      final dayOfWeek = (shift['dayOfWeek'] as num?)?.toInt();
      final startTime = (shift['startTime'] ?? '').toString();
      final endTime = (shift['endTime'] ?? '').toString();
      if (dayOfWeek == null || !_isValidClockTime(startTime)) continue;
      if (endTime.isNotEmpty && !_isValidClockTime(endTime)) continue;

      final startDate = _dateForWeekdayOnOrBefore(clockInAt, dayOfWeek);
      final shiftStart = _timeOnDate(startDate, startTime);
      if (shiftStart == null) continue;
      final shiftEnd = endTime.isEmpty
          ? null
          : _shiftEndOnClockInDate(
              clockInDate: shiftStart,
              scheduledStart: startTime,
              scheduledEnd: endTime,
            );

      final isPreviousDay = _dateStringStatic(startDate) !=
          _dateStringStatic(DateTime(
            clockInAt.year,
            clockInAt.month,
            clockInAt.day,
          ));
      if (isPreviousDay && !isOvernightShift(startTime, endTime)) {
        continue;
      }
      if (isPreviousDay &&
          shiftEnd != null &&
          clockInAt.isAfter(
            shiftEnd.add(Duration(minutes: maxLateMinutes + 120)),
          )) {
        continue;
      }

      final score = _clockInShiftScore(
        clockInAt: clockInAt,
        shiftStart: shiftStart,
        shiftEnd: shiftEnd,
        earlyWindowMinutes: earlyWindowMinutes,
      );
      candidates.add(_ShiftCandidate(shift: shift, score: score));
    }
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) {
      final scoreCompare = a.score.compareTo(b.score);
      if (scoreCompare != 0) return scoreCompare;
      final aTs = a.shift['lastUpdated'];
      final bTs = b.shift['lastUpdated'];
      if (aTs == null && bTs == null) return 0;
      if (aTs == null) return 1;
      if (bTs == null) return -1;
      if (aTs is Timestamp && bTs is Timestamp) return bTs.compareTo(aTs);
      return 0;
    });
    return candidates.first.shift;
  }

  static int _clockInShiftScore({
    required DateTime clockInAt,
    required DateTime shiftStart,
    required DateTime? shiftEnd,
    required int earlyWindowMinutes,
  }) {
    if (shiftEnd != null &&
        !clockInAt.isBefore(shiftStart) &&
        !clockInAt.isAfter(shiftEnd)) {
      return 0;
    }
    final minutesFromStart = clockInAt.difference(shiftStart).inMinutes;
    if (minutesFromStart < 0) {
      final earlyBy = minutesFromStart.abs();
      final reasonableEarly = earlyWindowMinutes + 120;
      return earlyBy <= reasonableEarly ? earlyBy : 100000 + earlyBy;
    }
    if (shiftEnd != null && clockInAt.isAfter(shiftEnd)) {
      return 50000 + clockInAt.difference(shiftEnd).inMinutes;
    }
    return minutesFromStart;
  }

  static DateTime _attendanceDateForProvidedSchedule({
    required DateTime clockInAt,
    required String scheduledStart,
    required String scheduledEnd,
    required int earlyWindowMinutes,
    required int maxLateMinutes,
  }) {
    final todayStart = _timeOnDate(clockInAt, scheduledStart);
    if (todayStart == null ||
        scheduledEnd.isEmpty ||
        !isOvernightShift(scheduledStart, scheduledEnd)) {
      return DateTime(clockInAt.year, clockInAt.month, clockInAt.day);
    }

    final previousStart = todayStart.subtract(const Duration(days: 1));
    final previousEnd = _shiftEndOnClockInDate(
      clockInDate: previousStart,
      scheduledStart: scheduledStart,
      scheduledEnd: scheduledEnd,
    );
    if (previousEnd != null &&
        !clockInAt.isBefore(previousStart) &&
        !clockInAt.isAfter(
          previousEnd.add(Duration(minutes: maxLateMinutes + 120)),
        )) {
      return previousStart;
    }

    final minutesBeforeTodayStart = todayStart.difference(clockInAt).inMinutes;
    if (minutesBeforeTodayStart > earlyWindowMinutes + 120 &&
        previousEnd != null &&
        !clockInAt.isAfter(previousEnd.add(const Duration(hours: 2)))) {
      return previousStart;
    }
    return DateTime(clockInAt.year, clockInAt.month, clockInAt.day);
  }

  static DateTime _dateForWeekdayOnOrBefore(DateTime reference, int weekday) {
    var diff = reference.weekday - weekday;
    if (diff < 0) diff += 7;
    final date = DateTime(reference.year, reference.month, reference.day);
    return date.subtract(Duration(days: diff));
  }

  static int _previousWeekday(int weekday) => weekday == 1 ? 7 : weekday - 1;

  static String _dateStringStatic(DateTime date) {
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  static List<String> _scopeBranchIds({
    String? selectedBranchId,
    Iterable<String> branchIds = const [],
  }) {
    final selected = selectedBranchId?.trim() ?? '';
    if (selected.isNotEmpty) return [selected];
    return _normalizeBranchIds(branchIds);
  }

  static int _configInt(
    Map<String, dynamic> cfg,
    String key,
    int fallback, {
    required int min,
    required int max,
  }) {
    final raw = cfg[key];
    final parsed =
        raw is num ? raw.toInt() : int.tryParse(raw?.toString() ?? '');
    final value = parsed ?? fallback;
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  static void _validateShiftInputs({
    required int dayOfWeek,
    required String startTime,
    required String endTime,
    required bool isOff,
  }) {
    if (dayOfWeek < 1 || dayOfWeek > 7) {
      throw Exception('Shift day must be between Monday and Sunday.');
    }
    if (!isOff &&
        (!_isValidClockTime(startTime) || !_isValidClockTime(endTime))) {
      throw Exception('Shift times must use valid 24-hour HH:MM format.');
    }
  }

  static List<int>? _parseClockTime(String? time) {
    final value = time?.trim() ?? '';
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value);
    if (match == null) return null;
    final hour = int.tryParse(match.group(1)!);
    final minute = int.tryParse(match.group(2)!);
    if (hour == null || minute == null) return null;
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
    return [hour, minute];
  }

  static bool _isValidClockTime(String? time) => _parseClockTime(time) != null;

  static DateTime? _timeOnDate(DateTime baseDate, String? time) {
    final parts = _parseClockTime(time);
    if (parts == null) return null;
    return DateTime(
      baseDate.year,
      baseDate.month,
      baseDate.day,
      parts[0],
      parts[1],
    );
  }

  static DateTime? _shiftEndOnClockInDate({
    required DateTime clockInDate,
    required String scheduledStart,
    required String scheduledEnd,
  }) {
    DateTime? shiftEnd = _timeOnDate(clockInDate, scheduledEnd);
    if (shiftEnd == null) return null;

    final shiftStart = _timeOnDate(clockInDate, scheduledStart);
    if (shiftStart != null && shiftEnd.isBefore(shiftStart)) {
      shiftEnd = shiftEnd.add(const Duration(days: 1));
    }
    return shiftEnd;
  }

  static DateTime _attendanceDateFromRecord(Map<String, dynamic> record) {
    final date = record['date'] as String? ?? '';
    final parts = date.split('-');
    if (parts.length == 3) {
      final year = int.tryParse(parts[0]);
      final month = int.tryParse(parts[1]);
      final day = int.tryParse(parts[2]);
      if (year != null && month != null && day != null) {
        return DateTime(year, month, day);
      }
    }
    final clockIn = record['clockIn'];
    if (clockIn is Timestamp) return clockIn.toDate();
    final clockOut = record['clockOut'];
    if (clockOut is Timestamp) return clockOut.toDate();
    return TimeUtils.nowQatar();
  }

  static DateTime? _normalizeClockEditToDate(
    DateTime? editedTime,
    DateTime attendanceDate,
  ) {
    if (editedTime == null) return null;
    return DateTime(
      attendanceDate.year,
      attendanceDate.month,
      attendanceDate.day,
      editedTime.hour,
      editedTime.minute,
      editedTime.second,
      editedTime.millisecond,
      editedTime.microsecond,
    );
  }

  /// Returns a [_NetworkTimeResult] with the current Qatar time and a flag
  /// indicating whether the time came from a device-clock fallback (NTP failed).
  /// [BUG-9 FIX] Callers should store [isDeviceFallback] on the attendance doc
  /// so managers can review records written with potentially tampered device clocks.
  Future<_NetworkTimeResult> _getNetworkTimeQatar() async {
    try {
      final res = await http
          .get(Uri.parse('https://worldtimeapi.org/api/timezone/Asia/Qatar'))
          .timeout(const Duration(seconds: 3));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final datetimeStr = data['datetime'] as String?;
        if (datetimeStr != null) {
          return _NetworkTimeResult(DateTime.parse(datetimeStr),
              isDeviceFallback: false);
        }
      }
    } catch (e) {
      debugPrint(
          '⚠️ [StaffService] Network time check failed, falling back to device clock: $e');
    }
    return _NetworkTimeResult(TimeUtils.nowQatar(), isDeviceFallback: true);
  }

  Future<void> _assertAttendanceFeatureEnabled({required String action}) {
    return HrSafety.requireAttendanceEnabled(_db, action: action);
  }

  static String _attendanceDocId(String staffId, String date) {
    return 'attendance_${_safeDocIdSegment(staffId)}_$date';
  }

  static String _safeDocIdSegment(String value) {
    final sanitized = value
        .trim()
        .replaceAll('/', '_')
        .replaceAll(RegExp(r'[^A-Za-z0-9@._-]'), '_');
    return sanitized.isEmpty ? 'unknown' : sanitized;
  }

  static List<String> _normalizeBranchIds(Iterable<String> branchIds) {
    return branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  static double _doubleFromValue(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
    }
    return 0.0;
  }

  static Map<String, dynamic> _buildCompensationHistory({
    required String staffId,
    required String staffEmail,
    required String staffName,
    required double salary,
    double? previousSalary,
    required List<String> branchIds,
    required String changedBy,
    required String reason,
  }) {
    return {
      'staffId': staffId,
      'staffEmail': staffEmail,
      'staffName': staffName,
      'salary': salary,
      'monthlySalary': salary,
      if (previousSalary != null) 'previousSalary': previousSalary,
      'branchIds': branchIds,
      'changedBy': changedBy,
      'reason': reason,
      'effective_at': FieldValue.serverTimestamp(),
      'created_at': FieldValue.serverTimestamp(),
    };
  }

  static bool _hasBranchOverlap(dynamic rawBranchIds, List<String> filter) {
    if (filter.isEmpty) return true;
    if (rawBranchIds is! List) return false;
    final docBranchIds =
        _normalizeBranchIds(rawBranchIds.map((id) => id.toString()));
    return docBranchIds.any(filter.contains);
  }

  String _todayString() {
    final now = TimeUtils.nowQatar();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  String _dateString(DateTime date) {
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  /// Returns `true` if [time] represents an overnight end (i.e., `endTime` is
  /// earlier in the day than `startTime`, meaning the shift crosses midnight).
  static bool isOvernightShift(String startTime, String endTime) {
    final start = _parseClockTime(startTime);
    final end = _parseClockTime(endTime);
    if (start == null || end == null) return false;
    final startMinutes = start[0] * 60 + start[1];
    final endMinutes = end[0] * 60 + end[1];
    return endMinutes < startMinutes;
  }
}

// ---------------------------------------------------------------------------
// PRIVATE HELPER CLASSES
// ---------------------------------------------------------------------------

/// [BUG-9] Wraps the result of the NTP time lookup so the clock-in code can
/// persist an audit flag when the network time was unavailable and the device
/// clock was used as a fallback.
class _NetworkTimeResult {
  final DateTime time;
  final bool isDeviceFallback;
  const _NetworkTimeResult(this.time, {required this.isDeviceFallback});
}

class _ResolvedClockInSchedule {
  final String? scheduledStart;
  final String? scheduledEnd;
  final String? shiftId;
  final String attendanceDate;
  final DateTime? shiftStart;

  const _ResolvedClockInSchedule({
    this.scheduledStart,
    this.scheduledEnd,
    this.shiftId,
    required this.attendanceDate,
    this.shiftStart,
  });

  bool get hasSchedule => scheduledStart != null && scheduledStart!.isNotEmpty;
}

class _ShiftCandidate {
  final Map<String, dynamic> shift;
  final int score;

  const _ShiftCandidate({
    required this.shift,
    required this.score,
  });
}
