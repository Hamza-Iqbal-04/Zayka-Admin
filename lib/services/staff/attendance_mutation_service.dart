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

  static Exception _cleanCallableException(dynamic e, String defaultMessage) {
    if (e == null) return Exception(defaultMessage);

    String? message;
    if (e is FirebaseFunctionsException) {
      message = e.message;
    } else {
      try {
        message = (e as dynamic).message?.toString();
      } catch (_) {}
    }

    var raw = (message != null && message.trim().isNotEmpty) ? message : e.toString().trim();
    while (raw.startsWith('Exception: ')) {
      raw = raw.substring('Exception: '.length).trim();
    }

    final lower = raw.toLowerCase();
    if (lower.contains('converted future') ||
        lower.contains('legacyjavascriptobject') ||
        lower.contains('[object object]') ||
        lower.contains('nullrejectionexception') ||
        lower.contains('firebasefunctionsexception')) {
      final match = RegExp(
        r'(?:converted\s+future.*?:\s*|FirebaseFunctionsException\([^,]+,\s*[^,]+,\s*)(.*)$',
        caseSensitive: false,
      ).firstMatch(raw);
      if (match != null && match.group(1) != null && match.group(1)!.trim().isNotEmpty) {
        var inner = match.group(1)!.trim();
        while (inner.startsWith('Exception: ')) {
          inner = inner.substring('Exception: '.length).trim();
        }
        if (inner.endsWith(')')) {
          inner = inner.substring(0, inner.length - 1).trim();
        }
        if (!inner.toLowerCase().contains('converted future') &&
            !inner.toLowerCase().contains('[object object]') &&
            inner.isNotEmpty &&
            inner != 'null') {
          return Exception(inner);
        }
      }
      return Exception(defaultMessage);
    }

    return Exception(raw.isNotEmpty ? raw : defaultMessage);
  }

  Future<Map<String, dynamic>> _call(
    HttpsCallable callable,
    Map<String, dynamic> payload, {
    required String actionLabel,
  }) async {
    try {
      final result = await callable.call(payload);
      final data = result.data;
      if (data is Map) {
        return Map<String, dynamic>.from(data);
      }
      return <String, dynamic>{};
    } on FirebaseFunctionsException catch (e) {
      debugPrint('⛔ [AttendanceMutationService.$actionLabel] ${e.code}: ${e.message}');
      throw _cleanCallableException(e, 'Failed to $actionLabel.');
    } catch (e) {
      debugPrint('⛔ [AttendanceMutationService.$actionLabel] error: $e');
      throw _cleanCallableException(e, 'Failed to $actionLabel.');
    }
  }

  /// Server-authoritative employee clock-in with Fraud Prevention & Offline Replay preservation
  Future<Map<String, dynamic>> clockIn({
    required String staffId,
    required String branchId,
    String? employeePin,
    String? terminalDeviceId,
    String? terminalAuthToken,
    String? photoAuditUrl,
    double? latitude,
    double? longitude,
    double? accuracy,
    DateTime? offlineQueuedPunchTime,
  }) async {
    final callable = _functions.httpsCallable('attendanceClockIn');
    return await _call(
      callable,
      {
        'staffId': staffId,
        'branchId': branchId,
        if (employeePin != null && employeePin.trim().isNotEmpty)
          'employeePin': employeePin.trim(),
        if (terminalDeviceId != null && terminalDeviceId.trim().isNotEmpty)
          'terminalDeviceId': terminalDeviceId.trim(),
        if (terminalAuthToken != null && terminalAuthToken.trim().isNotEmpty)
          'terminalAuthToken': terminalAuthToken.trim(),
        if (photoAuditUrl != null && photoAuditUrl.trim().isNotEmpty)
          'photoAuditUrl': photoAuditUrl.trim(),
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
        if (accuracy != null) 'accuracy': accuracy,
        if (offlineQueuedPunchTime != null)
          'offlineQueuedPunchTime': offlineQueuedPunchTime.toIso8601String(),
      },
      actionLabel: 'clock in',
    );
  }

  /// Server-authoritative employee clock-out
  Future<Map<String, dynamic>> clockOut({
    required String attendanceDocId,
    String? notes,
  }) async {
    final callable = _functions.httpsCallable('attendanceClockOut');
    return await _call(
      callable,
      {
        'attendanceDocId': attendanceDocId,
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      },
      actionLabel: 'clock out',
    );
  }

  /// Starts an active break on server
  Future<Map<String, dynamic>> startBreak({
    required String attendanceDocId,
    String breakType = 'meal',
    String? note,
  }) async {
    final callable = _functions.httpsCallable('attendanceStartBreak');
    return await _call(
      callable,
      {
        'attendanceDocId': attendanceDocId,
        'breakType': breakType,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
      actionLabel: 'start break',
    );
  }

  /// Ends an active break on server
  Future<Map<String, dynamic>> endBreak({
    required String attendanceDocId,
  }) async {
    final callable = _functions.httpsCallable('attendanceEndBreak');
    return await _call(
      callable,
      {
        'attendanceDocId': attendanceDocId,
      },
      actionLabel: 'end break',
    );
  }

  /// Approves unscheduled attendance on server
  Future<Map<String, dynamic>> approveUnscheduled({
    required String docId,
    String? note,
  }) async {
    final callable = _functions.httpsCallable('attendanceApproveUnscheduled');
    return await _call(
      callable,
      {
        'docId': docId,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
      actionLabel: 'approve unscheduled attendance',
    );
  }

  /// Rejects unscheduled attendance on server
  Future<Map<String, dynamic>> rejectUnscheduled({
    required String docId,
    required String reason,
  }) async {
    final callable = _functions.httpsCallable('attendanceRejectUnscheduled');
    return await _call(
      callable,
      {
        'docId': docId,
        'reason': reason.trim(),
      },
      actionLabel: 'reject unscheduled attendance',
    );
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
    final callable = _functions.httpsCallable('attendanceRegularize');
    return await _call(
      callable,
      {
        'docId': docId,
        'reason': reason.trim(),
        if (newStatus != null) 'newStatus': newStatus,
        if (newHoursWorked != null) 'newHoursWorked': newHoursWorked,
        if (newOvertimeMinutes != null) 'newOvertimeMinutes': newOvertimeMinutes,
        if (newLateMinutes != null) 'newLateMinutes': newLateMinutes,
        if (newNote != null) 'newNote': newNote.trim(),
      },
      actionLabel: 'regularize attendance record',
    );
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
    final callable = _functions.httpsCallable('finalizePayrollRun');
    return await _call(
      callable,
      {
        'startDate': startDate,
        'endDate': endDate,
        'branchIds': branchIds,
        'summaries': summaries,
        if (configSnapshot != null) 'configSnapshot': configSnapshot,
        if (existingRunId != null) 'existingRunId': existingRunId,
        'forceRegenerate': forceRegenerate,
      },
      actionLabel: 'finalize payroll run',
    );
  }

  /// Cancels payroll run and safely manages attendance lock state on server
  Future<Map<String, dynamic>> cancelPayrollRun({
    required String runId,
    required String reason,
  }) async {
    final callable = _functions.httpsCallable('cancelPayrollRun');
    return await _call(
      callable,
      {
        'runId': runId,
        'reason': reason,
      },
      actionLabel: 'cancel payroll run',
    );
  }

  /// Unlocks approved, un-disbursed payroll run on server
  Future<Map<String, dynamic>> unlockPayrollRun({
    required String runId,
    required String reason,
  }) async {
    final callable = _functions.httpsCallable('unlockPayrollRun');
    return await _call(
      callable,
      {
        'runId': runId,
        'reason': reason,
      },
      actionLabel: 'unlock payroll run',
    );
  }

  /// Applies payroll adjustment on server with negative & ghost staff validation
  Future<Map<String, dynamic>> applyPayrollAdjustment({
    required String runId,
    required String staffId,
    required String type,
    required String label,
    required double amount,
  }) async {
    final callable = _functions.httpsCallable('applyPayrollAdjustment');
    return await _call(
      callable,
      {
        'runId': runId,
        'staffId': staffId,
        'type': type,
        'label': label,
        'amount': amount,
      },
      actionLabel: 'apply payroll adjustment',
    );
  }

  /// Configures verified employer WPS credentials on server
  Future<Map<String, dynamic>> savePayrollEmployerCredentials({
    required String employerEstId,
    required String payerBankBic,
    required String payerIban,
  }) async {
    final callable = _functions.httpsCallable('savePayrollEmployerCredentials');
    return await _call(
      callable,
      {
        'employerEstId': employerEstId,
        'payerBankBic': payerBankBic,
        'payerIban': payerIban,
      },
      actionLabel: 'save employer WPS credentials',
    );
  }

  /// Removes payroll adjustment on server with authorative authorization & audit trail
  Future<Map<String, dynamic>> removePayrollAdjustment({
    required String runId,
    required String staffId,
    required String adjustmentId,
  }) async {
    final callable = _functions.httpsCallable('removePayrollAdjustment');
    return await _call(
      callable,
      {
        'runId': runId,
        'staffId': staffId,
        'adjustmentId': adjustmentId,
      },
      actionLabel: 'remove payroll adjustment',
    );
  }

  /// Logs server-authoritative payroll audit event (e.g. WPS file export, payslip download)
  Future<Map<String, dynamic>> logPayrollAuditEvent({
    required String type,
    required String runId,
    Map<String, dynamic> data = const {},
  }) async {
    final callable = _functions.httpsCallable('logPayrollAuditEvent');
    return await _call(
      callable,
      {
        'type': type,
        'runId': runId,
        'data': data,
      },
      actionLabel: 'log payroll audit event',
    );
  }
}
