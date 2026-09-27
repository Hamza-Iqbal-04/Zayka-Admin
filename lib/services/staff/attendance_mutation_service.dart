import 'dart:async';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

class AttendanceMutationService {
  AttendanceMutationService({FirebaseFunctions? functions})
      : _customFunctions = functions;

  final FirebaseFunctions? _customFunctions;

  FirebaseFunctions get _functions {
    final custom = _customFunctions;
    if (custom != null) return custom;
    try {
      return FirebaseFunctions.instanceFor(region: 'us-central1');
    } catch (e) {
      throw UnsupportedError('FirebaseFunctions is not initialized or unavailable: $e');
    }
  }

  /// Server-authoritative employee clock-in
  Future<Map<String, dynamic>> clockIn({
    required String staffId,
    required String branchId,
    double? latitude,
    double? longitude,
    double? accuracy,
  }) async {
    try {
      final callable = _functions.httpsCallable('attendanceClockIn');
      final result = await callable.call<Map<String, dynamic>>({
        'staffId': staffId,
        'branchId': branchId,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
        if (accuracy != null) 'accuracy': accuracy,
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.clockIn] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to clock in.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.clockIn] error: $e');
      rethrow;
    }
  }

  /// Server-authoritative employee clock-out
  Future<Map<String, dynamic>> clockOut({
    required String attendanceDocId,
    String? notes,
  }) async {
    try {
      final callable = _functions.httpsCallable('attendanceClockOut');
      final result = await callable.call<Map<String, dynamic>>({
        'attendanceDocId': attendanceDocId,
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.clockOut] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to clock out.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.clockOut] error: $e');
      rethrow;
    }
  }

  /// Starts an active break on server
  Future<Map<String, dynamic>> startBreak({
    required String attendanceDocId,
    String breakType = 'meal',
    String? note,
  }) async {
    try {
      final callable = _functions.httpsCallable('attendanceStartBreak');
      final result = await callable.call<Map<String, dynamic>>({
        'attendanceDocId': attendanceDocId,
        'breakType': breakType,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.startBreak] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to start break.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.startBreak] error: $e');
      rethrow;
    }
  }

  /// Ends an active break on server
  Future<Map<String, dynamic>> endBreak({
    required String attendanceDocId,
  }) async {
    try {
      final callable = _functions.httpsCallable('attendanceEndBreak');
      final result = await callable.call<Map<String, dynamic>>({
        'attendanceDocId': attendanceDocId,
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.endBreak] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to end break.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.endBreak] error: $e');
      rethrow;
    }
  }

  /// Approves unscheduled attendance on server
  Future<Map<String, dynamic>> approveUnscheduled({
    required String docId,
    String? note,
  }) async {
    try {
      final callable = _functions.httpsCallable('attendanceApproveUnscheduled');
      final result = await callable.call<Map<String, dynamic>>({
        'docId': docId,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.approveUnscheduled] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to approve unscheduled attendance.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.approveUnscheduled] error: $e');
      rethrow;
    }
  }

  /// Rejects unscheduled attendance on server
  Future<Map<String, dynamic>> rejectUnscheduled({
    required String docId,
    required String reason,
  }) async {
    try {
      final callable = _functions.httpsCallable('attendanceRejectUnscheduled');
      final result = await callable.call<Map<String, dynamic>>({
        'docId': docId,
        'reason': reason.trim(),
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.rejectUnscheduled] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to reject unscheduled attendance.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.rejectUnscheduled] error: $e');
      rethrow;
    }
  }

