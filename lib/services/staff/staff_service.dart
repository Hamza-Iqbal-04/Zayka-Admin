import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:rxdart/rxdart.dart';
import 'package:timezone/timezone.dart' as tz;
import '../../Widgets/TimeUtils.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../utils/app_logger.dart';
import '../core/branch_query_snapshot_helper.dart';
import '../firestore_index_logger.dart';
import 'attendance_mutation_service.dart';
import 'hr_safety.dart';
import 'offline_attendance_queue.dart';

/// Centralized service for all Staff Management operations.
/// Handles staff CRUD, shift scheduling, attendance tracking, and metrics.
class StaffService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final AttendanceMutationService? _mutationService;

  StaffService({AttendanceMutationService? mutationService})
      : _mutationService = mutationService;

  AttendanceMutationService get _effectiveMutationService =>
      _mutationService ?? AttendanceMutationService();

  static bool _isBusinessLogicError(dynamic error) {
    if (error == null) return false;
    final text = error.toString().toLowerCase();
    return text.contains('already clocked in') ||
        text.contains('already clocked out') ||
        text.contains('already has a completed attendance record') ||
        text.contains('approved leave') ||
        text.contains('not scheduled') ||
        text.contains('locked by payroll') ||
        text.contains('payroll-locked') ||
        text.contains('clock-in blocked by geofence') ||
        text.contains('geofence: you are') ||
        text.contains('attendance record must be assigned to a branch');
  }

  static bool _isNetworkOrConnectionError(dynamic error) {
    if (error == null) return false;
    // Business logic errors should never be treated as offline fallbacks.
    if (_isBusinessLogicError(error)) return false;

    // Never fall back to offline queue/client writes on auth, permission,
    // validation, or precondition errors.
    if (error is FirebaseException) {
      const networkCodes = <String>{
        'unavailable',
        'deadline-exceeded',
        'aborted',
        'resource-exhausted',
      };
      return networkCodes.contains(error.code.toLowerCase());
    }
    if (error is TimeoutException) return true;

    final text = error.toString().toLowerCase();
    const deniedTokens = <String>[
      'permission-denied',
      'permission denied',
      'unauthenticated',
      'unauthorized',
      'invalid-argument',
      'failed-precondition',
      'already-exists',
      'not-found',
      'out-of-range',
    ];
    if (deniedTokens.any(text.contains)) return false;

    const networkTokens = <String>[
      'unavailable',
      'deadline-exceeded',
      'network-request-failed',
      'network error',
      'socketexception',
      'failed host lookup',
      'connection refused',
      'connection reset',
      'connection closed',
      'timed out',
      'timeoutexception',
      'client is offline',
      'offline',
      'xmlhttprequest error',
      'failed to fetch',
      'err_internet_disconnected',
    ];
    return networkTokens.any(text.contains);
  }

  static String displayError(dynamic error) {
    if (error == null) return 'An unexpected error occurred.';

    var raw = error.toString().trim();
    while (raw.startsWith('Exception: ')) {
      raw = raw.substring('Exception: '.length).trim();
    }

    // Try extracting underlying message property if available
    try {
      final msg = (error as dynamic).message;
      if (msg != null && msg.toString().trim().isNotEmpty) {
        final msgStr = msg.toString().trim();
        if (!msgStr.toLowerCase().contains('converted future') &&
            !msgStr.toLowerCase().contains('[object')) {
          raw = msgStr;
        }
      }
    } catch (_) {}

    // Check FirebaseException
    if (error is FirebaseException) {
      if (error.code == 'permission-denied') {
        return 'Permission denied: Your account does not have permission to perform this attendance action.';
      }
      if (error.code == 'failed-precondition' ||
          (error.message?.contains('index') ?? false)) {
        return 'Attendance database setup is finalizing. Please retry in a few seconds.';
      }
      if (error.code == 'unavailable' ||
          error.code == 'deadline-exceeded') {
        return 'Network connection is unstable. Please check your Wi-Fi and retry.';
      }
      if (error.message != null && error.message!.trim().isNotEmpty) {
        raw = error.message!.trim();
      }
    }

    // Strip converted future and JS runtime wrappers
    final convertedRegex = RegExp(
      r'^(?:Exception:\s*)?(?:Dart\s+exception\s+thrown\s+from\s+converted\s+Future[:\s]*)',
      caseSensitive: false,
    );
    if (convertedRegex.hasMatch(raw)) {
      raw = raw.replaceFirst(convertedRegex, '').trim();
      while (raw.startsWith('Exception: ')) {
        raw = raw.substring('Exception: '.length).trim();
      }
      if (RegExp(r'^[\s.,;:\-_]+$').hasMatch(raw)) {
        raw = '';
      }
    }

    // If FirebaseFunctionsException pattern exists in raw text, extract the human message
    final fnMatch = RegExp(
      r'FirebaseFunctionsException\([^,]+,\s*[^,]+,\s*(.*?)\)',
      caseSensitive: false,
    ).firstMatch(raw);
    if (fnMatch != null && fnMatch.group(1) != null) {
      final innerMsg = fnMatch.group(1)!.trim();
      if (innerMsg.isNotEmpty && innerMsg != 'null') {
        raw = innerMsg;
      }
    }

    while (raw.startsWith('Exception: ')) {
      raw = raw.substring('Exception: '.length).trim();
    }

    final normalized = raw.toLowerCase();

    // Check business logic phrases
    if (normalized.contains('approved leave record') ||
        normalized.contains('approved_leave') ||
        normalized.contains('leave quota corruption')) {
      return 'Staff member has an approved leave request on this date. Cancel or regularize the leave request before recording attendance.';
    }
    if (normalized.contains('already has a completed attendance record') ||
        normalized.contains('already clocked out')) {
      return 'This staff member already clocked out for this attendance date. To change the time or status, open Attendance and regularize the existing record.';
    }
    if (normalized.contains('already clocked in')) {
      return 'This staff member is already clocked in.';
    }
    if (normalized.contains('open attendance session')) {
      return '$raw Please clock out or force-close the old session before starting another one.';
    }
    if (normalized.contains('not scheduled to work today') ||
        normalized.contains('not scheduled')) {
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
      return 'No branch is assigned or selected for this attendance action.';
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
    if (normalized.contains('geofence')) {
      return raw;
    }

    // Safety guard against ugly runtime strings ever reaching users
    if (normalized.contains('converted future') ||
        normalized.contains('dart exception') ||
        normalized.contains('legacyjavascriptobject') ||
        normalized.contains('javascript') ||
        normalized.contains('nullrejectionexception') ||
        normalized.contains('[object') ||
        raw.isEmpty ||
        RegExp(r'^[\s.,;:\-_]+$').hasMatch(raw)) {
      return 'Unable to complete attendance action due to a temporary connection or service interruption. Please check your connection and retry.';
    }

    return raw;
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
    await ConnectionUtils.requireOnline(action: 'add staff member');
    final docRef = _db.collection('staff').doc(_safeDocIdSegment(email));
    final existing = await docRef.get();

    if (existing.exists) {
      throw Exception('Staff member with email "$email" already exists.');
    }

    final hasSalary = data.containsKey('salary');
    final salary = hasSalary ? _doubleFromValue(data['salary']) : 0.0;

    final Map<String, dynamic> staffData = {
      if (data['uid'] != null && data['uid'].toString().trim().isNotEmpty)
        'uid': data['uid'].toString().trim(),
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
    await ConnectionUtils.requireOnline(action: 'update staff member');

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
      'assignedBranchIds': FieldValue.delete(),
      'branchId': FieldValue.delete(),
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
    await ConnectionUtils.requireOnline(action: 'deactivate staff member');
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
    await ConnectionUtils.requireOnline(action: 'delete staff member');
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
    await ConnectionUtils.requireOnline(action: 'add shift');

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
    await ConnectionUtils.requireOnline(action: 'delete shift');
    await _db.collection('shifts').doc(shiftId).delete();
  }

  /// Update a shift.
  Future<void> updateShift(String shiftId, Map<String, dynamic> data) async {
    await _assertAttendanceFeatureEnabled(action: 'update shifts');
    await ConnectionUtils.requireOnline(action: 'update shift');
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
    try {
      final doc =
          await _db.collection('attendance_config').doc('default').get();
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
    } catch (e) {
      debugPrint(
          'ℹ️ [StaffService.getAttendanceConfig] Fetch failed ($e), falling back to cached config.');
      return _getAttendanceConfigCached();
    }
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
    double? latitude,
    double? longitude,
    double? accuracy,
  }) async {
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

    // Optional GPS Geofence validation
    Map<String, dynamic>? locationAudit;
    if (latitude != null && longitude != null && normalizedBranchIds.isNotEmpty) {
      try {
        DocumentSnapshot? branchDoc = await _cachedDoc(
            _db.collection('Branch').doc(normalizedBranchIds.first));
        if (branchDoc == null || !branchDoc.exists) {
          branchDoc = await _cachedDoc(
              _db.collection('branches').doc(normalizedBranchIds.first));
        }
        if (branchDoc != null && branchDoc.exists) {
          final branchData = branchDoc.data() as Map<String, dynamic>? ?? {};
          final geofenceRadius =
              (branchData['geofenceRadius'] as num?)?.toDouble() ?? 100.0;
          final geofenceGraceBand =
              (branchData['geofenceGraceBand'] as num?)?.toDouble() ?? 50.0;
          final maxGpsAccuracy =
              (branchData['maxGpsAccuracy'] as num?)?.toDouble() ?? 50.0;
          final validationMode =
              branchData['attendanceValidationMode']?.toString() ?? 'flexible';

          final address = branchData['address'] as Map<String, dynamic>? ?? {};
          final geoPoint = address['geolocation'];
          double? branchLat;
          double? branchLng;
          if (geoPoint is GeoPoint) {
            branchLat = geoPoint.latitude;
            branchLng = geoPoint.longitude;
          } else if (geoPoint is Map) {
            branchLat = (geoPoint['latitude'] as num?)?.toDouble();
            branchLng = (geoPoint['longitude'] as num?)?.toDouble();
          }

          if (branchLat != null &&
              branchLng != null &&
              (branchLat != 0.0 || branchLng != 0.0)) {
            final distanceMeters = _calculateDistanceMeters(
              latitude,
              longitude,
              branchLat,
              branchLng,
            );
            final allowedRadius = geofenceRadius + geofenceGraceBand;
            final isInside = distanceMeters <= allowedRadius;
            final isAccuracyOk =
                accuracy == null || accuracy <= (maxGpsAccuracy * 2);

            locationAudit = {
              'lat': latitude,
              'lng': longitude,
              'accuracy': accuracy,
              'distanceMeters': distanceMeters.round(),
              'allowedRadiusMeters': allowedRadius.round(),
              'isInsideGeofence': isInside,
              'accuracyOk': isAccuracyOk,
              'validatedAt': FieldValue.serverTimestamp(),
            };

            if (!isInside &&
                (validationMode == 'strict_geofence' ||
                    validationMode == 'strict')) {
              throw Exception(
                'Clock-in blocked by geofence: You are ${distanceMeters.round()}m away from the branch (maximum allowed: ${allowedRadius.round()}m).',
              );
            }
          }
        }
      } catch (e) {
        if (e.toString().contains('Clock-in blocked by geofence')) rethrow;
        debugPrint('⚠️ [Geofence] Validation bypassed due to error: $e');
      }
    }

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
        latitude: latitude,
        longitude: longitude,
        accuracy: accuracy,
        locationAudit: locationAudit,
      );
      return;
    }

    try {
      await _assertAttendanceFeatureEnabled(action: 'clock in');
      // Guard: any previous open session must be closed before a new clock-in.
      List<QueryDocumentSnapshot<Map<String, dynamic>>> activeOpenSessions = [];
      try {
        final openSessions = await _db
            .collection('attendance')
            .where('staffId', isEqualTo: staffId)
            .where('clockOut', isNull: true)
            .get();
        activeOpenSessions = openSessions.docs.where((d) {
          final data = d.data();
          final status = data['status'] as String? ?? '';
          return data['clockIn'] != null &&
              status != 'absent' &&
              status != 'rejected';
        }).toList();
      } catch (e) {
        debugPrint(
            'ℹ️ [StaffService.clockIn] Compound openSessions query fallback: $e');
        try {
          final fallbackSnap = await _db
              .collection('attendance')
              .where('staffId', isEqualTo: staffId)
              .limit(25)
              .get();
          activeOpenSessions = fallbackSnap.docs.where((d) {
            final data = d.data();
            final status = data['status'] as String? ?? '';
            return data['clockOut'] == null &&
                data['clockIn'] != null &&
                status != 'absent' &&
                status != 'rejected';
          }).toList();
        } catch (fallbackErr) {
          debugPrint(
              '⚠️ [StaffService.clockIn] openSessions fallback failed: $fallbackErr');
        }
      }

      if (activeOpenSessions.isNotEmpty) {
        final openDoc = activeOpenSessions.first;
        final openData = openDoc.data();
        final openDate = openData['date'] as String? ?? 'a prior date';
        if (openDate == _dateString(now)) {
          throw Exception('$staffName is already clocked in.');
        }
        // Check whether the open session from yesterday is still inside an active overnight shift
        final openClockIn = HrSafety.date(openData['activeClockIn'] ?? openData['clockIn']);
        final openStart = (openData['scheduledStart'] as String?) ?? '';
        final openEnd = (openData['scheduledEnd'] as String?) ?? '';
        final openShiftEnd = (openClockIn != null && openEnd.isNotEmpty)
            ? _shiftEndOnClockInDate(
                clockInDate: openClockIn,
                scheduledStart: openStart,
                scheduledEnd: openEnd,
              )
            : null;
        final stillInOvernightWindow = openShiftEnd != null &&
            now.isBefore(openShiftEnd.add(const Duration(minutes: 180)));
        if (stillInOvernightWindow) {
          throw Exception('$staffName is already clocked in on an active overnight shift.');
        }
        // Resolve stale session from prior date inline instead of throwing and blocking the employee
        await _autoClockOutStaleSessionInline(staleDoc: openDoc, now: now);
      }

      if (overrideClockInTime == null && (_mutationService != null || !kDebugMode)) {
        final primaryBranch = normalizedBranchIds.isNotEmpty ? normalizedBranchIds.first : '';
        try {
          await _effectiveMutationService.clockIn(
            staffId: staffId,
            branchId: primaryBranch,
            latitude: latitude,
            longitude: longitude,
            accuracy: accuracy,
          );
          return;
        } catch (e) {
          if (!_isNetworkOrConnectionError(e)) {
            throw Exception(StaffService.displayError(e));
          }
          debugPrint('ℹ️ [StaffService.clockIn] Cloud function offline fallback: $e');
        }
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
      final allowUnscheduled = (cfg['allow_unscheduled'] ??
              cfg['allow_unscheduled_clock_in']) as bool? ??
          true;
      final allowSplitShifts = cfg['allow_split_shifts'] as bool? ?? true;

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
        bool isSplitShift = false;
        if (existingDoc.exists) {
          final existingData = existingDoc.data() ?? {};
          final status = existingData['status'] as String? ?? '';
          final hasClockIn = existingData['clockIn'] != null;
          final hasClockOut = existingData['clockOut'] != null;
          _assertAttendanceNotPayrollLocked(
            existingData,
            action: 'clock in again for that date',
          );

          // [P0 FIX: Approved Leave Collision & Quota Theft Guard]
          if (status == 'approved_leave' || status == 'unpaid_leave') {
            throw Exception(
                '$staffName has an approved leave record ($status) for $attendanceDate. Clock-in is blocked to prevent leave quota corruption. Please cancel or regularize the leave request before clocking in.');
          }

          if (hasClockIn &&
              !hasClockOut &&
              status != 'absent' &&
              status != 'rejected') {
            throw Exception('$staffName is already clocked in.');
          }

          // [P0 FIX: Multi-Session / Split Shifts Support]
          if (hasClockIn && hasClockOut && status != 'rejected') {
            if (!allowSplitShifts) {
              throw Exception(
                  '$staffName already has a completed attendance record for $attendanceDate. Please regularize that record instead of creating another one.');
            }
            isSplitShift = true;
          }
        }

        String status;
        int lateMinutes = 0;

        if (!schedule.hasSchedule) {
          if (!allowUnscheduled) {
            throw Exception(
                '$staffName is not scheduled to work today. Clock-in blocked by policy.');
          }
          status = 'unscheduled_present';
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
        }

        final clockInTs = overrideClockInTime != null
            ? Timestamp.fromDate(overrideClockInTime)
            : FieldValue.serverTimestamp();
        final sessionClockInTs = overrideClockInTime != null
            ? Timestamp.fromDate(overrideClockInTime)
            : Timestamp.fromDate(now);

        if (isSplitShift) {
          final existingData = existingDoc.data() ?? {};
          List<Map<String, dynamic>> sessions = [];
          if (existingData['sessions'] != null &&
              existingData['sessions'] is List) {
            sessions = (existingData['sessions'] as List)
                .map((s) => Map<String, dynamic>.from(s as Map))
                .toList();
          } else {
            sessions.add({
              'sessionIndex': 1,
              'clockIn': existingData['clockIn'] ?? sessionClockInTs,
              'clockOut': existingData['clockOut'],
              'totalHoursWorked':
                  (existingData['totalHoursWorked'] as num?)?.toDouble() ?? 0.0,
              'lateMinutes': existingData['lateMinutes'] ?? 0,
              'earlyLeaveMinutes': existingData['earlyLeaveMinutes'] ?? 0,
              'overtimeMinutes': existingData['overtimeMinutes'] ?? 0,
              'status': existingData['status'] ?? 'present',
              'shiftId': existingData['shiftId'],
              'scheduledStart': existingData['scheduledStart'] ?? '',
              'scheduledEnd': existingData['scheduledEnd'] ?? '',
              'breaks': existingData['breaks'] ?? [],
            });
          }

          final newSessionIndex = sessions.length + 1;
          sessions.add({
            'sessionIndex': newSessionIndex,
            'clockIn': sessionClockInTs,
            'clockOut': null,
            'totalHoursWorked': 0.0,
            'lateMinutes': lateMinutes,
            'earlyLeaveMinutes': 0,
            'overtimeMinutes': 0,
            'status': status,
            'shiftId': schedule.shiftId,
            'scheduledStart': schedule.scheduledStart ?? '',
            'scheduledEnd': schedule.scheduledEnd ?? '',
            'breaks': [],
            'branchIds': normalizedBranchIds,
            'branchId': normalizedBranchIds.isNotEmpty ? normalizedBranchIds.first : '',
          });

          transaction.update(targetRef, {
            'clockOut': null, // Marks as actively clocked in
            'status': status,
            'isSplitShift': true,
            if (normalizedBranchIds.isNotEmpty)
              'branchIds': FieldValue.arrayUnion(normalizedBranchIds),
            'activeSessionIndex': newSessionIndex,
            'activeClockIn': clockInTs,
            'sessions': sessions,
            'isOnBreak': false,
            'currentBreakStart': FieldValue.delete(),
            'currentBreakType': FieldValue.delete(),
            'lastUpdated': FieldValue.serverTimestamp(),
            if (schedule.shiftId != null) 'activeShiftId': schedule.shiftId,
            if (schedule.scheduledStart != null)
              'activeScheduledStart': schedule.scheduledStart,
            if (schedule.scheduledEnd != null)
              'activeScheduledEnd': schedule.scheduledEnd,
            if (locationAudit != null) 'lastClockInLocation': locationAudit,
          });
          return;
        }

        final attendanceData = <String, dynamic>{
          'staffId': staffId,
          'staffEmail': staffEmail,
          'staffName': staffName,
          'branchIds': normalizedBranchIds,
          'date': attendanceDate,
          'clockIn': clockInTs,
          'clockOut': null,
          'status': status,
          'lateMinutes': lateMinutes,
          'earlyLeaveMinutes': 0,
          'overtimeMinutes': 0,
          'totalHoursWorked': 0.0,
          'scheduledStart': schedule.scheduledStart ?? '',
          'scheduledEnd': schedule.scheduledEnd ?? '',
          'shiftId': schedule.shiftId,
          'isApproved': false,
          'approvedBy': null,
          'note': '',
          'isAutoAbsent': false,
          'isOnBreak': false,
          'breaks': <Map<String, dynamic>>[],
          'totalBreakMinutes': 0,
          'sessions': [
            {
              'sessionIndex': 1,
              'clockIn': sessionClockInTs,
              'clockOut': null,
              'totalHoursWorked': 0.0,
              'lateMinutes': lateMinutes,
              'earlyLeaveMinutes': 0,
              'overtimeMinutes': 0,
              'status': status,
              'shiftId': schedule.shiftId,
              'scheduledStart': schedule.scheduledStart ?? '',
              'scheduledEnd': schedule.scheduledEnd ?? '',
              'breaks': [],
            }
          ],
          if (locationAudit != null) 'clockInLocation': locationAudit,
          if (locationAudit != null && locationAudit['isInsideGeofence'] == false)
            'geofenceWarning': true,
          // [BUG-9 FIX] Flag records where device clock was used as fallback.
          if (clockInIsDeviceFallback) 'clockInSourceIsDeviceFallback': true,
        };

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
    } catch (e) {
      if (_isNetworkOrConnectionError(e)) {
        AppLogger.warn(
            '⚠️ [StaffService.clockIn] Online clock-in failed ($e). Seamlessly falling back to offline attendance queue.');
        try {
          await _clockInOffline(
            staffId: staffId,
            staffEmail: staffEmail,
            staffName: staffName,
            branchIds: normalizedBranchIds,
            scheduledStart: scheduledStart,
            scheduledEnd: scheduledEnd,
            shiftId: shiftId,
            clockInAt: now,
            latitude: latitude,
            longitude: longitude,
            accuracy: accuracy,
            locationAudit: locationAudit,
          );
          return;
        } catch (offlineErr) {
          if (_isBusinessLogicError(offlineErr)) {
            throw Exception(StaffService.displayError(offlineErr));
          }
          AppLogger.warn(
              '⚠️ [StaffService.clockIn] Standard offline fallback failed ($offlineErr), executing guaranteed local queue.');
          await _forceOfflineQueueClockIn(
            staffId: staffId,
            staffEmail: staffEmail,
            staffName: staffName,
            branchIds: normalizedBranchIds,
            scheduledStart: scheduledStart,
            scheduledEnd: scheduledEnd,
            shiftId: shiftId,
            clockInAt: now,
            latitude: latitude,
            longitude: longitude,
            accuracy: accuracy,
            locationAudit: locationAudit,
          );
          return;
        }
      }
      throw Exception(StaffService.displayError(e));
    }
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
    double? latitude,
    double? longitude,
    double? accuracy,
    Map<String, dynamic>? locationAudit,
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
    final allowUnscheduled = (cfg['allow_unscheduled'] ??
            cfg['allow_unscheduled_clock_in']) as bool? ??
        true;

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
    final existing = await _cachedDoc(docRef, allowOnline: false);
    if (existing != null && existing.exists) {
      final data = existing.data() as Map<String, dynamic>? ?? {};
      _assertAttendanceNotPayrollLocked(
        data,
        action: 'queue clock-in for that date',
      );
      final status = data['status'] as String? ?? '';
      if (status == 'approved_leave' || status == 'unpaid_leave') {
        throw Exception(
            '$staffName has an approved leave record ($status) for $attendanceDate. Clock-in is blocked to prevent leave quota corruption.');
      }
      if (data['clockIn'] != null && data['clockOut'] == null) {
        throw Exception('$staffName is already clocked in.');
      }
      final allowSplitShifts = cfg['allow_split_shifts'] as bool? ?? true;
      if (data['clockIn'] != null &&
          data['clockOut'] != null &&
          status != 'rejected' &&
          !allowSplitShifts) {
        throw Exception(
            '$staffName already has a completed attendance record for $attendanceDate. Please regularize that record instead of creating another one.');
      }
    }

    // [C-3 FIX] Scan cached docs for any open session from a prior date and
    // auto-close it inline — mirrors the online path's stale-session resolution.
    try {
      final openSessionQuery = _db
          .collection('attendance')
          .where('staffId', isEqualTo: staffId);
      QuerySnapshot? openSnap;
      try {
        openSnap = await openSessionQuery.get(
            const GetOptions(source: Source.cache));
      } catch (_) {
        openSnap = null;
      }
      if (openSnap != null) {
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
            try {
              await staleRef.set({
                'clockOut': Timestamp.fromDate(autoClockOut),
                'status': 'auto_closed',
                'isSuspicious': true,
                'note':
                    'Auto force-closed offline: stale session from $openDate resolved during new clock-in.',
                'lastUpdated': Timestamp.fromDate(clockInAt),
                'offlineUpdated': true,
                'offlineSyncStatus': 'pending_upload',
              }, SetOptions(merge: true)).timeout(const Duration(milliseconds: 1500));
              debugPrint(
                  '🔒 [OfflineClockIn] Auto-closed stale session ${openDoc.id} for $staffName');
            } catch (_) {}
          }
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
      isApproved = false;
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
        if (locationAudit != null) 'locationAudit': locationAudit,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
        if (accuracy != null) 'accuracy': accuracy,
      },
    );

    final nowTs = Timestamp.fromDate(clockInAt);
    try {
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
        'sessions': [
          {
            'sessionIndex': 1,
            'clockIn': nowTs,
            'clockOut': null,
            'totalHoursWorked': 0.0,
            'lateMinutes': lateMinutes,
            'earlyLeaveMinutes': 0,
            'overtimeMinutes': 0,
            'status': status,
            'shiftId': schedule.shiftId,
            'scheduledStart': schedule.scheduledStart ?? '',
            'scheduledEnd': schedule.scheduledEnd ?? '',
            'breaks': [],
          }
        ],
        'createdAt': nowTs,
        'lastUpdated': nowTs,
        'offlineCreated': true,
        'offlineSyncStatus': 'pending_upload',
        'offlineClientClockIn': nowTs,
        'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
        if (locationAudit != null) 'clockInLocation': locationAudit,
      }, SetOptions(merge: true)).timeout(const Duration(milliseconds: 1500));
    } catch (e) {
      debugPrint('ℹ️ [OfflineClockIn] Direct doc write non-fatal: $e');
    }
  }

  /// Emergency local queue fallback for clock-in: ensures punch is never lost
  /// even if Firestore caching or rules fail.
  Future<void> _forceOfflineQueueClockIn({
    required String staffId,
    required String staffEmail,
    required String staffName,
    required List<String> branchIds,
    String? scheduledStart,
    String? scheduledEnd,
    String? shiftId,
    required DateTime clockInAt,
    double? latitude,
    double? longitude,
    double? accuracy,
    Map<String, dynamic>? locationAudit,
  }) async {
    final attendanceDate = _dateString(clockInAt);
    final docId = _attendanceDocId(staffId, attendanceDate);
    final nowTs = Timestamp.fromDate(clockInAt);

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
        'scheduledStart': scheduledStart ?? '',
        'scheduledEnd': scheduledEnd ?? '',
        'shiftId': shiftId,
        'clockInAt': clockInAt,
        'date': attendanceDate,
        if (locationAudit != null) 'locationAudit': locationAudit,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
        if (accuracy != null) 'accuracy': accuracy,
      },
    );

    try {
      await _db.collection('attendance').doc(docId).set({
        'staffId': staffId,
        'staffEmail': staffEmail,
        'staffName': staffName,
        'branchIds': branchIds,
        'date': attendanceDate,
        'clockIn': nowTs,
        'clockOut': null,
        'status': 'present',
        'lateMinutes': 0,
        'earlyLeaveMinutes': 0,
        'overtimeMinutes': 0,
        'totalHoursWorked': 0.0,
        'scheduledStart': scheduledStart ?? '',
        'scheduledEnd': scheduledEnd ?? '',
        'shiftId': shiftId,
        'isApproved': false,
        'approvedBy': null,
        'note': '',
        'isAutoAbsent': false,
        'sessions': [
          {
            'sessionIndex': 1,
            'clockIn': nowTs,
            'clockOut': null,
            'totalHoursWorked': 0.0,
            'lateMinutes': 0,
            'earlyLeaveMinutes': 0,
            'overtimeMinutes': 0,
            'status': 'present',
            'shiftId': shiftId,
            'scheduledStart': scheduledStart ?? '',
            'scheduledEnd': scheduledEnd ?? '',
            'breaks': [],
          }
        ],
        'createdAt': nowTs,
        'lastUpdated': nowTs,
        'offlineCreated': true,
        'offlineSyncStatus': 'pending_upload',
        'offlineClientClockIn': nowTs,
        'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
        if (locationAudit != null) 'clockInLocation': locationAudit,
      }, SetOptions(merge: true)).timeout(const Duration(milliseconds: 1500));
    } catch (_) {}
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
    bool isAutoClose = false,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await _clockOutOffline(
        attendanceDocId,
        notes: notes,
        overrideClockOutTime: overrideClockOutTime,
        isAutoClose: isAutoClose,
      );
      return;
    }

    try {
      await _assertAttendanceFeatureEnabled(action: 'clock out');

      if (!isAutoClose &&
          overrideClockOutTime == null &&
          (_mutationService != null || !kDebugMode)) {
        try {
          await _effectiveMutationService.clockOut(
            attendanceDocId: attendanceDocId,
            notes: notes,
          );
          return;
        } catch (e) {
          if (!_isNetworkOrConnectionError(e)) {
            throw Exception(StaffService.displayError(e));
          }
          debugPrint('ℹ️ [StaffService.clockOut] Cloud function offline fallback: $e');
        }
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
          isAutoClose: isAutoClose,
        );

        transaction.update(docRef, updateData);
      });
    } catch (e) {
      if (_isNetworkOrConnectionError(e)) {
        AppLogger.warn(
            '⚠️ [StaffService.clockOut] Online clock-out failed ($e). Seamlessly falling back to offline attendance queue.');
        try {
          await _clockOutOffline(
            attendanceDocId,
            notes: notes,
            overrideClockOutTime: overrideClockOutTime,
            isAutoClose: isAutoClose,
          );
          return;
        } catch (offlineErr) {
          if (_isBusinessLogicError(offlineErr)) {
            throw Exception(StaffService.displayError(offlineErr));
          }
          await _forceOfflineQueueClockOut(
            attendanceDocId,
            notes: notes,
            overrideClockOutTime: overrideClockOutTime,
            isAutoClose: isAutoClose,
          );
          return;
        }
      }
      throw Exception(StaffService.displayError(e));
    }
  }

  Future<void> _clockOutOffline(
    String attendanceDocId, {
    String? notes,
    DateTime? overrideClockOutTime,
    bool isAutoClose = false,
  }) async {
    final docRef = _db.collection('attendance').doc(attendanceDocId);
    final doc = await _cachedDoc(docRef, allowOnline: false);

    Map<String, dynamic> data = {};
    if (doc != null && doc.exists) {
      data = doc.data() as Map<String, dynamic>? ?? {};
      _assertAttendanceNotPayrollLocked(data, action: 'queue clock-out');
      if (data['clockOut'] != null) return;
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

    Map<String, dynamic> updateData = {};
    if (doc != null && doc.exists) {
      updateData = await _buildClockOutUpdateData(
        attendanceDocId: attendanceDocId,
        data: data,
        clockOutAt: clockOutAt,
        notes: notes,
        useServerTimestamp: false,
        isAutoClose: isAutoClose,
      );
    } else {
      updateData = {
        'clockOut': Timestamp.fromDate(clockOutAt),
        if (notes != null && notes.isNotEmpty) 'clockOutNote': notes,
      };
    }
    updateData.addAll({
      'offlineUpdated': true,
      'offlineSyncStatus': 'pending_upload',
      'offlineClientClockOut': Timestamp.fromDate(clockOutAt),
      'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
      'lastUpdated': Timestamp.fromDate(clockOutAt),
    });

    // Strip manager-protected fields from optimistic self offline write so
    // Firestore rules (canUpdateAttendanceDoc) do not reject it; the replay
    // through attendanceClockOut recomputes authoritative totals on the server.
    if (!isAutoClose) {
      for (final protectedKey in const [
        'isApproved',
        'approvedBy',
        'overtimeMinutes',
        'totalHoursWorked',
        'lateMinutes',
        'regularizedBy',
        'isSuspicious',
        'netHoursWorked',
      ]) {
        updateData.remove(protectedKey);
      }
    }

    try {
      await docRef.set(updateData, SetOptions(merge: true)).timeout(const Duration(milliseconds: 1500));
    } catch (e) {
      debugPrint('ℹ️ [OfflineClockOut] Direct doc write non-fatal: $e');
    }
  }

  Future<void> _forceOfflineQueueClockOut(
    String attendanceDocId, {
    String? notes,
    DateTime? overrideClockOutTime,
    bool isAutoClose = false,
  }) async {
    final clockOutAt = overrideClockOutTime ?? TimeUtils.nowQatar();
    final nowTs = Timestamp.fromDate(clockOutAt);
    final opId = await OfflineAttendanceQueue.queueOperation(
      type: 'attendance.clock_out',
      branchIds: const [],
      createdBy: '',
      description: 'Clock out $attendanceDocId',
      idempotencyKey: 'clock_out_$attendanceDocId',
      payload: {
        'attendanceDocId': attendanceDocId,
        'clockOutAt': clockOutAt,
        'notes': notes,
        'branchIds': const [],
      },
    );

    try {
      await _db.collection('attendance').doc(attendanceDocId).set({
        'clockOut': nowTs,
        if (isAutoClose) ...{
          'status': 'auto_closed',
          'isAutoClosed': true,
          'autoClosedAt': nowTs,
          'autoCloseReason': notes ?? 'Auto force-closed stale session.',
          'isSuspicious': true,
          'requiresReview': true,
        },
        if (notes != null && notes.isNotEmpty) 'clockOutNote': notes,
        'offlineUpdated': true,
        'offlineSyncStatus': 'pending_upload',
        'offlineClientClockOut': nowTs,
        'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
        'lastUpdated': nowTs,
      }, SetOptions(merge: true)).timeout(const Duration(milliseconds: 1500));
    } catch (_) {}
  }

  Future<Map<String, dynamic>> _buildClockOutUpdateData({
    required String attendanceDocId,
    required Map<String, dynamic> data,
    required DateTime clockOutAt,
    required String? notes,
    required bool useServerTimestamp,
    Map<String, dynamic>? attendanceConfig,
    bool isAutoClose = false,
  }) async {
    final clockInDt = HrSafety.date(data['clockIn']);
    final activeClockInDt = HrSafety.date(data['activeClockIn']) ?? clockInDt;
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

    // Auto-close break if staff clocked out while on break
    int additionalBreakMinutes = 0;
    List<Map<String, dynamic>> updatedBreaks = List<Map<String, dynamic>>.from(
      (data['breaks'] as List? ?? [])
          .map((b) => Map<String, dynamic>.from(b as Map)),
    );
    if (data['isOnBreak'] == true) {
      final breakStart = HrSafety.date(data['currentBreakStart']);
      if (breakStart != null) {
        additionalBreakMinutes =
            clockOutAt.difference(breakStart).inMinutes.clamp(0, 720);
        updatedBreaks.add({
          'start': data['currentBreakStart'],
          'end': Timestamp.fromDate(clockOutAt),
          'type': data['currentBreakType'] ?? 'meal',
          'durationMinutes': additionalBreakMinutes,
          'note': 'Auto-closed at clock-out',
        });
      }
    }
    final int totalBreakMinutes = updatedBreaks.fold<int>(
      0,
      (total, b) => total + ((b['durationMinutes'] as num? ?? 0).toInt()),
    );

    int sessionBreakMinutes = 0;
    if (activeClockInDt != null) {
      final sessionStartLimit =
          activeClockInDt.subtract(const Duration(minutes: 1));
      for (final b in updatedBreaks) {
        final bStart = HrSafety.date(b['start']);
        if (bStart != null && !bStart.isBefore(sessionStartLimit)) {
          sessionBreakMinutes += (b['durationMinutes'] as num? ?? 0).toInt();
        }
      }
    } else {
      sessionBreakMinutes = additionalBreakMinutes;
    }

    double activeSessionNetHours = 0.0;
    if (activeClockInDt != null) {
      final rawDiff = clockOutAt.difference(activeClockInDt);
      final rawHours = rawDiff.inSeconds / 3600.0;
      // Subtract unpaid break hours (Qatar Labor Law Article 73 compliance)
      final sessionBreakHours = sessionBreakMinutes / 60.0;
      final net = rawHours - sessionBreakHours;
      activeSessionNetHours = net < 0 ? 0.0 : net;
    }

    if (activeClockInDt != null && clockOutAt.isBefore(activeClockInDt)) {
      throw StateError(
          'Clock-out time cannot be earlier than clock-in time.');
    }

    int earlyLeaveMinutes = 0;
    int overtimeMinutes = 0;
    String updatedStatus = data['status'] as String? ?? 'present';
    if (scheduledEnd.isNotEmpty && activeClockInDt != null) {
      final clockInDate = activeClockInDt;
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
          // GATED BY ACTUAL HOURS WORKED:
          // A staff member cannot earn overtime if they arrived late and worked
          // fewer hours than their scheduled shift duration!
          final shiftStart = _shiftStartOnClockInDate(
            clockInDate: clockInDate,
            scheduledStart: scheduledStart,
            scheduledEnd: scheduledEnd,
          );
          if (shiftStart != null) {
            final scheduledDurationMinutes =
                shiftEnd.difference(shiftStart).inMinutes;
            final actualWorkedMinutes = (activeSessionNetHours * 60).round();
            final netExcessMinutes =
                actualWorkedMinutes - scheduledDurationMinutes;
            if (netExcessMinutes > 0) {
              overtimeMinutes =
                  math.min(diffFromEnd - overtimeTrigger, netExcessMinutes);
              updatedStatus = 'overtime';
            } else {
              overtimeMinutes = 0;
            }
          } else {
            overtimeMinutes = diffFromEnd - overtimeTrigger;
            updatedStatus = 'overtime';
          }
        }
      }
    }

    // Handle split-shift sessions reconciliation
    List<Map<String, dynamic>> updatedSessions = [];
    double cumulativeHoursWorked = activeSessionNetHours;
    if (data['sessions'] != null && data['sessions'] is List) {
      updatedSessions = (data['sessions'] as List)
          .map((s) => Map<String, dynamic>.from(s as Map))
          .toList();
      if (updatedSessions.isNotEmpty) {
        final lastSession = updatedSessions.last;
        lastSession['clockOut'] = Timestamp.fromDate(clockOutAt);
        lastSession['totalHoursWorked'] = activeSessionNetHours;
        lastSession['totalBreakMinutes'] = sessionBreakMinutes;
        lastSession['earlyLeaveMinutes'] = earlyLeaveMinutes;
        lastSession['overtimeMinutes'] = overtimeMinutes;
        lastSession['status'] = updatedStatus;

        // Sum cumulative hours across all completed sessions
        cumulativeHoursWorked = updatedSessions.fold<double>(
          0.0,
          (total, s) =>
              total + ((s['totalHoursWorked'] as num?)?.toDouble() ?? 0.0),
        );
      }
    }

    // Cumulative late, early leave, and overtime across all split-shift sessions
    int cumulativeOvertimeMinutes = updatedSessions.isNotEmpty
        ? updatedSessions.fold<int>(
            0,
            (total, s) => total + ((s['overtimeMinutes'] as num?)?.toInt() ?? 0),
          )
        : overtimeMinutes;
    int cumulativeEarlyLeaveMinutes = updatedSessions.isNotEmpty
        ? updatedSessions.fold<int>(
            0,
            (total, s) => total + ((s['earlyLeaveMinutes'] as num?)?.toInt() ?? 0),
          )
        : earlyLeaveMinutes;
    int cumulativeLateMinutes = updatedSessions.isNotEmpty
        ? updatedSessions.fold<int>(
            0,
            (total, s) => total + ((s['lateMinutes'] as num?)?.toInt() ?? 0),
          )
        : ((data['lateMinutes'] as num?)?.toInt() ?? 0);

    bool isSuspicious = false;
    double totalHoursWorked = cumulativeHoursWorked;
    if (cumulativeHoursWorked > maxHoursPerDay) {
      totalHoursWorked = maxHoursPerDay.toDouble();
      isSuspicious = true;
      cumulativeOvertimeMinutes = 0;
      debugPrint(
          '⚠️ [ClockOut] Session $attendanceDocId exceeded $maxHoursPerDay h '
          '(cumulative: ${cumulativeHoursWorked.toStringAsFixed(3)} h). Capped & flagged suspicious.');
    }

    final updateData = <String, dynamic>{
      'clockOut': useServerTimestamp
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(clockOutAt),
      'totalHoursWorked': totalHoursWorked,
      'earlyLeaveMinutes': cumulativeEarlyLeaveMinutes,
      'overtimeMinutes': cumulativeOvertimeMinutes,
      'lateMinutes': cumulativeLateMinutes,
      'status': isAutoClose
          ? 'auto_closed'
          : (isSuspicious ? 'suspicious' : updatedStatus),
      'isSuspicious': isSuspicious || isAutoClose,
      if (isAutoClose) ...{
        'isAutoClosed': true,
        'autoClosedAt': useServerTimestamp
            ? FieldValue.serverTimestamp()
            : Timestamp.fromDate(clockOutAt),
        'autoCloseReason':
            notes ?? 'Auto force-closed: session remained open past threshold.',
        'requiresReview': true,
      },
      'isOnBreak': false,
      'currentBreakStart': FieldValue.delete(),
      'currentBreakType': FieldValue.delete(),
      'currentBreakNote': FieldValue.delete(),
      'breaks': updatedBreaks,
      'totalBreakMinutes': totalBreakMinutes,
      'netHoursWorked': totalHoursWorked,
      if (updatedSessions.isNotEmpty) 'sessions': updatedSessions,
      'activeSessionIndex': FieldValue.delete(),
      'activeClockIn': FieldValue.delete(),
    };
    if (notes != null && notes.isNotEmpty) updateData['note'] = notes;
    return updateData;
  }

  // ---------------------------------------------------------------------------
  // BREAK TRACKING — Qatar Labor Law Article 73 Mandate
  // ---------------------------------------------------------------------------

  /// Starts an active break (meal, rest, prayer) for a clocked-in employee.
  Future<void> startBreak(
    String attendanceDocId, {
    String breakType = 'meal',
    String? note,
  }) async {
    final docRef = _db.collection('attendance').doc(attendanceDocId);

    if (!await ConnectionUtils.hasInternetConnection()) {
      await _startBreakOffline(
        attendanceDocId,
        breakType: breakType,
        note: note,
      );
      return;
    }

    try {
      await _assertAttendanceFeatureEnabled(action: 'start break');

      if (_mutationService != null || !kDebugMode) {
        try {
          await _effectiveMutationService.startBreak(
            attendanceDocId: attendanceDocId,
            breakType: breakType,
            note: note,
          );
          return;
        } catch (e) {
          if (e.toString().contains('locked by payroll') ||
              e.toString().contains('not found') ||
              e.toString().contains('authorized') ||
              e.toString().contains('already on break') ||
              e.toString().contains('not currently clocked in')) {
            throw Exception(StaffService.displayError(e));
          }
          debugPrint('ℹ️ [StaffService.startBreak] Cloud function fallback: $e');
        }
      }

      await _db.runTransaction((transaction) async {
        final doc = await transaction.get(docRef);
        if (!doc.exists) throw Exception('Attendance record not found.');

        final data = doc.data() as Map<String, dynamic>;
        _assertAttendanceNotPayrollLocked(data, action: 'start break');

        if (data['clockIn'] == null || data['clockOut'] != null) {
          throw Exception(
              'Cannot start a break: staff member is not currently clocked in.');
        }
        if (data['isOnBreak'] == true) {
          throw Exception(
              'Staff member is already on a break (${data['currentBreakType'] ?? 'break'}).');
        }

        transaction.update(docRef, {
          'isOnBreak': true,
          'currentBreakStart': FieldValue.serverTimestamp(),
          'currentBreakType': breakType,
          if (note != null && note.isNotEmpty) 'currentBreakNote': note,
          'lastUpdated': FieldValue.serverTimestamp(),
        });
      });
    } catch (e) {
      if (_isNetworkOrConnectionError(e)) {
        AppLogger.warn(
            '⚠️ [StaffService.startBreak] Online startBreak failed ($e). Seamlessly falling back to offline queue.');
        await _startBreakOffline(
          attendanceDocId,
          breakType: breakType,
          note: note,
        );
        return;
      }
      throw Exception(StaffService.displayError(e));
    }
  }

  Future<void> _startBreakOffline(
    String attendanceDocId, {
    String breakType = 'meal',
    String? note,
  }) async {
    final docRef = _db.collection('attendance').doc(attendanceDocId);
    final doc = await _cachedDoc(docRef, allowOnline: false);

    Map<String, dynamic> data = {};
    if (doc != null && doc.exists) {
      data = doc.data() as Map<String, dynamic>? ?? {};
      _assertAttendanceNotPayrollLocked(data, action: 'queue start break');

      if (data['clockIn'] == null || data['clockOut'] != null) {
        throw Exception(
            'Cannot start a break: staff member is not currently clocked in.');
      }
      if (data['isOnBreak'] == true) {
        throw Exception(
            'Staff member is already on a break (${data['currentBreakType'] ?? 'break'}).');
      }
    }

    final branchIds = _normalizeBranchIds(
      (data['branchIds'] as List? ?? const []).map((id) => id.toString()),
    );
    final now = TimeUtils.nowQatar();
    final nowTs = Timestamp.fromDate(now);

    final opId = await OfflineAttendanceQueue.queueOperation(
      type: 'attendance.start_break',
      branchIds: branchIds,
      createdBy: (data['staffEmail'] ?? '').toString(),
      description: 'Start break for ${data['staffName'] ?? attendanceDocId}',
      idempotencyKey:
          'start_break_${attendanceDocId}_${now.millisecondsSinceEpoch}',
      payload: {
        'attendanceDocId': attendanceDocId,
        'breakType': breakType,
        if (note != null && note.isNotEmpty) 'note': note,
        'breakStartAt': now,
      },
    );

    try {
      await docRef.set({
        'isOnBreak': true,
        'currentBreakStart': nowTs,
        'currentBreakType': breakType,
        if (note != null && note.isNotEmpty) 'currentBreakNote': note,
        'lastUpdated': nowTs,
        'offlineUpdated': true,
        'offlineSyncStatus': 'pending_upload',
        'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
      }, SetOptions(merge: true)).timeout(const Duration(milliseconds: 1500));
    } catch (e) {
      debugPrint('ℹ️ [OfflineStartBreak] Direct doc write non-fatal: $e');
    }
  }

  /// Ends the active break and records duration in minutes.
  Future<void> endBreak(String attendanceDocId) async {
    final docRef = _db.collection('attendance').doc(attendanceDocId);

    if (!await ConnectionUtils.hasInternetConnection()) {
      await _endBreakOffline(attendanceDocId);
      return;
    }

    try {
      await _assertAttendanceFeatureEnabled(action: 'end break');

      if (_mutationService != null || !kDebugMode) {
        try {
          await _effectiveMutationService.endBreak(
            attendanceDocId: attendanceDocId,
          );
          return;
        } catch (e) {
          if (e.toString().contains('locked by payroll') ||
              e.toString().contains('not found') ||
              e.toString().contains('authorized') ||
              e.toString().contains('not currently on a break')) {
            throw Exception(StaffService.displayError(e));
          }
          debugPrint('ℹ️ [StaffService.endBreak] Cloud function fallback: $e');
        }
      }

      await _db.runTransaction((transaction) async {
        final doc = await transaction.get(docRef);
        if (!doc.exists) throw Exception('Attendance record not found.');

        final data = doc.data() as Map<String, dynamic>;
        _assertAttendanceNotPayrollLocked(data, action: 'end break');

        if (data['isOnBreak'] != true) {
          throw Exception('Staff member is not currently on a break.');
        }

        final breakStart = HrSafety.date(data['currentBreakStart']);
        final now = TimeUtils.nowQatar();
        final durationMinutes = breakStart != null
            ? now.difference(breakStart).inMinutes.clamp(0, 720)
            : 0;

        final existingBreaks = List<Map<String, dynamic>>.from(
          (data['breaks'] as List? ?? [])
              .map((b) => Map<String, dynamic>.from(b as Map)),
        );

        existingBreaks.add({
          'start': data['currentBreakStart'] ?? Timestamp.fromDate(now),
          'end': Timestamp.fromDate(now),
          'type': data['currentBreakType'] ?? 'meal',
          'durationMinutes': durationMinutes,
          if (data['currentBreakNote'] != null) 'note': data['currentBreakNote'],
        });

        final totalBreakMinutes =
            (data['totalBreakMinutes'] as num? ?? 0).toInt() + durationMinutes;

        transaction.update(docRef, {
          'isOnBreak': false,
          'currentBreakStart': FieldValue.delete(),
          'currentBreakType': FieldValue.delete(),
          'currentBreakNote': FieldValue.delete(),
          'breaks': existingBreaks,
          'totalBreakMinutes': totalBreakMinutes,
          'lastUpdated': FieldValue.serverTimestamp(),
        });
      });
    } catch (e) {
      if (_isNetworkOrConnectionError(e)) {
        AppLogger.warn(
            '⚠️ [StaffService.endBreak] Online endBreak failed ($e). Seamlessly falling back to offline queue.');
        await _endBreakOffline(attendanceDocId);
        return;
      }
      throw Exception(StaffService.displayError(e));
    }
  }

  Future<void> _endBreakOffline(String attendanceDocId) async {
    final docRef = _db.collection('attendance').doc(attendanceDocId);
    final doc = await _cachedDoc(docRef, allowOnline: false);

    Map<String, dynamic> data = {};
    if (doc != null && doc.exists) {
      data = doc.data() as Map<String, dynamic>? ?? {};
      _assertAttendanceNotPayrollLocked(data, action: 'queue end break');

      if (data['isOnBreak'] != true) {
        throw Exception('Staff member is not currently on a break.');
      }
    }

    final breakStart = HrSafety.date(data['currentBreakStart']);
    final now = TimeUtils.nowQatar();
    final nowTs = Timestamp.fromDate(now);
    final durationMinutes = breakStart != null
        ? now.difference(breakStart).inMinutes.clamp(0, 720)
        : 0;

    final existingBreaks = List<Map<String, dynamic>>.from(
      (data['breaks'] as List? ?? [])
          .map((b) => Map<String, dynamic>.from(b as Map)),
    );

    existingBreaks.add({
      'start': data['currentBreakStart'] ?? nowTs,
      'end': nowTs,
      'type': data['currentBreakType'] ?? 'meal',
      'durationMinutes': durationMinutes,
      if (data['currentBreakNote'] != null) 'note': data['currentBreakNote'],
    });

    final totalBreakMinutes =
        (data['totalBreakMinutes'] as num? ?? 0).toInt() + durationMinutes;

    final branchIds = _normalizeBranchIds(
      (data['branchIds'] as List? ?? const []).map((id) => id.toString()),
    );

    final opId = await OfflineAttendanceQueue.queueOperation(
      type: 'attendance.end_break',
      branchIds: branchIds,
      createdBy: (data['staffEmail'] ?? '').toString(),
      description: 'End break for ${data['staffName'] ?? attendanceDocId}',
      idempotencyKey:
          'end_break_${attendanceDocId}_${now.millisecondsSinceEpoch}',
      payload: {
        'attendanceDocId': attendanceDocId,
        'breakEndAt': now,
      },
    );

    try {
      await docRef.set({
        'isOnBreak': false,
        'currentBreakStart': FieldValue.delete(),
        'currentBreakType': FieldValue.delete(),
        'currentBreakNote': FieldValue.delete(),
        'breaks': existingBreaks,
        'totalBreakMinutes': totalBreakMinutes,
        'lastUpdated': nowTs,
        'offlineUpdated': true,
        'offlineSyncStatus': 'pending_upload',
        'offlineClientOperationIds': FieldValue.arrayUnion([opId]),
      }, SetOptions(merge: true)).timeout(const Duration(milliseconds: 1500));
    } catch (e) {
      debugPrint('ℹ️ [OfflineEndBreak] Direct doc write non-fatal: $e');
    }
  }

  /// Calculates Haversine distance in meters between two GPS coordinates.
  static double _calculateDistanceMeters(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    const earthRadius = 6371000.0; // meters
    final dLat = (lat2 - lat1) * (math.pi / 180.0);
    final dLon = (lon2 - lon1) * (math.pi / 180.0);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * (math.pi / 180.0)) *
            math.cos(lat2 * (math.pi / 180.0)) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadius * c;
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

      final activeClockInDt = HrSafety.date(d['activeClockIn']) ?? clockInDt;
      if (scheduledEnd.isNotEmpty) {
        final scheduledClockOut = _shiftEndOnClockInDate(
          clockInDate: activeClockInDt,
          scheduledStart: scheduledStart,
          scheduledEnd: scheduledEnd,
        );
        if (scheduledClockOut != null && scheduledClockOut.isAfter(activeClockInDt)) {
          autoClockOut = scheduledClockOut;
          if (autoClockOut.isAfter(now)) {
            autoClockOut = now;
          }
        } else {
          autoClockOut = activeClockInDt.add(Duration(hours: maxOpenHours));
          if (autoClockOut.isAfter(now)) {
            autoClockOut = now;
          }
        }
      } else {
        autoClockOut = activeClockInDt.add(Duration(hours: maxOpenHours));
        if (autoClockOut.isAfter(now)) {
          autoClockOut = now;
        }
      }

      if (autoClockOut.isBefore(activeClockInDt)) {
        autoClockOut = activeClockInDt;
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
          isAutoClose: true,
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

    final activeClockInDt = HrSafety.date(d['activeClockIn']) ?? clockInDt;
    if (scheduledEnd.isNotEmpty) {
      final scheduledClockOut = _shiftEndOnClockInDate(
        clockInDate: activeClockInDt,
        scheduledStart: scheduledStart,
        scheduledEnd: scheduledEnd,
      );
      if (scheduledClockOut != null && scheduledClockOut.isAfter(activeClockInDt)) {
        autoClockOut = scheduledClockOut;
        if (autoClockOut.isAfter(now)) {
          autoClockOut = now;
        }
      } else {
        autoClockOut = activeClockInDt.add(const Duration(hours: 24));
        if (autoClockOut.isAfter(now)) {
          autoClockOut = now;
        }
      }
    } else {
      autoClockOut = activeClockInDt.add(const Duration(hours: 24));
      if (autoClockOut.isAfter(now)) {
        autoClockOut = now;
      }
    }

    if (autoClockOut.isBefore(activeClockInDt)) {
      autoClockOut = activeClockInDt;
    }

    debugPrint(
        '🔒 [AutoClose-Inline] Force-closing stale session ${staleDoc.id} inline.');
    try {
      await clockOut(
        staleDoc.id,
        notes: 'Auto force-closed inline: forgot to clock out yesterday.',
        overrideClockOutTime: autoClockOut,
        isAutoClose: true,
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
  Stream<QuerySnapshot> getTodayAttendanceStream({
    String? selectedBranchId,
    List<String>? branchIds,
    String? staffId,
    String? staffEmail,
  }) {
    final nowQat = TimeUtils.nowQatar();
    final today = _dateString(nowQat);
    final yesterday = _dateString(nowQat.subtract(const Duration(days: 1)));
    final filterBranchIds = _scopeBranchIds(
      selectedBranchId: selectedBranchId,
      branchIds: branchIds ?? const [],
    );

    if (staffId != null && staffId.trim().isNotEmpty) {
      final cleanId = staffId.trim();
      final cleanEmail = (staffEmail ?? '').trim().toLowerCase();
      final staffStreams = <Stream<QuerySnapshot>>[
        _db
            .collection('attendance')
            .where('staffId', isEqualTo: cleanId)
            .where('date', whereIn: [yesterday, today])
            .snapshots(),
        if (cleanEmail.isNotEmpty && cleanEmail != cleanId.toLowerCase())
          _db
              .collection('attendance')
              .where('staffEmail', isEqualTo: cleanEmail)
              .where('date', whereIn: [yesterday, today])
              .snapshots()
              .onErrorReturn(const SafeQuerySnapshot.empty()),
      ];

      final combined = staffStreams.length == 1
          ? staffStreams.first.map<QuerySnapshot>((snap) {
              final kept = snap.docs
                  .where((d) {
                    final m = d.data() as Map<String, dynamic>? ?? const {};
                    return m['date']?.toString() == today ||
                        (m['clockIn'] != null && m['clockOut'] == null);
                  })
                  .cast<QueryDocumentSnapshot<Map<String, dynamic>>>()
                  .toList()
                ..sort(_sortAttendanceByClockInDesc);
              return SafeQuerySnapshot(kept, null);
            })
          : Rx.combineLatestList<QuerySnapshot>(staffStreams)
              .map<QuerySnapshot>((snaps) {
              final byId =
                  <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
              for (final snap in snaps) {
                for (final doc in snap.docs) {
                  final m = doc.data() as Map<String, dynamic>? ?? const {};
                  if (m['date']?.toString() == today ||
                      (m['clockIn'] != null && m['clockOut'] == null)) {
                    byId[doc.id] =
                        doc as QueryDocumentSnapshot<Map<String, dynamic>>;
                  }
                }
              }
              final merged = byId.values.toList()
                ..sort(_sortAttendanceByClockInDesc);
              return SafeQuerySnapshot(merged, null);
            });

      return _shareStream(_withFirestoreIndexLogging(
        combined,
        'StaffService.getTodayAttendanceStream.staff',
      ));
    }

    // Run today & yesterday as separate queries so multi-branch arrayContainsAny
    // never collides with date whereIn (Firestore rejects two disjunctions).
    final todayQuery =
        _db.collection('attendance').where('date', isEqualTo: today);
    final yesterdayQuery =
        _db.collection('attendance').where('date', isEqualTo: yesterday);

    final todayStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: todayQuery,
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      sort: _sortAttendanceByClockInDesc,
      operation: 'StaffService.getTodayAttendanceStream.today',
    );
    final yesterdayOpenStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: yesterdayQuery,
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      filter: (doc) {
        final d = doc.data();
        return d['clockIn'] != null && d['clockOut'] == null;
      },
      sort: _sortAttendanceByClockInDesc,
      operation: 'StaffService.getTodayAttendanceStream.yesterdayOpen',
    ).onErrorReturn(const SafeQuerySnapshot.empty());

    return _shareStream(_withFirestoreIndexLogging(
      Rx.combineLatest2<QuerySnapshot<Map<String, dynamic>>,
          QuerySnapshot<Map<String, dynamic>>, QuerySnapshot>(
        todayStream,
        yesterdayOpenStream,
        (todaySnap, yestSnap) {
          final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
          for (final doc in yestSnap.docs) {
            byId[doc.id] = doc;
          }
          for (final doc in todaySnap.docs) {
            byId[doc.id] = doc;
          }
          final merged = byId.values.toList()
            ..sort(_sortAttendanceByClockInDesc);
          return SafeQuerySnapshot(merged, null);
        },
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

    final query = startStr == endStr
        ? _db.collection('attendance').where('date', isEqualTo: startStr)
        : _db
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
        .where('status', isEqualTo: 'unscheduled_present');

    return _shareStream(_withFirestoreIndexLogging(
      BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: query,
        branchIds: filterBranchIds,
        isSuperAdmin: filterBranchIds.isEmpty,
        filter: (doc) => doc.data()['isApproved'] != true,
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
    await ConnectionUtils.requireOnline(action: 'approve unscheduled attendance');

    if (_mutationService != null || !kDebugMode) {
      try {
        await _effectiveMutationService.approveUnscheduled(
          docId: docId,
          note: note,
        );
        return;
      } catch (e) {
        if (e.toString().contains('permission') ||
            e.toString().contains('locked by payroll')) {
          rethrow;
        }
        debugPrint('ℹ️ [StaffService.approveUnscheduledArrival] Fallback: $e');
      }
    }

    final docRef = _db.collection('attendance').doc(docId);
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
      final shiftStart = _shiftStartOnClockInDate(
        clockInDate: clockInDt,
        scheduledStart: retroShiftStart,
        scheduledEnd: retroShiftEnd ?? '',
      );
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
          final shiftStart = _shiftStartOnClockInDate(
            clockInDate: clockInDt,
            scheduledStart: retroShiftStart ?? '',
            scheduledEnd: retroShiftEnd,
          );
          if (shiftStart != null) {
            final scheduledDuration =
                shiftEnd.difference(shiftStart).inMinutes;
            final breakMins = (data['totalBreakMinutes'] as num?)?.toInt() ?? 0;
            final actualWorkedMinutes = (data['totalHoursWorked'] as num?) != null && (data['totalHoursWorked'] as num) > 0
                ? ((data['totalHoursWorked'] as num).toDouble() * 60).round()
                : math.max(0, clockOutDt.difference(clockInDt).inMinutes - breakMins);
            final netExcessMinutes = actualWorkedMinutes - scheduledDuration;
            if (netExcessMinutes > 0) {
              overtimeMinutes =
                  math.min(diffFromEnd - overtimeTrigger, netExcessMinutes);
              approvedStatus = 'overtime';
            } else {
              overtimeMinutes = 0;
            }
          } else {
            overtimeMinutes = diffFromEnd - overtimeTrigger;
            approvedStatus = 'overtime';
          }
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
    await ConnectionUtils.requireOnline(action: 'reject unscheduled attendance');

    if (_mutationService != null || !kDebugMode) {
      try {
        await _effectiveMutationService.rejectUnscheduled(
          docId: docId,
          reason: rejectedBy,
        );
        return;
      } catch (e) {
        if (e.toString().contains('permission') ||
            e.toString().contains('locked by payroll')) {
          rethrow;
        }
        debugPrint('ℹ️ [StaffService.rejectUnscheduledArrival] Fallback: $e');
      }
    }

    final docRef = _db.collection('attendance').doc(docId);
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
    await ConnectionUtils.requireOnline(action: 'approve attendance record');

    if (_mutationService != null || !kDebugMode) {
      try {
        await _effectiveMutationService.approveUnscheduled(
          docId: docId,
          note: approvedBy != null ? 'Approved by $approvedBy' : null,
        );
        return;
      } catch (e) {
        if (e.toString().contains('permission') ||
            e.toString().contains('locked by payroll')) {
          rethrow;
        }
        debugPrint('ℹ️ [StaffService.approveAttendanceRecord] Fallback: $e');
      }
    }

    final docRef = _db.collection('attendance').doc(docId);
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
    bool clockOutNextDay = false,
  }) async {
    await _assertAttendanceFeatureEnabled(action: 'regularize attendance');
    await ConnectionUtils.requireOnline(action: 'regularize attendance record');

    if (_mutationService != null || !kDebugMode) {
      try {
        await _effectiveMutationService.regularizeRecord(
          docId: docId,
          reason: reason,
          newStatus: newStatus,
          newNote: newNote,
          newClockIn: newClockIn,
          newClockOut: newClockOut,
          newScheduledStart: newScheduledStart,
          newScheduledEnd: newScheduledEnd,
          clockOutNextDay: clockOutNextDay,
        );
        return;
      } catch (e) {
        if (e.toString().contains('permission') ||
            e.toString().contains('locked by payroll') ||
            e.toString().contains('reason is required') ||
            !_isNetworkOrConnectionError(e)) {
          rethrow;
        }
        debugPrint('ℹ️ [StaffService.regularizeRecord] Fallback: $e');
      }
    }

    final docRef = _db.collection('attendance').doc(docId);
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
          _normalizeClockEditToDate(
            newClockOut,
            attendanceDate,
            isNextDay: clockOutNextDay,
          );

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
          final shiftStart = _shiftStartOnClockInDate(
            clockInDate: effectiveClockIn,
            scheduledStart: scheduledStart,
            scheduledEnd: scheduledEnd,
          );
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
            } else if (diffFromEnd > overtimeTrigger && !recomputedSuspicious) {
              final shiftStart = _shiftStartOnClockInDate(
                clockInDate: effectiveClockIn,
                scheduledStart: scheduledStart,
                scheduledEnd: scheduledEnd,
              );
              if (shiftStart != null) {
                final scheduledDuration =
                    shiftEnd.difference(shiftStart).inMinutes;
                final actualWorkedMinutes = (recomputedHours * 60).round();
                final netExcessMinutes =
                    actualWorkedMinutes - scheduledDuration;
                if (netExcessMinutes > 0) {
                  recomputedOvertimeMinutes =
                      math.min(diffFromEnd - overtimeTrigger, netExcessMinutes);
                  recomputedEarlyLeaveMinutes = 0;
                } else {
                  recomputedOvertimeMinutes = 0;
                  recomputedEarlyLeaveMinutes = 0;
                }
              } else {
                recomputedOvertimeMinutes = diffFromEnd - overtimeTrigger;
                recomputedEarlyLeaveMinutes = 0;
              }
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
      debugPrint(
          'ℹ️ [StaffService.markAbsent] Skipping auto-absent for $staffId ($targetDate) while offline.');
      return false;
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

  /// Get count of staff currently clocked in (today + overnight open sessions
  /// from yesterday where clockIn != null && clockOut == null).
  Stream<int> getClockedInTodayCount(
      {String? selectedBranchId, List<String>? branchIds}) {
    final nowQat = TimeUtils.nowQatar();
    final today = _dateString(nowQat);
    final yesterday = _dateString(nowQat.subtract(const Duration(days: 1)));
    final filterBranchIds =
        selectedBranchId != null && selectedBranchId.isNotEmpty
            ? _normalizeBranchIds([selectedBranchId])
            : _normalizeBranchIds(branchIds ?? const []);

    final todayStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: _db.collection('attendance').where('date', isEqualTo: today),
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      operation: 'StaffService.getClockedInTodayCount.today',
    );
    final yesterdayStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: _db.collection('attendance').where('date', isEqualTo: yesterday),
      branchIds: filterBranchIds,
      isSuperAdmin: filterBranchIds.isEmpty,
      operation: 'StaffService.getClockedInTodayCount.yesterday',
    ).onErrorReturn(const SafeQuerySnapshot.empty());

    return _shareStream(
      Rx.combineLatest2<QuerySnapshot<Map<String, dynamic>>,
          QuerySnapshot<Map<String, dynamic>>, int>(
        todayStream,
        yesterdayStream,
        (todaySnap, yestSnap) {
          final activeStaffKeys = <String>{};
          for (final d in [...yestSnap.docs, ...todaySnap.docs]) {
            final data = d.data();
            final matchesBranch = filterBranchIds.isEmpty ||
                _hasBranchOverlap(data['branchIds'], filterBranchIds);
            if (!matchesBranch ||
                data['clockIn'] == null ||
                data['clockOut'] != null) {
              continue;
            }
            final key = (data['staffId']?.toString().trim().isNotEmpty == true
                    ? data['staffId'].toString().trim()
                    : (data['staffEmail']?.toString().trim() ?? d.id))
                .toLowerCase();
            activeStaffKeys.add(key);
          }
          return activeStaffKeys.length;
        },
      ),
    );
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

  Future<DocumentSnapshot?> _cachedDoc(
    DocumentReference ref, {
    bool allowOnline = true,
  }) async {
    try {
      return await ref.get(const GetOptions(source: Source.cache));
    } catch (_) {
      if (!allowOnline) return null;
      try {
        return await ref.get().timeout(const Duration(milliseconds: 1500));
      } catch (e) {
        debugPrint('ℹ️ [StaffService._cachedDoc] Document fetch fallback: $e');
        return null;
      }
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

    List<Map<String, dynamic>> rawShifts = [];
    try {
      final snap = await _db
          .collection('shifts')
          .where('staffId', isEqualTo: staffId)
          .where('dayOfWeek', whereIn: weekdays)
          .where('isOff', isEqualTo: false)
          .get();
      rawShifts =
          snap.docs.map((doc) => {...doc.data(), '_docId': doc.id}).toList();
    } catch (e) {
      debugPrint(
          'ℹ️ [StaffService._findShiftForClockIn] Compound query fallback: $e');
      // Resilient fallback: Query by staffId only (single-field index, never requires an index) and filter in memory
      try {
        final fallbackSnap = await _db
            .collection('shifts')
            .where('staffId', isEqualTo: staffId)
            .get();
        rawShifts = fallbackSnap.docs
            .map((doc) => {...doc.data(), '_docId': doc.id})
            .where((data) {
          final dow = (data['dayOfWeek'] as num?)?.toInt();
          final isOff = data['isOff'] == true;
          return !isOff && dow != null && weekdays.contains(dow);
        }).toList();
      } catch (fallbackErr) {
        debugPrint(
            '⚠️ [StaffService._findShiftForClockIn] Staff shift fallback failed: $fallbackErr');
      }
    }

    return _selectBestShiftForClockIn(
      rawShifts,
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
    if (!isOff && startTime.trim() == endTime.trim()) {
      throw Exception('Shift start time and end time cannot be identical.');
    }
  }

  @visibleForTesting
  static void validateShiftInputs({
    required int dayOfWeek,
    required String startTime,
    required String endTime,
    required bool isOff,
  }) =>
      _validateShiftInputs(
        dayOfWeek: dayOfWeek,
        startTime: startTime,
        endTime: endTime,
        isOff: isOff,
      );

  static DateTime _constructDateTime(
    DateTime baseDate,
    int year,
    int month,
    int day,
    int hour,
    int minute,
  ) {
    if (baseDate is tz.TZDateTime) {
      return tz.TZDateTime(
        baseDate.location,
        year,
        month,
        day,
        hour,
        minute,
      );
    } else if (baseDate.isUtc) {
      return DateTime.utc(year, month, day, hour, minute);
    } else {
      return DateTime(year, month, day, hour, minute);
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
    return _constructDateTime(
      baseDate,
      baseDate.year,
      baseDate.month,
      baseDate.day,
      parts[0],
      parts[1],
    );
  }

  static DateTime? _shiftStartOnClockInDate({
    required DateTime clockInDate,
    required String scheduledStart,
    required String scheduledEnd,
  }) {
    final startParts = _parseClockTime(scheduledStart);
    if (startParts == null) return null;
    final endParts = _parseClockTime(scheduledEnd);

    if (endParts != null) {
      final isOvernight = endParts[0] < startParts[0] ||
          (endParts[0] == startParts[0] && endParts[1] < startParts[1]);
      if (isOvernight) {
        final isNextDayMorning = clockInDate.hour < endParts[0] ||
            (clockInDate.hour == endParts[0] && clockInDate.minute <= endParts[1]);
        if (isNextDayMorning) {
          final yesterday = clockInDate.subtract(const Duration(days: 1));
          return _constructDateTime(
            clockInDate,
            yesterday.year,
            yesterday.month,
            yesterday.day,
            startParts[0],
            startParts[1],
          );
        }
      }
    }

    return _constructDateTime(
      clockInDate,
      clockInDate.year,
      clockInDate.month,
      clockInDate.day,
      startParts[0],
      startParts[1],
    );
  }

  static DateTime? _shiftEndOnClockInDate({
    required DateTime clockInDate,
    required String scheduledStart,
    required String scheduledEnd,
  }) {
    DateTime? shiftEnd = _timeOnDate(clockInDate, scheduledEnd);
    if (shiftEnd == null) return null;

    final startParts = _parseClockTime(scheduledStart);
    final endParts = _parseClockTime(scheduledEnd);
    if (startParts != null && endParts != null) {
      final isOvernight = endParts[0] < startParts[0] ||
          (endParts[0] == startParts[0] && endParts[1] < startParts[1]);
      if (isOvernight) {
        final isNextDayMorning = clockInDate.hour < endParts[0] ||
            (clockInDate.hour == endParts[0] && clockInDate.minute <= endParts[1]);
        if (!isNextDayMorning) {
          shiftEnd = shiftEnd.add(const Duration(days: 1));
        }
      }
    }

    return shiftEnd;
  }

  @visibleForTesting
  static DateTime? shiftStartOnClockInDate({
    required DateTime clockInDate,
    required String scheduledStart,
    required String scheduledEnd,
  }) =>
      _shiftStartOnClockInDate(
        clockInDate: clockInDate,
        scheduledStart: scheduledStart,
        scheduledEnd: scheduledEnd,
      );

  @visibleForTesting
  static DateTime? shiftEndOnClockInDate({
    required DateTime clockInDate,
    required String scheduledStart,
    required String scheduledEnd,
  }) =>
      _shiftEndOnClockInDate(
        clockInDate: clockInDate,
        scheduledStart: scheduledStart,
        scheduledEnd: scheduledEnd,
      );

  @visibleForTesting
  static Map<String, dynamic> computeClockOutMetrics({
    required DateTime clockInAt,
    required DateTime clockOutAt,
    required String scheduledStart,
    required String scheduledEnd,
    int overtimeTrigger = 10,
    int sessionBreakMinutes = 0,
    double maxHoursPerDay = 16.0,
    String initialStatus = 'present',
  }) {
    if (clockOutAt.isBefore(clockInAt)) {
      throw StateError('Clock-out time cannot be earlier than clock-in time.');
    }

    final rawDiff = clockOutAt.difference(clockInAt);
    final rawHours = rawDiff.inSeconds / 3600.0;
    final sessionBreakHours = sessionBreakMinutes / 60.0;
    final net = rawHours - sessionBreakHours;
    final double activeSessionNetHours = net < 0 ? 0.0 : net;

    int earlyLeaveMinutes = 0;
    int overtimeMinutes = 0;
    String updatedStatus = initialStatus;

    if (scheduledEnd.isNotEmpty) {
      final shiftEnd = _shiftEndOnClockInDate(
        clockInDate: clockInAt,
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
          final shiftStart = _shiftStartOnClockInDate(
            clockInDate: clockInAt,
            scheduledStart: scheduledStart,
            scheduledEnd: scheduledEnd,
          );
          if (shiftStart != null) {
            final scheduledDurationMinutes =
                shiftEnd.difference(shiftStart).inMinutes;
            final actualWorkedMinutes = (activeSessionNetHours * 60).round();
            final netExcessMinutes =
                actualWorkedMinutes - scheduledDurationMinutes;
            if (netExcessMinutes > 0) {
              overtimeMinutes =
                  math.min(diffFromEnd - overtimeTrigger, netExcessMinutes);
              updatedStatus = 'overtime';
            } else {
              overtimeMinutes = 0;
            }
          } else {
            overtimeMinutes = diffFromEnd - overtimeTrigger;
            updatedStatus = 'overtime';
          }
        }
      }
    }

    bool isSuspicious = false;
    double totalHoursWorked = activeSessionNetHours;
    if (activeSessionNetHours > maxHoursPerDay) {
      totalHoursWorked = maxHoursPerDay;
      isSuspicious = true;
      overtimeMinutes = 0;
    }

    return {
      'totalHoursWorked': totalHoursWorked,
      'earlyLeaveMinutes': earlyLeaveMinutes,
      'overtimeMinutes': overtimeMinutes,
      'status': isSuspicious ? 'suspicious' : updatedStatus,
      'isSuspicious': isSuspicious,
    };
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
    DateTime attendanceDate, {
    bool isNextDay = false,
  }) {
    if (editedTime == null) return null;
    final base = DateTime(
      attendanceDate.year,
      attendanceDate.month,
      attendanceDate.day,
      editedTime.hour,
      editedTime.minute,
      editedTime.second,
      editedTime.millisecond,
      editedTime.microsecond,
    );
    return isNextDay ? base.add(const Duration(days: 1)) : base;
  }

  /// Returns a [_NetworkTimeResult] with the current Qatar time and a flag
  /// indicating whether the time came from a device-clock fallback (NTP failed).
  /// [BUG-9 FIX] Callers should store [isDeviceFallback] on the attendance doc
  /// so managers can review records written with potentially tampered device clocks.
  Future<_NetworkTimeResult> _getNetworkTimeQatar() async {
    if (kIsWeb) {
      return _NetworkTimeResult(TimeUtils.nowQatar(), isDeviceFallback: false);
    }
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
    } catch (_) {
      // Third-party NTP lookup unavailable or timed out; seamless local Qatar fallback.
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
        .toLowerCase()
        .replaceAll('/', '_')
        .replaceAll(RegExp(r'[^a-z0-9@._-]'), '_');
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