  /// Regularizes attendance record on server with audit trail
  Future<Map<String, dynamic>> regularizeRecord({
    required String docId,
    required String reason,
    String? newStatus,
    double? newHoursWorked,
    int? newOvertimeMinutes,
    int? newLateMinutes,
    String? newNote,
  }) async {
    try {
      final callable = _functions.httpsCallable('attendanceRegularize');
      final result = await callable.call<Map<String, dynamic>>({
        'docId': docId,
        'reason': reason.trim(),
        if (newStatus != null) 'newStatus': newStatus,
        if (newHoursWorked != null) 'newHoursWorked': newHoursWorked,
        if (newOvertimeMinutes != null) 'newOvertimeMinutes': newOvertimeMinutes,
        if (newLateMinutes != null) 'newLateMinutes': newLateMinutes,
        if (newNote != null) 'newNote': newNote.trim(),
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.regularizeRecord] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to regularize attendance record.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.regularizeRecord] error: $e');
      rethrow;
    }
  }

  /// Finalizes payroll run atomically on server
  Future<Map<String, dynamic>> finalizePayrollRun({
    required String startDate,
    required String endDate,
    required List<String> branchIds,
    required List<Map<String, dynamic>> summaries,
    Map<String, dynamic>? configSnapshot,
    String? existingRunId,
    bool forceRegenerate = false,
  }) async {
    try {
      final callable = _functions.httpsCallable('finalizePayrollRun');
      final result = await callable.call<Map<String, dynamic>>({
        'startDate': startDate,
        'endDate': endDate,
        'branchIds': branchIds,
        'summaries': summaries,
        if (configSnapshot != null) 'configSnapshot': configSnapshot,
        if (existingRunId != null) 'existingRunId': existingRunId,
        'forceRegenerate': forceRegenerate,
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.finalizePayrollRun] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to finalize payroll run.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.finalizePayrollRun] error: $e');
      rethrow;
    }
  }

  /// Cancels payroll run and safely manages attendance lock state on server
  Future<Map<String, dynamic>> cancelPayrollRun({
    required String runId,
    required String reason,
  }) async {
    try {
      final callable = _functions.httpsCallable('cancelPayrollRun');
      final result = await callable.call<Map<String, dynamic>>({
        'runId': runId,
        'reason': reason,
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.cancelPayrollRun] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to cancel payroll run.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.cancelPayrollRun] error: $e');
      rethrow;
    }
  }

  /// Unlocks approved, un-disbursed payroll run on server
  Future<Map<String, dynamic>> unlockPayrollRun({
    required String runId,
    required String reason,
  }) async {
    try {
      final callable = _functions.httpsCallable('unlockPayrollRun');
      final result = await callable.call<Map<String, dynamic>>({
        'runId': runId,
        'reason': reason,
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.unlockPayrollRun] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to unlock payroll run.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.unlockPayrollRun] error: $e');
      rethrow;
    }
  }

  /// Applies payroll adjustment on server with negative & ghost staff validation
  Future<Map<String, dynamic>> applyPayrollAdjustment({
    required String runId,
    required String staffId,
    required String type,
    required String label,
    required double amount,
  }) async {
    try {
      final callable = _functions.httpsCallable('applyPayrollAdjustment');
      final result = await callable.call<Map<String, dynamic>>({
        'runId': runId,
        'staffId': staffId,
        'type': type,
        'label': label,
        'amount': amount,
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.applyPayrollAdjustment] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to apply payroll adjustment.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.applyPayrollAdjustment] error: $e');
      rethrow;
    }
  }

  /// Configures verified employer WPS credentials on server
  Future<Map<String, dynamic>> savePayrollEmployerCredentials({
    required String employerEstId,
    required String payerBankBic,
    required String payerIban,
  }) async {
    try {
      final callable = _functions.httpsCallable('savePayrollEmployerCredentials');
      final result = await callable.call<Map<String, dynamic>>({
        'employerEstId': employerEstId,
        'payerBankBic': payerBankBic,
        'payerIban': payerIban,
      });
      return Map<String, dynamic>.from(result.data);
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.savePayrollEmployerCredentials] ${e.code}: ${e.message}');
      throw Exception(e.message ?? 'Failed to save employer WPS credentials.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.savePayrollEmployerCredentials] error: $e');
      rethrow;
    }
  }
}
