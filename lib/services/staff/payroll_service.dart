import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../core/branch_query_snapshot_helper.dart';
import 'attendance_mutation_service.dart';
import 'hr_safety.dart';
import 'payroll_config_service.dart';

double _payrollDoubleFromValue(dynamic value) {
  if (value is num) {
    final parsed = value.toDouble();
    return parsed.isFinite ? parsed : 0.0;
  }
  if (value is String) {
    final parsed = double.tryParse(value.replaceAll(',', '').trim());
    return parsed != null && parsed.isFinite ? parsed : 0.0;
  }
  return 0.0;
}

double _sanitizeMoney(double v) {
  if (!v.isFinite) return 0.0;
  return double.parse(v.toStringAsFixed(2));
}

int _payrollIntFromValue(dynamic value, {int fallback = 0}) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

DateTime _payrollDateFromValue(dynamic value) {
  return HrSafety.dateOrNow(value);
}

List<String> _payrollBranchIdsFromValue(dynamic value) {
  if (value is! Iterable) {
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }
  return value
      .map((id) => id.toString().trim())
      .where((id) => id.isNotEmpty)
      .toSet()
      .toList()
    ..sort();
}

List<Map<String, dynamic>> _payrollMapListFromValue(dynamic value) {
  if (value is! List) return [];
  return value
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();
}

bool _payrollIsDevAdminData(Map<String, dynamic>? data) {
  final role = (data?['role'] ?? '')
      .toString()
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[\s\-]+'), '_');
  return role == 'dev_admin' || role == 'devadmin';
}

class HRAnalyticsSnapshot {
  final int staffCount;
  final double totalPayrollCost;
  final double avgNetPay;
  final double attendanceRate;
  final double absenteeRate;
  /// [BUG-13 FIX] Attendance rate excluding approved-leave days so managers
  /// see actual clock-in rate, not inflated by paid leave.
  final double netAttendanceRate;
  final int month;
  final int year;
  final bool hasData;
  final bool isProjected;
  // Leave Management fields
  final int approvedLeaveDays; // paid leave days taken in this month
  final int unpaidLeaveDays; // unpaid leave days taken
  final int pendingLeaveCount; // requests pending approval
  const HRAnalyticsSnapshot({
    required this.staffCount,
    required this.totalPayrollCost,
    required this.avgNetPay,
    required this.attendanceRate,
    required this.absenteeRate,
    this.netAttendanceRate = 0.0,
    required this.month,
    required this.year,
    this.hasData = true,
    this.isProjected = false,
    this.approvedLeaveDays = 0,
    this.unpaidLeaveDays = 0,
    this.pendingLeaveCount = 0,
  });
  factory HRAnalyticsSnapshot.empty(int month, int year) => HRAnalyticsSnapshot(
      staffCount: 0,
      totalPayrollCost: 0,
      avgNetPay: 0,
      attendanceRate: 0,
      absenteeRate: 0,
      netAttendanceRate: 0,
      month: month,
      year: year,
      hasData: false);
}

class PayrollSummary {
  final String staffId;
  final String staffName;
  final String staffEmail;
  final String staffRole;
  final double monthlySalary;
  final bool hasSalaryWarning;
  final int presentDays;
  final int absentDays;
  final int lateDays;
  final int overtimeDays;
  final int partialDays;
  final int rejectedDays;
  final int regularizedDays;
  /// [BUG-1 FIX] Count of days where the session was auto-force-closed and
  /// flagged suspicious (totalHoursWorked > maxHoursPerDay). These are counted
  /// as present for pay purposes (capped hours already applied) but surfaced
  /// here for manager review.
  final int suspiciousDays;
  // Leave Management fields
  final int approvedLeaveDays; // paid leave — treated as present
  final int unpaidLeaveDays; // unpaid leave — deducted as absent
  final double totalHoursWorked;
  final int totalLateMinutes;
  final int totalOvertimeMinutes;
  final int totalEarlyLeaveMinutes;
  final double dailyRate;
  final double hourlyRate;
  final double grossBasePay;
  final double overtimePay;
  final double absentDeduction;
  final double partialDeduction;
  final double lateDeduction;
  final double earlyLeaveDeduction;
  final double totalDeductions;
  final double netPay;

  /// Applied allowance amount for this payroll period after attendance proration.
  final double housingAllowance;

  /// Applied allowance amount for this payroll period after attendance proration.
  final double transportAllowance;

  /// Full monthly housing allowance captured at payroll computation time.
  final double monthlyHousingAllowance;

  /// Full monthly transport allowance captured at payroll computation time.
  final double monthlyTransportAllowance;
  final double allowanceProrationFactor;
  final List<Map<String, dynamic>> attendanceSnapshot;
  final String currency;
  final List<String> branchIds;
  final int month;
  final int year;
  final DateTime computedAt;
  final DateTime? startDate;
  final DateTime? endDate;

  /// Statutory warning under Qatar Labor Law Article 70 (deductions exceed 50% of gross wage)
  final bool hasDeductionWarning;

  /// Statutory warning under Qatar Minimum Wage Law No. 17 of 2020 (basic wage < QAR 1,000)
  final bool hasMinWageWarning;

  /// Qatar ID or Resident ID for WPS / SIF bank compliance
  final String qid;

  /// Bank Name / BIC for WPS payment
  final String bankName;

  /// IBAN account number for WPS payment
  final String iban;

  /// End-of-Service Gratuity under Qatar Labor Law Article 54 (if leaver / final settlement)
  final double gratuityPay;

  /// Uncollected deductions exceeding the 50% statutory ceiling under Article 70
  final double deductionCarryover;

  const PayrollSummary({
    required this.staffId,
    required this.staffName,
    required this.staffEmail,
    this.staffRole = '',
    required this.monthlySalary,
    this.hasSalaryWarning = false,
    required this.presentDays,
    required this.absentDays,
    required this.lateDays,
    required this.overtimeDays,
    required this.partialDays,
    required this.rejectedDays,
    required this.regularizedDays,
    this.suspiciousDays = 0,
    this.approvedLeaveDays = 0,
    this.unpaidLeaveDays = 0,
    required this.totalHoursWorked,
    required this.totalLateMinutes,
    required this.totalOvertimeMinutes,
    required this.totalEarlyLeaveMinutes,
    required this.dailyRate,
    required this.hourlyRate,
    required this.grossBasePay,
    required this.overtimePay,
    required this.absentDeduction,
    required this.partialDeduction,
    required this.lateDeduction,
    required this.earlyLeaveDeduction,
    required this.totalDeductions,
    required this.netPay,
    this.housingAllowance = 0.0,
    this.transportAllowance = 0.0,
    this.monthlyHousingAllowance = 0.0,
    this.monthlyTransportAllowance = 0.0,
    this.allowanceProrationFactor = 0.0,
    this.attendanceSnapshot = const [],
    this.currency = 'QAR',
    this.branchIds = const [],
    required this.month,
    required this.year,
    required this.computedAt,
    this.startDate,
    this.endDate,
    this.hasDeductionWarning = false,
    this.hasMinWageWarning = false,
    this.qid = '',
    this.bankName = '',
    this.iban = '',
    this.gratuityPay = 0.0,
    this.deductionCarryover = 0.0,
  });

  double get totalAllowancePay => housingAllowance + transportAllowance;

  double get totalGrossEarnings =>
      grossBasePay + overtimePay + housingAllowance + transportAllowance;

  Map<String, dynamic> toMap() => {
        'staffId': staffId,
        'staffName': staffName,
        'staffEmail': staffEmail,
        'staffRole': staffRole,
        'monthlySalary': monthlySalary,
        'hasSalaryWarning': hasSalaryWarning,
        'presentDays': presentDays,
        'absentDays': absentDays,
        'lateDays': lateDays,
        'overtimeDays': overtimeDays,
        'partialDays': partialDays,
        'rejectedDays': rejectedDays,
        'regularizedDays': regularizedDays,
        'suspiciousDays': suspiciousDays,
        'approvedLeaveDays': approvedLeaveDays,
        'unpaidLeaveDays': unpaidLeaveDays,
        'totalHoursWorked': totalHoursWorked,
        'totalLateMinutes': totalLateMinutes,
        'totalOvertimeMinutes': totalOvertimeMinutes,
        'totalEarlyLeaveMinutes': totalEarlyLeaveMinutes,
        'dailyRate': dailyRate,
        'hourlyRate': hourlyRate,
        'grossBasePay': grossBasePay,
        'overtimePay': overtimePay,
        'absentDeduction': absentDeduction,
        'partialDeduction': partialDeduction,
        'lateDeduction': lateDeduction,
        'earlyLeaveDeduction': earlyLeaveDeduction,
        'totalDeductions': totalDeductions,
        'netPay': netPay,
        'housingAllowance': housingAllowance,
        'transportAllowance': transportAllowance,
        'monthlyHousingAllowance': monthlyHousingAllowance,
        'monthlyTransportAllowance': monthlyTransportAllowance,
        'allowanceProrationFactor': allowanceProrationFactor,
        'totalAllowancePay': totalAllowancePay,
        'totalGrossEarnings': totalGrossEarnings,
        'attendanceSnapshot': attendanceSnapshot,
        'currency': currency,
        'branchIds': branchIds,
        'month': month,
        'year': year,
        'computedAt': Timestamp.fromDate(computedAt),
        'startDate': startDate != null ? Timestamp.fromDate(startDate!) : null,
        'endDate': endDate != null ? Timestamp.fromDate(endDate!) : null,
        'hasDeductionWarning': hasDeductionWarning,
        'hasMinWageWarning': hasMinWageWarning,
        'qid': qid,
        'bankName': bankName,
        'iban': iban,
        'gratuityPay': gratuityPay,
        'deductionCarryover': deductionCarryover,
      };

  factory PayrollSummary.fromMap(Map<String, dynamic> d) => PayrollSummary(
        staffId: d['staffId'] as String? ?? '',
        staffName: d['staffName'] as String? ?? '',
        staffEmail: d['staffEmail'] as String? ?? '',
        staffRole: d['staffRole'] as String? ?? '',
        monthlySalary: _payrollDoubleFromValue(d['monthlySalary']),
        hasSalaryWarning: d['hasSalaryWarning'] as bool? ?? false,
        presentDays: _payrollIntFromValue(d['presentDays']),
        absentDays: _payrollIntFromValue(d['absentDays']),
        lateDays: _payrollIntFromValue(d['lateDays']),
        overtimeDays: _payrollIntFromValue(d['overtimeDays']),
        partialDays: _payrollIntFromValue(d['partialDays']),
        rejectedDays: _payrollIntFromValue(d['rejectedDays']),
        regularizedDays: _payrollIntFromValue(d['regularizedDays']),
        suspiciousDays: _payrollIntFromValue(d['suspiciousDays']),
        approvedLeaveDays: _payrollIntFromValue(d['approvedLeaveDays']),
        unpaidLeaveDays: _payrollIntFromValue(d['unpaidLeaveDays']),
        totalHoursWorked: _payrollDoubleFromValue(d['totalHoursWorked']),
        totalLateMinutes: _payrollIntFromValue(d['totalLateMinutes']),
        totalOvertimeMinutes: _payrollIntFromValue(d['totalOvertimeMinutes']),
        totalEarlyLeaveMinutes:
            _payrollIntFromValue(d['totalEarlyLeaveMinutes']),
        dailyRate: _payrollDoubleFromValue(d['dailyRate']),
        hourlyRate: _payrollDoubleFromValue(d['hourlyRate']),
        grossBasePay: _payrollDoubleFromValue(d['grossBasePay']),
        overtimePay: _payrollDoubleFromValue(d['overtimePay']),
        absentDeduction: _payrollDoubleFromValue(d['absentDeduction']),
        partialDeduction: _payrollDoubleFromValue(d['partialDeduction']),
        lateDeduction: _payrollDoubleFromValue(d['lateDeduction']),
        earlyLeaveDeduction: _payrollDoubleFromValue(d['earlyLeaveDeduction']),
        totalDeductions: _payrollDoubleFromValue(d['totalDeductions']),
        netPay: _payrollDoubleFromValue(d['netPay']),
        housingAllowance: _payrollDoubleFromValue(
          d['housingAllowanceAmount'] ??
              d['appliedHousingAllowance'] ??
              d['housingAllowance'],
        ),
        transportAllowance: _payrollDoubleFromValue(
          d['transportAllowanceAmount'] ??
              d['appliedTransportAllowance'] ??
              d['transportAllowance'],
        ),
        monthlyHousingAllowance: _payrollDoubleFromValue(
          d['monthlyHousingAllowance'] ??
              d['housingAllowanceMonthly'] ??
              d['housingAllowance'],
        ),
        monthlyTransportAllowance: _payrollDoubleFromValue(
          d['monthlyTransportAllowance'] ??
              d['transportAllowanceMonthly'] ??
              d['transportAllowance'],
        ),
        allowanceProrationFactor:
            _payrollDoubleFromValue(d['allowanceProrationFactor']),
        attendanceSnapshot: _payrollMapListFromValue(
            d['attendanceSnapshot'] ?? d['recordsSnapshot']),
        currency: d['currency'] as String? ?? 'QAR',
        branchIds: _payrollBranchIdsFromValue(d['branchIds']),
        month: _payrollIntFromValue(d['month'], fallback: 1),
        year: _payrollIntFromValue(d['year'], fallback: 2024),
        computedAt: _payrollDateFromValue(d['computedAt']),
        startDate: d['startDate'] != null ? _payrollDateFromValue(d['startDate']) : null,
        endDate: d['endDate'] != null ? _payrollDateFromValue(d['endDate']) : null,
        hasDeductionWarning: d['hasDeductionWarning'] as bool? ?? false,
        hasMinWageWarning: d['hasMinWageWarning'] as bool? ?? false,
        qid: d['qid'] as String? ?? '',
        bankName: d['bankName'] as String? ?? '',
        iban: d['iban'] as String? ?? '',
        gratuityPay: _payrollDoubleFromValue(d['gratuityPay']),
        deductionCarryover: _payrollDoubleFromValue(d['deductionCarryover']),
      );
}

class PayrollRun {
  final String id;
  final int month;
  final int year;
  final List<String> branchIds;
  final String scopeKey;
  final String runBy;
  final DateTime runAt;
  final List<PayrollSummary> summaries;
  final String status;
  final Map<String, List<Map<String, dynamic>>> adjustments;
  final Map<String, List<Map<String, dynamic>>> corrections;
  final Map<String, dynamic> configSnapshot;
  final double totalNetPay;
  final double totalGrossPay;
  final double totalDeductions;
  final DateTime? startDate;
  final DateTime? endDate;
  final String? reopenedBy;
  final String? reopenReason;
  final DateTime? reopenedAt;
  final int revision;

  const PayrollRun({
    required this.id,
    required this.month,
    required this.year,
    required this.branchIds,
    required this.scopeKey,
    required this.runBy,
    required this.runAt,
    required this.summaries,
    this.status = 'approved',
    this.adjustments = const {},
    this.corrections = const {},
    this.configSnapshot = const {},
    this.totalNetPay = 0,
    this.totalGrossPay = 0,
    this.totalDeductions = 0,
    this.startDate,
    this.endDate,
    this.reopenedBy,
    this.reopenReason,
    this.reopenedAt,
    this.revision = 1,
  });

  bool get isReopened {
    final s = status.toLowerCase().trim();
    return s == 'reopened' || s == 'unlocked';
  }

  bool get isPaid => status.toLowerCase().trim() == 'paid';

  double get adjustedTotalNetPay {
    double total = totalNetPay;
    for (final list in adjustments.values) {
      for (final adj in list) {
        final amt = (adj['amount'] as num?)?.toDouble() ?? 0;
        total += (adj['type'] == 'bonus') ? amt : -amt;
      }
    }
    return total < 0 ? 0.0 : total;
  }

  List<Map<String, dynamic>> adjustmentsForStaff(String staffId) =>
      adjustments[staffId] ?? [];

  List<Map<String, dynamic>> correctionsForStaff(String staffId) =>
      corrections[staffId] ?? [];

  factory PayrollRun.fromFirestore(DocumentSnapshot doc) {
    final raw = doc.data();
    final d = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final rawAdj = (d['adjustments'] as Map<String, dynamic>?) ?? {};
    final Map<String, List<Map<String, dynamic>>> parsedAdj = {};
    rawAdj.forEach((k, v) {
      parsedAdj[k] = _payrollMapListFromValue(v);
    });
    final rawCorrections = (d['corrections'] as Map<String, dynamic>?) ?? {};
    final Map<String, List<Map<String, dynamic>>> parsedCorrections = {};
    rawCorrections.forEach((k, v) {
      parsedCorrections[k] = _payrollMapListFromValue(v);
    });
    final summaries = _payrollMapListFromValue(d['summaries'])
        .map(PayrollSummary.fromMap)
        .toList();
    final computedGross = summaries.fold<double>(
        0, (total, summary) => total + summary.totalGrossEarnings);
    final storedGross = _payrollDoubleFromValue(d['totalGrossPay']);
    return PayrollRun(
      id: doc.id,
      month: _payrollIntFromValue(d['month'], fallback: 1),
      year: _payrollIntFromValue(d['year'], fallback: 2024),
      branchIds: _payrollBranchIdsFromValue(d['branchIds']),
      scopeKey: d['scopeKey'] as String? ?? '',
      runBy: d['runBy'] as String? ?? '',
      runAt: _payrollDateFromValue(d['runAt']),
      summaries: summaries,
      status: d['status'] as String? ?? 'approved',
      adjustments: parsedAdj,
      corrections: parsedCorrections,
      configSnapshot: (d['configSnapshot'] as Map<String, dynamic>?) ?? {},
      totalNetPay: _payrollDoubleFromValue(d['totalNetPay']),
      totalGrossPay: storedGross > 0 ? storedGross : computedGross,
      totalDeductions: _payrollDoubleFromValue(d['totalDeductions']),
      startDate: d['startDate'] != null ? _payrollDateFromValue(d['startDate']) : null,
      endDate: d['endDate'] != null ? _payrollDateFromValue(d['endDate']) : null,
      reopenedBy: d['reopenedBy'] as String? ?? d['unlockedBy'] as String?,
      reopenReason: d['reopenReason'] as String? ?? d['unlockReason'] as String?,
      reopenedAt: d['reopenedAt'] != null
          ? _payrollDateFromValue(d['reopenedAt'])
          : (d['unlockedAt'] != null ? _payrollDateFromValue(d['unlockedAt']) : null),
      revision: _payrollIntFromValue(d['revision'], fallback: 1),
    );
  }

  PayrollRun copyWith({
    List<PayrollSummary>? summaries,
    Map<String, List<Map<String, dynamic>>>? adjustments,
    Map<String, List<Map<String, dynamic>>>? corrections,
    String? status,
    double? totalNetPay,
    double? totalGrossPay,
    double? totalDeductions,
    DateTime? startDate,
    DateTime? endDate,
    String? reopenedBy,
    String? reopenReason,
    DateTime? reopenedAt,
    int? revision,
  }) {
    return PayrollRun(
      id: id,
      month: month,
      year: year,
      branchIds: branchIds,
      scopeKey: scopeKey,
      runBy: runBy,
      runAt: runAt,
      summaries: summaries ?? this.summaries,
      status: status ?? this.status,
      adjustments: adjustments ?? this.adjustments,
      corrections: corrections ?? this.corrections,
      configSnapshot: configSnapshot,
      totalNetPay: totalNetPay ?? this.totalNetPay,
      totalGrossPay: totalGrossPay ?? this.totalGrossPay,
      totalDeductions: totalDeductions ?? this.totalDeductions,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      reopenedBy: reopenedBy ?? this.reopenedBy,
      reopenReason: reopenReason ?? this.reopenReason,
      reopenedAt: reopenedAt ?? this.reopenedAt,
      revision: revision ?? this.revision,
    );
  }

  static PayrollRun? tryFromFirestore(DocumentSnapshot doc) {
    try {
      return PayrollRun.fromFirestore(doc);
    } catch (e, stack) {
      debugPrint(
          '⚠️ [Payroll] Skipping malformed run ${doc.id}: $e\n$stack');
      return null;
    }
  }
}

enum PayrollAdjustmentMode {
  directUnpaid,
  paidCorrectionPayable,
  paidRecoveryReview,
}

extension PayrollAdjustmentModeLabel on PayrollAdjustmentMode {
  String get key {
    switch (this) {
      case PayrollAdjustmentMode.directUnpaid:
        return 'direct_unpaid';
      case PayrollAdjustmentMode.paidCorrectionPayable:
        return 'paid_correction_payable';
      case PayrollAdjustmentMode.paidRecoveryReview:
        return 'paid_recovery_review';
    }
  }

  String get label {
    switch (this) {
      case PayrollAdjustmentMode.directUnpaid:
        return 'Unpaid Adjustment';
      case PayrollAdjustmentMode.paidCorrectionPayable:
        return 'Corrective Payable';
      case PayrollAdjustmentMode.paidRecoveryReview:
        return 'Recovery / Review Required';
    }
  }

  String get staffLabel {
    switch (this) {
      case PayrollAdjustmentMode.directUnpaid:
        return 'Editable';
      case PayrollAdjustmentMode.paidCorrectionPayable:
        return 'Correction payable';
      case PayrollAdjustmentMode.paidRecoveryReview:
        return 'Recovery review';
    }
  }
}

class PayrollAdjustmentResult {
  final PayrollAdjustmentMode mode;
  final String operationId;
  final String message;
  final String? correctionRecordId;
  final String? correctionExpenseId;

  const PayrollAdjustmentResult({
    required this.mode,
    required this.operationId,
    required this.message,
    this.correctionRecordId,
    this.correctionExpenseId,
  });
}

class PayrollAdjustmentPolicy {
  final bool isAllowed;
  final bool isPaymentLocked;
  final String message;
  final String runStatus;
  final String expenseStatus;
  final String payableStatus;
  final double paidAmount;
  final double balanceDue;

  const PayrollAdjustmentPolicy({
    required this.isAllowed,
    required this.isPaymentLocked,
    required this.message,
    required this.runStatus,
    required this.expenseStatus,
    required this.payableStatus,
    required this.paidAmount,
    required this.balanceDue,
  });

  PayrollAdjustmentMode modeFor(String type) {
    if (!isPaymentLocked) return PayrollAdjustmentMode.directUnpaid;
    final normalized = HrSafety.normalizeStatus(type);
    return normalized == 'deduction'
        ? PayrollAdjustmentMode.paidRecoveryReview
        : PayrollAdjustmentMode.paidCorrectionPayable;
  }
}

class PayrollPreviewFingerprint {
  final String value;

  const PayrollPreviewFingerprint(this.value);

  factory PayrollPreviewFingerprint.fromSummaries({
    int? month,
    int? year,
    DateTime? startDate,
    DateTime? endDate,
    required Iterable<String> branchIds,
    required List<PayrollSummary> summaries,
    Map<String, dynamic> configSnapshot = const {},
    Map<String, dynamic> adjustments = const {},
  }) {
    final normalizedBranches = PayrollService._normalizeBranchIds(branchIds);
    final normalizedSummaries = summaries.map((summary) {
      final attendance = summary.attendanceSnapshot.map((record) {
        return {
          'id': record['attendanceDocId']?.toString() ?? '',
          'date': record['date']?.toString() ?? '',
          'status': record['status']?.toString() ?? '',
          'hours': _payrollDoubleFromValue(record['totalHoursWorked']),
          'late': _payrollIntFromValue(record['lateMinutes']),
          'ot': _payrollIntFromValue(record['overtimeMinutes']),
          'early': _payrollIntFromValue(record['earlyLeaveMinutes']),
        };
      }).toList()
        ..sort((a, b) {
          final ad = '${a['date']}::${a['id']}';
          final bd = '${b['date']}::${b['id']}';
          return ad.compareTo(bd);
        });
      return {
        'staffId': summary.staffId,
        'salary': summary.monthlySalary,
        'net': summary.netPay,
        'deductions': summary.totalDeductions,
        'present': summary.presentDays,
        'absent': summary.absentDays,
        'partial': summary.partialDays,
        'approvedLeave': summary.approvedLeaveDays,
        'unpaidLeave': summary.unpaidLeaveDays,
        'branchIds': PayrollService._normalizeBranchIds(summary.branchIds),
        'attendance': attendance,
      };
    }).toList()
      ..sort(
          (a, b) => a['staffId'].toString().compareTo(b['staffId'].toString()));
    final normalizedConfig = Map<String, dynamic>.from(configSnapshot)
      ..remove('updated_at')
      ..remove('updatedAt');
    final normalizedAdjustments = Map<String, dynamic>.from(adjustments);
    final payload = {
      'month': month ?? startDate?.month,
      'year': year ?? startDate?.year,
      'startDate': startDate?.toIso8601String(),
      'endDate': endDate?.toIso8601String(),
      'branchIds': normalizedBranches,
      'config': normalizedConfig,
      'adjustments': normalizedAdjustments,
      'summaries': normalizedSummaries,
    };
    final jsonStr = jsonEncode(payload);
    final digest = sha256.convert(utf8.encode(jsonStr));
    return PayrollPreviewFingerprint(digest.toString());
  }

  @override
  bool operator ==(Object other) {
    return other is PayrollPreviewFingerprint && other.value == value;
  }

  @override
  int get hashCode => value.hashCode;
}

/// Wraps the result of [PayrollService.computeForBranch] to carry both the
/// computed summaries and diagnostic metadata needed for correct UX messaging.
class PayrollComputeResult {
  /// Computed payroll summaries for staff in scope who have not yet been
  /// processed in another payroll run for this period.
  final List<PayrollSummary> summaries;

  /// Number of staff who were skipped because they already appear in another
  /// active payroll run for this period (e.g. a per-branch run was saved
  /// before you run All Branches, or vice versa).
  final int alreadyProcessedCount;

  const PayrollComputeResult({
    required this.summaries,
    this.alreadyProcessedCount = 0,
  });

  bool get isEmpty => summaries.isEmpty;
  bool get isNotEmpty => summaries.isNotEmpty;
  int get length => summaries.length;
}


class PayrollService {
  final FirebaseFirestore _db;
  final AttendanceMutationService? _mutationService;
  static bool _saveInProgress = false;
  PayrollService({FirebaseFirestore? firestore, AttendanceMutationService? mutationService})
      : _db = firestore ?? FirebaseFirestore.instance,
        _mutationService = mutationService;
  static const String payrollFeatureDisabledMessage =
      'Payroll salary expenses require both Payroll and Attendance to be enabled for this tier.';

  static const Set<String> _presentStatuses = {
    'present', 'early', 'late', 'very_late', 'overtime', 'regularized',
    'unscheduled_present',
    'approved_leave', // Paid leave — treated as present, no deduction
  };
  static Set<String> get presentStatuses => Set.unmodifiable(_presentStatuses);
  static const Set<String> _lateStatuses = {'late', 'very_late'};
  static const Set<String> _partialStatuses = {'partial_shift', 'early_leave'};
  static const int _standardDayMinutes = 480;
  /// Overtime trigger in the payroll _compute fallback path.
  /// Must match the default value of `overtime_trigger_minutes` in the
  /// attendance config (staff_service) so both subsystems agree on when
  /// overtime starts. Only used when stored overtimeMinutes == 0 AND we are
  /// falling back to recomputing from raw timestamps.
  static const int _overtimeTriggerFallbackMinutes = 10;

  /// Computes End-of-Service Gratuity under Qatar Labor Law Article 54.
  /// Mandates at least 21 days basic wage per completed year of service (pro-rated for partial years).
  /// Formula: (Basic Monthly Salary / 30) * 21 * (Total Service Days / 365)
  static double calculateEndOfServiceGratuity({
    required double basicMonthlySalary,
    required DateTime joiningDate,
    required DateTime lastWorkingDate,
  }) {
    if (basicMonthlySalary <= 0 || lastWorkingDate.isBefore(joiningDate)) {
      return 0.0;
    }
    final totalServiceDays = lastWorkingDate.difference(joiningDate).inDays;
    if (totalServiceDays < 365) {
      // Less than 1 continuous year of service: no statutory gratuity entitlement under Article 54
      return 0.0;
    }
    final continuousYears = totalServiceDays / 365.25;
    final basicDailyRate = basicMonthlySalary / 30.0; // Statutory divisor under Article 72
    final totalGratuity = basicDailyRate * 21.0 * continuousYears;
    return _sanitizeMoney(totalGratuity);
  }

  Future<void> _assertPayrollExpenseCreationEnabled() async {
    await HrSafety.requirePayrollEnabled(
      _db,
      action: 'save payroll salary expenses',
    );
  }

  List<Map<String, dynamic>> _buildAttendanceSnapshot(
      List<Map<String, dynamic>> records) {
    return records.map((record) {
      final branchIds = _payrollBranchIdsFromValue(record['branchIds']);
      final dateStr = record['date']?.toString() ?? '';
      if (dateStr.isEmpty) {
        debugPrint(
            '⚠️ [Payroll] Drop corrupt attendance record: missing date field. Record: $record');
      }
      return {
        if ((record['__docId']?.toString().trim() ?? '').isNotEmpty)
          'attendanceDocId': record['__docId'].toString().trim(),
        'date': dateStr,
        'status': record['status']?.toString() ?? '',
        'totalHoursWorked': _payrollDoubleFromValue(record['totalHoursWorked']),
        'lateMinutes': _payrollIntFromValue(record['lateMinutes']),
        'overtimeMinutes': _payrollIntFromValue(record['overtimeMinutes']),
        'earlyLeaveMinutes': _payrollIntFromValue(record['earlyLeaveMinutes']),
        if (branchIds.isNotEmpty) 'branchIds': branchIds,
      };
    }).where((record) {
      return (record['date'] as String).isNotEmpty;
    }).toList();
  }

  Future<PayrollConfigData> resolveConfigForPeriod({
    required PayrollConfigService config,
    required DateTime periodEnd,
    String? branchId,
  }) async {
    final defaultConfig = await _defaultConfigForPeriod(config, periodEnd);
    final normalizedBranchId = branchId?.trim() ?? '';
    if (normalizedBranchId.isEmpty) return defaultConfig;

    final branchHistory = await _latestConfigHistoryForPeriod(
      branchId: normalizedBranchId,
      periodEnd: periodEnd,
    );
    if (branchHistory != null) {
      if (branchHistory['overrideDeleted'] == true) return defaultConfig;
      return PayrollConfigData.fromMap(branchHistory);
    }

    final liveBranchConfig = await _fetchPayrollConfigDoc(normalizedBranchId);
    if (liveBranchConfig != null &&
        (liveBranchConfig.updatedAt == null ||
            !liveBranchConfig.updatedAt!.isAfter(periodEnd))) {
      return liveBranchConfig;
    }

    if (config.hasBranchOverride(normalizedBranchId)) {
      final cached = config.getConfigForBranch(normalizedBranchId);
      if (cached.updatedAt == null || !cached.updatedAt!.isAfter(periodEnd)) {
        return cached;
      }
    }
    return defaultConfig;
  }

  /// [BUG-8 FIX] Batch-fetches salary history for all [staffIds] in chunks of
  /// 10 (Firestore whereIn limit) and resolves the effective salary for each
  /// staff member at [periodEnd]. Returns a map of staffId → resolved salary.
  /// Staff members with no history record fall back to their current staff doc
  /// salary (stored in [staffDocsById]).
  Future<Map<String, double>> _batchResolveSalariesForPeriod({
    required List<String> staffIds,
    required Map<String, DocumentSnapshot> staffDocsById,
    required DateTime periodEnd,
  }) async {
    if (staffIds.isEmpty) return {};
    final Map<String, double> result = {};

    // Chunk into batches of 10 to stay within Firestore whereIn limit.
    for (var i = 0; i < staffIds.length; i += 10) {
      final chunk =
          staffIds.sublist(i, (i + 10).clamp(0, staffIds.length));
      try {
        final snap = await _db
            .collection('staff_compensation_history')
            .where('staffId', whereIn: chunk)
            .where('effective_at',
                isLessThanOrEqualTo: Timestamp.fromDate(periodEnd))
            .orderBy('effective_at', descending: true)
            .get();

        // For each staff ID in this chunk, keep the most-recent record.
        for (final doc in snap.docs) {
          final data = doc.data();
          final sid = data['staffId'] as String? ?? '';
          if (sid.isEmpty) continue;
          if (result.containsKey(sid)) continue; // already have the most recent
          final salary = _payrollDoubleFromValue(
            data['salary'] ?? data['monthlySalary'],
          );
          result[sid] = salary;
        }
      } catch (e) {
        debugPrint(
            '⚠️ [Payroll] Batch salary history fetch failed for chunk: $e');
        // Non-fatal: fall back to staff doc salary below.
      }
    }

    // Fill in any staff with no history record using their current salary.
    for (final sid in staffIds) {
      if (result.containsKey(sid)) continue;
      final doc = staffDocsById[sid];
      if (doc == null || !doc.exists) continue;
      final data = doc.data() as Map<String, dynamic>? ?? {};
      result[sid] = _payrollDoubleFromValue(data['salary']);
    }
    return result;
  }

  Future<double> resolveSalaryForPeriod({
    required String staffId,
    required double currentSalary,
    required DateTime periodEnd,
  }) async {
    if (staffId.trim().isEmpty) return currentSalary;
    try {
      try {
        final snap = await _db
            .collection('staff_compensation_history')
            .where('staffId', isEqualTo: staffId)
            .where('effective_at',
                isLessThanOrEqualTo: Timestamp.fromDate(periodEnd))
            .orderBy('effective_at', descending: true)
            .limit(1)
            .get();
        if (snap.docs.isNotEmpty) {
          final snapshot = snap.docs.first.data();
          if (snapshot.containsKey('salary') ||
              snapshot.containsKey('monthlySalary')) {
            return _payrollDoubleFromValue(
                snapshot['salary'] ?? snapshot['monthlySalary']);
          }
        }
      } on FirebaseException catch (fe) {
        if (fe.code == 'failed-precondition' ||
            fe.message?.contains('index') == true) {
          debugPrint(
              '⚠️ [Payroll] Index missing for staff_compensation_history, falling back to full scan');
          final snap = await _db
              .collection('staff_compensation_history')
              .where('staffId', isEqualTo: staffId)
              .limit(500)
              .get();
          Map<String, dynamic>? latest;
          DateTime? latestAt;
          for (final doc in snap.docs) {
            final data = doc.data();
            final effectiveAt = _nullableDateFromValue(data['effective_at']) ??
                _nullableDateFromValue(data['created_at']);
            if (effectiveAt == null || effectiveAt.isAfter(periodEnd)) continue;
            if (latestAt == null || effectiveAt.isAfter(latestAt)) {
              latest = data;
              latestAt = effectiveAt;
            }
          }
          final snapshot = latest;
          if (snapshot != null &&
              (snapshot.containsKey('salary') ||
                  snapshot.containsKey('monthlySalary'))) {
            return _payrollDoubleFromValue(
                snapshot['salary'] ?? snapshot['monthlySalary']);
          }
        } else {
          rethrow;
        }
      }
    } catch (e) {
      debugPrint('⚠️ [Payroll] salary history fallback for $staffId: $e');
    }
    return currentSalary;
  }

  Future<PayrollSummary> computeForStaff({
    required String staffId,
    required String staffName,
    required String staffEmail,
    required double salary,
    required DateTime startDate,
    required DateTime endDate,
    required PayrollConfigService config,
    String staffRole = '',
  }) async {
    final periodEnd = endDate;
    final snap = await _db
        .collection('attendance')
        .where('staffId', isEqualTo: staffId)
        .where('date', isGreaterThanOrEqualTo: _dateStr(startDate))
        .where('date', isLessThanOrEqualTo: _dateStr(endDate))
        .get();
    final records = snap.docs.map((d) {
      return Map<String, dynamic>.from(d.data())..['__docId'] = d.id;
    }).toList();
    List<String> staffBranchIds = [];
    DateTime? joiningDate;
    DateTime? createdAt;
    String qid = '';
    String bankName = '';
    String iban = '';
    final staffDoc = await _db.collection('staff').doc(staffId).get();
    if (staffDoc.exists) {
      final data = staffDoc.data() ?? {};
      joiningDate = _nullableDateFromValue(data['joiningDate']);
      createdAt = _nullableDateFromValue(data['createdAt']);
      qid = data['qid']?.toString().trim() ?? '';
      bankName = data['bankName']?.toString().trim() ?? '';
      iban = data['iban']?.toString().trim() ??
          (data['bankAccount']?.toString().trim() ?? '');
      if (records.isEmpty) {
        staffBranchIds = _payrollBranchIdsFromValue(data['branchIds']);
      }
    }
    if (records.isNotEmpty) {
      staffBranchIds = _normalizeBranchIds(
        records.expand((record) => _payrollBranchIdsFromValue(
              record['branchIds'],
            )),
      );
    }
    final staffPrimaryBranch =
        staffBranchIds.isNotEmpty ? staffBranchIds.first : null;
    final staffConfig = await resolveConfigForPeriod(
      config: config,
      branchId: staffPrimaryBranch,
      periodEnd: periodEnd,
    );
    final periodSalary = await resolveSalaryForPeriod(
      staffId: staffId,
      currentSalary: salary,
      periodEnd: periodEnd,
    );

    final shiftSnap = await _db
        .collection('shifts')
        .where('staffId', isEqualTo: staffId)
        .get();
    final staffShifts = shiftSnap.docs.map((d) => d.data()).toList();

    return _compute(
      staffId: staffId,
      staffName: staffName,
      staffEmail: staffEmail,
      salary: periodSalary,
      staffRole: staffRole,
      records: records,
      startDate: startDate,
      endDate: endDate,
      config: staffConfig,
      branchIds: staffBranchIds,
      shifts: staffShifts,
      joiningDate: joiningDate,
      createdAt: createdAt,
      qid: qid,
      bankName: bankName,
      iban: iban,
    );
  }

  Future<PayrollComputeResult> computeForBranch({
    required DateTime startDate,
    required DateTime endDate,
    required PayrollConfigService config,
    required List<String> branchIds,
  }) async {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    final periodEnd = endDate;
    // EC-5: chunk staff query for >10 branches
    List<QueryDocumentSnapshot> allStaffDocs = [];
    if (normalizedBranchIds.isEmpty) {
      final snap = await _db.collection('staff').get();
      allStaffDocs = snap.docs
          .where((doc) =>
              !_payrollIsDevAdminData(doc.data() as Map<String, dynamic>?))
          .toList();
    } else {
      final seenStaffIds = <String>{};
      for (var i = 0; i < normalizedBranchIds.length; i += 10) {
        final chunk = normalizedBranchIds.sublist(
            i, (i + 10).clamp(0, normalizedBranchIds.length));
        final snap = await _db
            .collection('staff')
            .where('branchIds', arrayContainsAny: chunk)
            .get();
        // Deduplicate by doc ID outside the loop (staff may belong to multiple branches in different chunks)
        for (final d in snap.docs) {
          if (seenStaffIds.add(d.id) &&
              !_payrollIsDevAdminData(d.data() as Map<String, dynamic>?)) {
            allStaffDocs.add(d);
          }
        }
      }
    }

    final startStr = _dateStr(startDate);
    final endStr = _dateStr(endDate);

    // CRIT-3: Resolve branch IDs to query for attendance.
    // If normalizedBranchIds was empty (All Branches), resolve from staff docs so we NEVER query attendance unscoped.
    final Set<String> resolvedBranches = normalizedBranchIds.isNotEmpty
        ? normalizedBranchIds.toSet()
        : allStaffDocs.expand((doc) {
            final data = doc.data() as Map<String, dynamic>? ?? {};
            return _payrollBranchIdsFromValue(data['branchIds']);
          }).toSet();

    // Chunk attendance query for >10 branches
    List<QueryDocumentSnapshot> allAttDocs = [];
    if (resolvedBranches.isNotEmpty) {
      final targetBranchIds = resolvedBranches.toList();
      final seenAttIds = <String>{};
      for (var i = 0; i < targetBranchIds.length; i += 10) {
        final chunk = targetBranchIds.sublist(
            i, (i + 10).clamp(0, targetBranchIds.length));
        final snap = await _db
            .collection('attendance')
            .where('date', isGreaterThanOrEqualTo: startStr)
            .where('date', isLessThanOrEqualTo: endStr)
            .where('branchIds', arrayContainsAny: chunk)
            .get();
        for (final d in snap.docs) {
          if (seenAttIds.add(d.id)) {
            allAttDocs.add(d);
          }
        }
      }
    } else if (normalizedBranchIds.isEmpty && allStaffDocs.isNotEmpty) {
      // Fallback only if branches could not be determined but staff exist
      final snap = await _db
          .collection('attendance')
          .where('date', isGreaterThanOrEqualTo: startStr)
          .where('date', isLessThanOrEqualTo: endStr)
          .get();
      allAttDocs = snap.docs;
    }

    final existingRunId = await findExistingPayrollRunId(
      startDate: startDate,
      endDate: endDate,
      branchIds: normalizedBranchIds,
    );

    final Map<String, String> runStatuses = {};
    final Map<String, String> alreadyProcessedStaffToBranch = {};
    try {
      final currentScopeKey = buildScopeKey(normalizedBranchIds);
      // EC-3/EC-5: Scoped query for candidate overlapping runs in the period
      final runsSnap = await _db
          .collection('payroll_runs')
          .where('year', isEqualTo: startDate.year)
          .where('month', isEqualTo: startDate.month)
          .get();

      final candidateDocs = [...runsSnap.docs];
      if (endDate.year != startDate.year || endDate.month != startDate.month) {
        final endRunsSnap = await _db
            .collection('payroll_runs')
            .where('year', isEqualTo: endDate.year)
            .where('month', isEqualTo: endDate.month)
            .get();
        final seenDocIds = candidateDocs.map((d) => d.id).toSet();
        for (final d in endRunsSnap.docs) {
          if (seenDocIds.add(d.id)) {
            candidateDocs.add(d);
          }
        }
      }

      for (final runDoc in candidateDocs) {
        final runData = runDoc.data();
        final status = runData['status']?.toString().toLowerCase().trim() ?? '';
        runStatuses[runDoc.id] = status;

        if (status == 'cancelled' ||
            status == 'voided' ||
            status == 'deleted' ||
            status == 'reopened' ||
            status == 'unlocked') {
          continue;
        }
        final runScopeKey = runData['scopeKey']?.toString() ??
            buildScopeKey(_payrollBranchIdsFromValue(runData['branchIds']));
        if (runScopeKey == currentScopeKey) {
          continue;
        }

        // Date-range overlap check (EC-3 & EC-5)
        DateTime runStart;
        if (runData.containsKey('startDate') && runData['startDate'] != null) {
          runStart = _payrollDateFromValue(runData['startDate']);
        } else {
          final m = _payrollIntFromValue(runData['month'], fallback: startDate.month);
          final y = _payrollIntFromValue(runData['year'], fallback: startDate.year);
          runStart = DateTime(y, m, 1);
        }

        DateTime runEnd;
        if (runData.containsKey('endDate') && runData['endDate'] != null) {
          runEnd = _payrollDateFromValue(runData['endDate']);
        } else {
          final m = _payrollIntFromValue(runData['month'], fallback: startDate.month);
          final y = _payrollIntFromValue(runData['year'], fallback: startDate.year);
          runEnd = DateTime(y, m + 1, 0, 23, 59, 59, 999);
        }

        final datesOverlap = (startDate.isBefore(runEnd) || startDate.isAtSameMomentAs(runEnd)) &&
            (endDate.isAfter(runStart) || endDate.isAtSameMomentAs(runStart));

        if (!datesOverlap) continue;

        final runBranches = _payrollBranchIdsFromValue(runData['branchIds']);
        final runBranchLabel =
            runBranches.isNotEmpty ? runBranches.join(', ') : 'Global';

        // Dual-read summaries: subcollection first, fallback to inline
        List<Map<String, dynamic>> summariesList =
            _payrollMapListFromValue(runData['summaries']);
        if (summariesList.isEmpty) {
          try {
            final subSnap = await _db
                .collection('payroll_runs')
                .doc(runDoc.id)
                .collection('summaries')
                .get();
            summariesList = subSnap.docs.map((d) => d.data()).toList();
          } catch (e) {
            debugPrint(
                '⚠️ [Payroll] Error loading subcollection summaries for run ${runDoc.id}: $e');
          }
        }
        for (final summary in summariesList) {
          final staffId = summary['staffId']?.toString() ?? '';
          if (staffId.isNotEmpty) {
            alreadyProcessedStaffToBranch[staffId] = runBranchLabel;
          }
        }
      }
    } catch (e) {
      debugPrint('⚠️ [Payroll] Error loading existing runs for guard check: $e');
    }

    final Map<String, List<Map<String, dynamic>>> byStaff = {};
    for (final doc in allAttDocs) {
      final data = Map<String, dynamic>.from(doc.data() as Map)
        ..['__docId'] = doc.id;
      final sid = data['staffId'] as String? ?? '';
      if (sid.isEmpty) continue;

      if (HrSafety.isPayrollLocked(data)) {
        final lockRunId = data['payrollRunId']?.toString().trim() ?? '';
        if (lockRunId.isNotEmpty && lockRunId != existingRunId) {
          final status = runStatuses[lockRunId]?.toLowerCase().trim() ?? '';
          if (status == 'cancelled' ||
              status == 'voided' ||
              status == 'deleted' ||
              status == 'reopened' ||
              status == 'unlocked') {
            // Dynamic unlock: this run is cancelled/inactive/reopened, allow this attendance record
            data['payrollLocked'] = false;
            data['payrollRunId'] = null;
          } else {
            debugPrint(
                '⚠️ [Payroll] Skip locked attendance record ${doc.id} (locked by another run: $lockRunId)');
            continue;
          }
        }
      }

      (byStaff[sid] ??= []).add(data);
    }

    // Fetch shifts for the branch(es) chunk by chunk to avoid unscoped queries
    List<QueryDocumentSnapshot> allShiftDocs = [];
    if (resolvedBranches.isNotEmpty) {
      final targetShiftBranches = resolvedBranches.toList();
      final seenShiftIds = <String>{};
      for (var i = 0; i < targetShiftBranches.length; i += 10) {
        final chunk = targetShiftBranches.sublist(
            i, (i + 10).clamp(0, targetShiftBranches.length));
        final snap = await _db
            .collection('shifts')
            .where('branchIds', arrayContainsAny: chunk)
            .get();
        for (final d in snap.docs) {
          if (seenShiftIds.add(d.id)) {
            allShiftDocs.add(d);
          }
        }
      }
    } else if (normalizedBranchIds.isEmpty && allStaffDocs.isNotEmpty) {
      final snap = await _db.collection('shifts').get();
      allShiftDocs = snap.docs;
    }

    final Map<String, List<Map<String, dynamic>>> shiftsByStaff = {};
    for (final doc in allShiftDocs) {
      final data = doc.data() as Map<String, dynamic>;
      final sid = data['staffId'] as String? ?? '';
      if (sid.isEmpty) continue;
      (shiftsByStaff[sid] ??= []).add(data);
    }

    final Map<String, DocumentSnapshot> staffDocsById = {
      for (final doc in allStaffDocs) doc.id: doc,
    };
    final missingStaffIds = byStaff.keys.where((sid) => !staffDocsById.containsKey(sid)).toList();
    if (missingStaffIds.isNotEmpty) {
      for (var i = 0; i < missingStaffIds.length; i += 10) {
        final chunk = missingStaffIds.sublist(
          i,
          (i + 10 < missingStaffIds.length) ? i + 10 : missingStaffIds.length,
        );
        final snap = await _db
            .collection('staff')
            .where(FieldPath.documentId, whereIn: chunk)
            .get();
        for (final doc in snap.docs) {
          staffDocsById[doc.id] = doc;
        }
      }
    }

    final allStaffIds = staffDocsById.keys.toList();
    final Map<String, double> resolvedSalaries =
        await _batchResolveSalariesForPeriod(
      staffIds: allStaffIds,
      staffDocsById: staffDocsById,
      periodEnd: periodEnd,
    );

    final summaries = <PayrollSummary>[];
    int alreadyProcessedCount = 0;
    for (final staffDoc in staffDocsById.values) {
      final sd = staffDoc.data() as Map<String, dynamic>? ?? {};
      final sid = staffDoc.id;
      if (alreadyProcessedStaffToBranch.containsKey(sid)) {
        debugPrint(
            '⚠️ [PayrollService] Staff $sid already processed in payroll run for branch: ${alreadyProcessedStaffToBranch[sid]}. Skipping.');
        alreadyProcessedCount++;
        continue;
      }
      final staffRecords = byStaff[sid] ?? const <Map<String, dynamic>>[];
      if (sd['isActive'] == false && staffRecords.isEmpty) continue;
      final staffBranchIds = _payrollBranchIdsFromValue(sd['branchIds']);
      final recordBranchIds = _normalizeBranchIds(
        staffRecords.expand((record) => _payrollBranchIdsFromValue(
              record['branchIds'],
            )),
      );
      final payrollBranchIds =
          _normalizeBranchIds([...staffBranchIds, ...recordBranchIds]);
      final staffPrimaryBranch =
          payrollBranchIds.isNotEmpty ? payrollBranchIds.first : null;
      final staffConfig = await resolveConfigForPeriod(
        config: config,
        branchId: staffPrimaryBranch,
        periodEnd: periodEnd,
      );
      // Use pre-fetched salary; fall back to current staff doc salary.
      final salary =
          resolvedSalaries[sid] ?? _payrollDoubleFromValue(sd['salary']);

      summaries.add(_compute(
        staffId: sid,
        staffName: sd['name'] as String? ?? sid,
        staffEmail: sd['email'] as String? ?? sid,
        staffRole: sd['isActive'] == false
            ? '${sd['role'] ?? 'Staff'} (Inactive)'
            : (sd['role'] as String? ?? ''),
        salary: salary,
        records: staffRecords,
        startDate: startDate,
        endDate: endDate,
        config: staffConfig,
        branchIds: payrollBranchIds,
        shifts: shiftsByStaff[sid] ?? const [],
        joiningDate: _nullableDateFromValue(sd['joiningDate']),
        createdAt: _nullableDateFromValue(sd['createdAt']),
        terminationDate: _nullableDateFromValue(sd['terminationDate'] ?? sd['resignationDate'] ?? sd['inactiveAt']),
        qid: sd['qid']?.toString().trim() ?? '',
        bankName: sd['bankName']?.toString().trim() ?? '',
        iban: sd['iban']?.toString().trim() ??
            (sd['bankAccount']?.toString().trim() ?? ''),
      ));
    }
    summaries.sort((a, b) => a.staffName.compareTo(b.staffName));
    return PayrollComputeResult(
      summaries: summaries,
      alreadyProcessedCount: alreadyProcessedCount,
    );
  }

  Future<String> savePayrollRun({
    required DateTime startDate,
    required DateTime endDate,
    required String runBy,
    required List<PayrollSummary> summaries,
    required List<String> branchIds,
    required PayrollConfigService config,
    String? existingRunId,
    bool forceRegenerate = false,
  }) async {
    if (_saveInProgress) {
      throw Exception('A payroll save operation is already in progress. Please wait.');
    }
    _saveInProgress = true;
    try {
      await ConnectionUtils.requireOnline(action: 'save payroll runs');
      await _assertPayrollExpenseCreationEnabled();
      final month = startDate.month;
      final year = startDate.year;
      final requestedBranchIds = _normalizeBranchIds(branchIds);
      final normalizedBranchIds = requestedBranchIds.isNotEmpty
          ? requestedBranchIds
          : _normalizeBranchIds(summaries.expand((summary) => summary.branchIds));
      if (normalizedBranchIds.isEmpty) {
        throw Exception('Payroll run must be assigned to at least one branch.');
      }
      final scopeKey = buildScopeKey(normalizedBranchIds);
      final totalNetPay = summaries.fold<double>(0, (a, s) => a + s.netPay);
      final totalGrossPay =
          summaries.fold<double>(0, (a, s) => a + s.totalGrossEarnings);
      final totalDeductions =
          summaries.fold<double>(0, (a, s) => a + s.totalDeductions);
      final totalBasePay =
          summaries.fold<double>(0, (a, s) => a + s.grossBasePay);
      final totalAllowancePay = summaries.fold<double>(
          0, (a, s) => a + s.housingAllowance + s.transportAllowance);
      final totalOvertimePay =
          summaries.fold<double>(0, (a, s) => a + s.overtimePay);
      final periodStr = '${DateFormat('dd MMM yyyy').format(startDate)} - ${DateFormat('dd MMM yyyy').format(endDate)}';

      final runDocId = existingRunId?.trim().isNotEmpty == true
          ? existingRunId!.trim()
          : buildPayrollRunId(
              startDate: startDate, endDate: endDate, branchIds: normalizedBranchIds);
      final docRef = _db.collection('payroll_runs').doc(runDocId);

      final payrollPeriodEnd = endDate;
      final defaultConfigSnapshot = (await resolveConfigForPeriod(
        config: config,
        periodEnd: payrollPeriodEnd,
      ));
      final defaultConfigValidation =
          PayrollConfigValidationResult.validate(defaultConfigSnapshot);
      if (!defaultConfigValidation.isValid) {
        throw Exception(
            '${defaultConfigValidation.reason}: ${defaultConfigValidation.message}');
      }
      final configSnapshotsByBranch = <String, dynamic>{};
      for (final branchId in normalizedBranchIds) {
        final branchConfig = await resolveConfigForPeriod(
          config: config,
          branchId: branchId,
          periodEnd: payrollPeriodEnd,
        );
        final branchValidation = PayrollConfigValidationResult.validate(
          branchConfig,
        );
        if (!branchValidation.isValid) {
          throw Exception(
              '${branchValidation.reason}: ${branchValidation.message}');
        }
        configSnapshotsByBranch[branchId] = branchConfig.toMap();
      }
      final defaultConfigMap = defaultConfigSnapshot.toMap();

      final runAtTime = DateTime.now();

      // In production runtime, route to server-authoritative finalizePayrollRun
      if (_mutationService != null || !kDebugMode) {
        try {
          final res = await (_mutationService ?? AttendanceMutationService()).finalizePayrollRun(
            startDate: DateFormat('yyyy-MM-dd').format(startDate),
            endDate: DateFormat('yyyy-MM-dd').format(endDate),
            branchIds: normalizedBranchIds,
            summaries: summaries.map((s) => s.toMap()).toList(),
            configSnapshot: defaultConfigMap,
            existingRunId: existingRunId,
            forceRegenerate: forceRegenerate,
          );
          final finalizedRunId = res['runDocId']?.toString() ?? runDocId;
          debugPrint('✅ [Payroll] Finalized via Cloud Function: $finalizedRunId');
          return finalizedRunId;
        } catch (e) {
          debugPrint('❌ [Payroll] Cloud Function finalizePayrollRun failed: $e');
          rethrow;
        }
      }

      await _db.runTransaction((transaction) async {
        final existingRun = await transaction.get(docRef);
        final existingRunData = existingRun.data();
        final existingStatus =
            existingRunData?['status']?.toString().toLowerCase().trim() ?? '';
        final isReopenedOrVoid = existingStatus == 'reopened' ||
            existingStatus == 'unlocked' ||
            existingStatus == 'cancelled' ||
            existingStatus == 'voided';
        if (existingRun.exists && !forceRegenerate && !isReopenedOrVoid) {
          throw Exception(
              'This payroll period is already approved and locked. Add an adjustment instead of regenerating the run.');
        }

        // CRIT-1 & EC-3: Scoped candidate query for the same month/year (+ cross-month if applicable)
        final sameMonthQuery = await _db
            .collection('payroll_runs')
            .where('year', isEqualTo: year)
            .where('month', isEqualTo: month)
            .get();

        final List<QueryDocumentSnapshot<Map<String, dynamic>>> candidateDocs = [
          ...sameMonthQuery.docs
        ];
        if (endDate.year != year || endDate.month != month) {
          final endMonthQuery = await _db
              .collection('payroll_runs')
              .where('year', isEqualTo: endDate.year)
              .where('month', isEqualTo: endDate.month)
              .get();
          final seenDocIds = candidateDocs.map((d) => d.id).toSet();
          for (final d in endMonthQuery.docs) {
            if (seenDocIds.add(d.id)) {
              candidateDocs.add(d);
            }
          }
        }

        for (final doc in candidateDocs) {
          if (doc.id == runDocId) continue;
          final previewData = doc.data();
          final previewStatus =
              previewData['status']?.toString().toLowerCase().trim() ?? '';
          if (previewStatus == 'cancelled' ||
              previewStatus == 'voided' ||
              previewStatus == 'deleted' ||
              previewStatus == 'reopened' ||
              previewStatus == 'unlocked') {
            continue;
          }

          final runBranches = _normalizeBranchIds(
              _payrollBranchIdsFromValue(previewData['branchIds']));
          final branchIntersection =
              normalizedBranchIds.toSet().intersection(runBranches.toSet());

          // Determine date bounds
          final runMonth =
              _payrollIntFromValue(previewData['month'], fallback: month);
          final runYear =
              _payrollIntFromValue(previewData['year'], fallback: year);
          DateTime runStart;
          if (previewData.containsKey('startDate') &&
              previewData['startDate'] != null) {
            runStart = _payrollDateFromValue(previewData['startDate']);
          } else {
            runStart = DateTime(runYear, runMonth, 1);
          }

          DateTime runEnd;
          if (previewData.containsKey('endDate') &&
              previewData['endDate'] != null) {
            runEnd = _payrollDateFromValue(previewData['endDate']);
          } else {
            runEnd = DateTime(runYear, runMonth + 1, 0, 23, 59, 59, 999);
          }

          final datesOverlap =
              (startDate.isBefore(runEnd) || startDate.isAtSameMomentAs(runEnd)) &&
                  (endDate.isAfter(runStart) || endDate.isAtSameMomentAs(runStart));

          if (!datesOverlap) continue;

          // Only transaction.get for candidate runs that have date overlap!
          final runDoc = await transaction.get(doc.reference);
          final runData = runDoc.data();
          if (runData == null) continue;

          final status =
              runData['status']?.toString().toLowerCase().trim() ?? '';
          if (status == 'cancelled' ||
              status == 'voided' ||
              status == 'deleted') {
            continue;
          }

          // 1. Double-payment check (within overlapping date range)
          final summariesList = _payrollMapListFromValue(runData['summaries']);
          for (final summary in summariesList) {
            final staffId = summary['staffId']?.toString() ?? '';
            if (staffId.isNotEmpty &&
                summaries.any((s) => s.staffId == staffId)) {
              throw Exception(
                  'Staff member $staffId has already been processed in another payroll run for this period (Run ID: ${doc.id}).');
            }
          }

          // 2. Overlap check on branches
          if (branchIntersection.isNotEmpty) {
            throw Exception(
                'This payroll period overlaps with an existing payroll run (ID: ${doc.id}) for one or more of the selected branches.');
          }
        }

        final existingAdjustments =
            _parseAdjustments(existingRunData?['adjustments']);
        final adjustedTotalNetPay =
            _adjustedTotalNetPay(totalNetPay, existingAdjustments);
        final linkedExpenseId =
            (existingRunData?['linkedExpenseId'] as String?)?.trim().isNotEmpty ==
                    true
                ? (existingRunData!['linkedExpenseId'] as String).trim()
                : 'payroll_$runDocId';
        final expenseRef = _db.collection('expenses').doc(linkedExpenseId);
        final expenseSnap = await transaction.get(expenseRef);
        final expenseData = expenseSnap.data() ?? <String, dynamic>{};
        final paymentHistory = _payrollMapListFromValue(
          expenseData['paymentHistory'],
        );
        final paidAmount = _expensePaymentTotal(expenseData);
        if (existingRun.exists &&
            forceRegenerate &&
            (paidAmount > 0.01 ||
                const {
                  'paid',
                  'partial',
                  'cancelled',
                  'voided',
                  'manager_review_required',
                }.contains(HrSafety.normalizeStatus(
                  expenseData['payableStatus'],
                )))) {
          throw Exception(
            'This payroll expense already has payment or review history. Manager review is required.',
          );
        }

        final runData = <String, dynamic>{
          'month': month,
          'year': year,
          'startDate': Timestamp.fromDate(startDate),
          'endDate': Timestamp.fromDate(endDate),
          'branchIds': normalizedBranchIds,
          'scopeKey': scopeKey,
          'runBy': runBy,
          'runAt': FieldValue.serverTimestamp(),
          'staffCount': summaries.length,
          'totalNetPay': totalNetPay,
          'adjustedTotalNetPay': adjustedTotalNetPay,
          'totalGrossPay': totalGrossPay,
          'totalDeductions': totalDeductions,
          'totalBasePay': totalBasePay,
          'totalAllowancePay': totalAllowancePay,
          'totalOvertimePay': totalOvertimePay,
          // CRIT-2: Dual-write inline summaries if small enough, or strip bulky attendance snapshot to avoid 1 MiB limit
          'summaries': summaries.length <= 80
              ? summaries.map((s) {
                  final map = s.toMap();
                  map['computedAt'] = Timestamp.fromDate(runAtTime);
                  return map;
                }).toList()
              : summaries.map((s) {
                  final map = s.toMap()..remove('attendanceSnapshot');
                  map['computedAt'] = Timestamp.fromDate(runAtTime);
                  return map;
                }).toList(),
          'status': 'approved',
          'isLocked': true,
          'lockedAt': FieldValue.serverTimestamp(),
          'lockedBy': runBy,
          'configSnapshot': defaultConfigMap,
          'configSnapshotsByBranch': configSnapshotsByBranch,
          'linkedExpenseId': linkedExpenseId,
          'updatedAt': FieldValue.serverTimestamp(),
        };
        if (!existingRun.exists) {
          runData['createdAt'] = FieldValue.serverTimestamp();
          runData['revision'] = 1;
        } else {
          runData['revision'] = FieldValue.increment(1);
        }

        final generatedExpenseData = _buildLinkedPayrollExpenseData(
          title: 'Payroll Run - $periodStr',
          runId: runDocId,
          runBy: runBy,
          amount: adjustedTotalNetPay,
          baseAmount: totalNetPay,
          grossAmount: totalGrossPay,
          deductionsAmount: totalDeductions,
          basePayAmount: totalBasePay,
          allowanceAmount: totalAllowancePay,
          overtimeAmount: totalOvertimePay,
          staffCount: summaries.length,
          branchIds: normalizedBranchIds,
          payrollPeriodEnd: payrollPeriodEnd,
          month: month,
          year: year,
          scopeKey: scopeKey,
          isNew: !existingRun.exists,
        );
        final payableStatus = paidAmount <= 0.01
            ? 'payable'
            : (paidAmount >= adjustedTotalNetPay - 0.01 ? 'paid' : 'partial');
        final balanceDue = (adjustedTotalNetPay - paidAmount)
            .clamp(0.0, double.infinity)
            .toDouble();

        transaction.set(docRef, runData, SetOptions(merge: true));
        transaction.set(
          expenseRef,
          {
            ...generatedExpenseData,
            'paymentHistory': paymentHistory,
            'paidAmount': paidAmount,
            'balanceDue': balanceDue,
            'payableStatus': payableStatus,
            'status': payableStatus == 'paid' ? 'completed' : 'active',
          },
          SetOptions(merge: true),
        );
      });

      // CRIT-2: Write individual staff summaries to subcollection outside transaction
      await _saveSummariesSubcollection(
        runId: runDocId,
        summaries: summaries,
        runAtTime: runAtTime,
      );

      // HIGH-2: Wrap attendance locking outside the transaction in try/catch.
      // A partial lock is non-fatal; the payroll run itself is already committed.
      // The attendanceLockStatus field lets reconciliation processes detect and retry.
      try {
        await _lockAttendanceForPayrollRun(
          runId: runDocId,
          startDate: startDate,
          endDate: endDate,
          scopeKey: scopeKey,
          runBy: runBy,
          summaries: summaries,
        );
        await _db.collection('payroll_runs').doc(runDocId).update({
          'attendanceLockStatus': 'complete',
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } catch (lockError) {
        debugPrint('⚠️ [Payroll] Attendance locking incomplete: $lockError');
        try {
          await _db.collection('payroll_runs').doc(runDocId).update({
            'attendanceLockStatus': 'partial',
            'attendanceLockError': lockError.toString().substring(
              0,
              lockError.toString().length.clamp(0, 500),
            ),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        } catch (_) {
          // Best-effort status update — do not surface to user
        }
      }
      await _auditPayrollEvent(
        type: 'payroll_run_saved',
        runId: runDocId,
        actor: runBy,
        data: {
          'month': month,
          'year': year,
          'startDate': Timestamp.fromDate(startDate),
          'endDate': Timestamp.fromDate(endDate),
          'branchIds': normalizedBranchIds,
          'staffCount': summaries.length,
          'totalNetPay': totalNetPay,
        },
      );

      debugPrint(
          '✅ [Payroll] Run saved via transaction: $runDocId (${summaries.length} staff)');
      return runDocId;
    } finally {
      _saveInProgress = false;
    }
  }

  Future<void> _saveSummariesSubcollection({
    required String runId,
    required List<PayrollSummary> summaries,
    required DateTime runAtTime,
  }) async {
    final summariesRef =
        _db.collection('payroll_runs').doc(runId).collection('summaries');

    // Prune orphaned subcollection docs from prior runs (e.g. if roster changed upon recalculation)
    try {
      final existingDocs = await summariesRef.get();
      final newStaffIds = summaries.map((s) => s.staffId).toSet();
      for (final doc in existingDocs.docs) {
        if (!newStaffIds.contains(doc.id)) {
          await doc.reference.delete();
        }
      }
    } catch (e) {
      debugPrint('⚠️ [Payroll] Error pruning subcollection summaries: $e');
    }

    for (var i = 0; i < summaries.length; i += 400) {
      final batch = _db.batch();
      final chunk =
          summaries.sublist(i, (i + 400).clamp(0, summaries.length));
      for (final s in chunk) {
        final docRef = summariesRef.doc(s.staffId);
        final map = s.toMap();
        map['computedAt'] = Timestamp.fromDate(runAtTime);
        batch.set(docRef, map, SetOptions(merge: true));
      }
      await batch.commit();
    }
  }

  Future<List<PayrollSummary>> fetchSummariesForRun(String runId) async {
    if (runId.trim().isEmpty) return [];
    try {
      final subSnap = await _db
          .collection('payroll_runs')
          .doc(runId)
          .collection('summaries')
          .get();
      if (subSnap.docs.isNotEmpty) {
        return subSnap.docs
            .map((d) => PayrollSummary.fromMap(d.data()))
            .toList();
      }
    } catch (e) {
      debugPrint('⚠️ [Payroll] Error fetching subcollection summaries: $e');
    }
    try {
      final docSnap = await _db.collection('payroll_runs').doc(runId).get();
      final data = docSnap.data();
      if (data != null) {
        return _payrollMapListFromValue(data['summaries'])
            .map(PayrollSummary.fromMap)
            .toList();
      }
    } catch (e) {
      debugPrint('⚠️ [Payroll] Error fetching inline summaries: $e');
    }
    return [];
  }

  Future<PayrollAdjustmentPolicy> getAdjustmentPolicy({
    required String runId,
    required String staffId,
  }) async {
    if (runId.trim().isEmpty || staffId.trim().isEmpty) {
      return const PayrollAdjustmentPolicy(
        isAllowed: false,
        isPaymentLocked: false,
        message: 'Payroll run or staff reference is missing.',
        runStatus: 'missing',
        expenseStatus: 'unknown',
        payableStatus: 'unknown',
        paidAmount: 0,
        balanceDue: 0,
      );
    }
    try {
      final runSnap = await _db.collection('payroll_runs').doc(runId).get();
      if (!runSnap.exists) {
        return const PayrollAdjustmentPolicy(
          isAllowed: false,
          isPaymentLocked: false,
          message: 'Payroll run was not found. Please refresh history.',
          runStatus: 'missing',
          expenseStatus: 'unknown',
          payableStatus: 'unknown',
          paidAmount: 0,
          balanceDue: 0,
        );
      }
      final data = runSnap.data() ?? {};
      final status = HrSafety.normalizeStatus(data['status']);
      if (!_payrollRunAllowsAdjustmentOrCorrection(status)) {
        return PayrollAdjustmentPolicy(
          isAllowed: false,
          isPaymentLocked: false,
          message:
              'This payroll run is closed or under review. Create a manager review item instead.',
          runStatus: status,
          expenseStatus: 'unknown',
          payableStatus: 'unknown',
          paidAmount: 0,
          balanceDue: 0,
        );
      }

      final linkedExpenseId = data['linkedExpenseId'] as String?;
      Map<String, dynamic>? expenseData;
      if (linkedExpenseId != null && linkedExpenseId.trim().isNotEmpty) {
        final expSnap =
            await _db.collection('expenses').doc(linkedExpenseId.trim()).get();
        if (expSnap.exists) {
          expenseData = expSnap.data() ?? {};
        }
      }

      final expenseStatus = HrSafety.normalizeStatus(expenseData?['status']);
      final payableStatus =
          HrSafety.normalizeStatus(expenseData?['payableStatus']);
      final paidAmount =
          expenseData == null ? 0.0 : _expensePaymentTotal(expenseData);
      final balanceDue = expenseData == null
          ? 0.0
          : _payrollDoubleFromValue(expenseData['balanceDue']);
      final isLocked = _expenseHasPaymentHistory(expenseData) ||
          const {'paid', 'partial', 'completed', 'paid_partial'}
              .contains(status);
      final isClosed = _expenseIsClosedForAdjustment(expenseData);
      if (isClosed) {
        return PayrollAdjustmentPolicy(
          isAllowed: false,
          isPaymentLocked: true,
          message:
              'This payroll expense is already cancelled, voided, or under manager review.',
          runStatus: status,
          expenseStatus: expenseStatus,
          payableStatus: payableStatus,
          paidAmount: paidAmount,
          balanceDue: balanceDue,
        );
      }
      return PayrollAdjustmentPolicy(
        isAllowed: true,
        isPaymentLocked: isLocked,
        message: isLocked
            ? 'This payroll has payment history. New changes will be recorded as a correction.'
            : 'This payroll is still unpaid. Adjustments can update the payroll payable directly.',
        runStatus: status,
        expenseStatus: expenseStatus.isEmpty ? 'active' : expenseStatus,
        payableStatus: payableStatus.isEmpty ? 'payable' : payableStatus,
        paidAmount: paidAmount,
        balanceDue: balanceDue,
      );
    } catch (e, stack) {
      debugPrint('Payroll adjustment policy load failed: $e\n$stack');
      return const PayrollAdjustmentPolicy(
        isAllowed: false,
        isPaymentLocked: false,
        message:
            'Could not check the latest payroll state. Refresh and try again.',
        runStatus: 'unknown',
        expenseStatus: 'unknown',
        payableStatus: 'unknown',
        paidAmount: 0,
        balanceDue: 0,
      );
    }
  }

  Future<PayrollAdjustmentResult> addAdjustment({
    required String runId,
    required String staffId,
    required String type,
    required String label,
    required double amount,
    required String addedBy,
    String? operationId,
  }) async {
    await ConnectionUtils.requireOnline(action: 'add payroll adjustments');
    await _assertPayrollExpenseCreationEnabled();
    _validateAdjustmentInput(
      runId: runId,
      staffId: staffId,
      type: type,
      label: label,
      amount: amount,
    );

    // Route through server-authoritative Cloud Function in production
    // (payroll_runs has allow write: if false in Firestore security rules).
    if (_mutationService != null || !kDebugMode) {
      final cleanOpId = operationId?.trim().isNotEmpty == true
          ? operationId!.trim()
          : const Uuid().v4();
      try {
        final res = await (_mutationService ?? AttendanceMutationService())
            .applyPayrollAdjustment(
          runId: runId.trim(),
          staffId: staffId.trim(),
          type: type.trim().toLowerCase(),
          label: label.trim(),
          amount: amount,
          operationId: cleanOpId,
        );
        return PayrollAdjustmentResult(
          mode: PayrollAdjustmentMode.directUnpaid,
          operationId: res['adjustmentId']?.toString() ?? cleanOpId,
          message: 'Payroll adjustment applied successfully.',
        );
      } catch (e) {
        debugPrint('❌ [Payroll] Cloud Function applyPayrollAdjustment failed: $e');
        rethrow;
      }
    }

    final docRef = _db.collection('payroll_runs').doc(runId);
    final result =
        await _db.runTransaction<PayrollAdjustmentResult>((tx) async {
      try {
        final snap = await tx.get(docRef);
        if (!snap.exists) {
          throw Exception('Payroll run was not found. Please refresh history.');
        }

        final data = snap.data() as Map<String, dynamic>;
        final runStatus = HrSafety.normalizeStatus(data['status']);
        if (!_payrollRunAllowsAdjustmentOrCorrection(runStatus)) {
          throw Exception(
              'This payroll run is closed or under review. Create a manager review item instead.');
        }

        // Safer cast for web
        final rawAdj = data['adjustments'];
        final Map<String, dynamic> adjMap =
            rawAdj is Map ? Map<String, dynamic>.from(rawAdj) : {};

        final rawStaffAdj = adjMap[staffId];
        final list = List<Map<String, dynamic>>.from(
            (rawStaffAdj is List ? rawStaffAdj : [])
                .map((e) => Map<String, dynamic>.from(e as Map)));

        final normalizedOperationId =
            operationId?.trim().isNotEmpty == true ? operationId!.trim() : '';
        if (normalizedOperationId.isNotEmpty &&
            list.any((a) => a['operationId'] == normalizedOperationId)) {
          return PayrollAdjustmentResult(
            mode: PayrollAdjustmentMode.directUnpaid,
            operationId: normalizedOperationId,
            message: 'Adjustment already recorded.',
          );
        }
        final String adjustmentId = normalizedOperationId.isNotEmpty
            ? normalizedOperationId
            : _db.collection('payroll_runs').doc().id;

        final linkedExpenseId = data['linkedExpenseId'] as String?;
        DocumentReference? expRef;
        DocumentSnapshot? expSnap;
        Map<String, dynamic>? expData;
        if (linkedExpenseId != null && linkedExpenseId.isNotEmpty) {
          expRef = _db.collection('expenses').doc(linkedExpenseId);
          expSnap = await tx.get(expRef);
          if (expSnap.exists) {
            expData = expSnap.data() as Map<String, dynamic>? ?? {};
          }
        }

        final expenseClosed = _expenseIsClosedForAdjustment(expData);
        if (expenseClosed) {
          throw Exception(
              'This payroll expense is already cancelled, voided, or under manager review.');
        }
        final isPaymentLocked = _expenseHasPaymentHistory(expData) ||
            const {'paid', 'partial', 'completed', 'paid_partial'}
                .contains(runStatus);

        if (isPaymentLocked) {
          final mode = HrSafety.normalizeStatus(type) == 'deduction'
              ? PayrollAdjustmentMode.paidRecoveryReview
              : PayrollAdjustmentMode.paidCorrectionPayable;
          final correctionRef =
              _db.collection('payroll_corrections').doc(adjustmentId);
          final existingCorrection = await tx.get(correctionRef);
          if (existingCorrection.exists) {
            final existing = existingCorrection.data() ?? {};
            return PayrollAdjustmentResult(
              mode: mode,
              operationId: adjustmentId,
              correctionRecordId: correctionRef.id,
              correctionExpenseId:
                  existing['correctionExpenseId']?.toString().trim().isEmpty ==
                          false
                      ? existing['correctionExpenseId'].toString().trim()
                      : null,
              message: mode == PayrollAdjustmentMode.paidCorrectionPayable
                  ? 'Correction payable already exists.'
                  : 'Recovery review already exists.',
            );
          }

          final staffData = _staffSummaryForAdjustment(data, staffId);
          final branchIds = _payrollBranchIdsFromValue(
            staffData['branchIds'] ?? data['branchIds'],
          );
          final correctionExpenseId =
              mode == PayrollAdjustmentMode.paidCorrectionPayable
                  ? 'payroll_correction_$adjustmentId'
                  : null;
          final correctionSummary = _buildPayrollCorrectionSummary(
            id: adjustmentId,
            operationId: adjustmentId,
            mode: mode,
            type: type,
            label: label,
            amount: amount,
            addedBy: addedBy,
            correctionExpenseId: correctionExpenseId,
          );
          final correctionRecord = _buildPayrollCorrectionRecord(
            id: adjustmentId,
            runId: runId,
            runData: data,
            staffId: staffId,
            staffData: staffData,
            mode: mode,
            type: type,
            label: label,
            amount: amount,
            addedBy: addedBy,
            operationId: adjustmentId,
            sourceExpenseId: linkedExpenseId,
            correctionExpenseId: correctionExpenseId,
            sourceExpenseData: expData,
          );

          final corrections = _parseAdjustments(data['corrections']);
          final staffCorrections =
              List<Map<String, dynamic>>.from(corrections[staffId] ?? []);
          if (!staffCorrections
              .any((entry) => entry['operationId'] == adjustmentId)) {
            staffCorrections.add(correctionSummary);
          }
          final newCorrectionMap = Map<String, dynamic>.from(corrections);
          newCorrectionMap[staffId] = staffCorrections;

          tx.set(correctionRef, correctionRecord);
          if (mode == PayrollAdjustmentMode.paidCorrectionPayable &&
              correctionExpenseId != null) {
            final correctionExpenseRef =
                _db.collection('expenses').doc(correctionExpenseId);
            tx.set(
              correctionExpenseRef,
              _buildPayrollCorrectionExpenseData(
                title:
                    'Payroll Correction - ${staffData['staffName']} - ${_periodLabel(_payrollIntFromValue(data['month'], fallback: 1), _payrollIntFromValue(data['year'], fallback: DateTime.now().year))}',
                amount: amount,
                runId: runId,
                correctionId: adjustmentId,
                staffId: staffId,
                staffName: staffData['staffName']?.toString() ?? staffId,
                branchIds: branchIds,
                createdBy: addedBy,
                month: _payrollIntFromValue(data['month'], fallback: 1),
                year: _payrollIntFromValue(
                  data['year'],
                  fallback: DateTime.now().year,
                ),
                scopeKey: data['scopeKey']?.toString() ?? '',
              ),
              SetOptions(merge: true),
            );
          }

          tx.update(docRef, {
            'corrections': newCorrectionMap,
            'hasCorrections': true,
            'latestCorrectionAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          });

          return PayrollAdjustmentResult(
            mode: mode,
            operationId: adjustmentId,
            correctionRecordId: correctionRef.id,
            correctionExpenseId: correctionExpenseId,
            message: mode == PayrollAdjustmentMode.paidCorrectionPayable
                ? 'Correction payable created. Original payroll payment history is unchanged.'
                : 'Recovery review recorded for manager follow-up.',
          );
        }

        _assertPayrollRunMutableForAdjustment(data);
        if (expData != null) {
          _assertLinkedExpenseMutableForAdjustment(expData);
        }

        final staffData = _staffSummaryForAdjustment(data, staffId);
        final staffBaseNet = _payrollDoubleFromValue(staffData['netPay']);

        // Calculate current net pay for this staff member including prior adjustments
        double currentStaffNet = staffBaseNet;
        for (final a in list) {
          final amt = _payrollDoubleFromValue(a['amount']);
          if (a['type'] == 'bonus') {
            currentStaffNet += amt;
          } else if (a['type'] == 'deduction') {
            currentStaffNet -= amt;
          }
        }

        if (type == 'deduction' && amount > currentStaffNet) {
          throw StateError(
            'Deduction amount ($amount) cannot exceed staff member\'s net pay ($currentStaffNet).',
          );
        }

        list.add({
          'id': adjustmentId,
          'operationId': adjustmentId,
          'type': type,
          'label': label,
          'amount': amount,
          'addedBy': addedBy,
          'addedAt': Timestamp.now(),
        });

        final newAdjMap = Map<String, dynamic>.from(adjMap);
        newAdjMap[staffId] = list;

        double adjustedTotal = (data['totalNetPay'] as num?)?.toDouble() ?? 0;
        // CRIT-A: Guard against NaN/Infinity/negative corruption on base total
        if (!adjustedTotal.isFinite || adjustedTotal < 0) adjustedTotal = 0;
        for (final l in newAdjMap.values) {
          if (l is List) {
            for (final a in l) {
              if (a is Map) {
                final amt = (a['amount'] as num?)?.toDouble() ?? 0;
                adjustedTotal += (a['type'] == 'bonus') ? amt : -amt;
              }
            }
          }
        }

        if (adjustedTotal < 0) {
          throw StateError(
            'Adjustments would result in a negative payroll total ($adjustedTotal). Deduction cannot exceed net pay.',
          );
        }

        tx.update(docRef, {
          'adjustments': newAdjMap,
          'adjustedTotalNetPay': adjustedTotal,
          'updatedAt': FieldValue.serverTimestamp(),
        });

        if (expSnap != null && expSnap.exists && expRef != null) {
          final expData = expSnap.data() as Map<String, dynamic>? ?? {};
          final payments = expData['paymentHistory'] as List? ?? const [];
          final paidAmount = payments.fold<double>(0.0, (runningSum, raw) {
            if (raw is! Map) return runningSum;
            return runningSum + _payrollDoubleFromValue(raw['amount']);
          });
          final balanceDue = (adjustedTotal - paidAmount)
              .clamp(0.0, double.infinity)
              .toDouble();
          tx.update(expRef, {
            'amount': adjustedTotal,
            'basePayrollAmount': _payrollDoubleFromValue(data['totalNetPay']),
            'payrollBreakdown.adjustedNetPay': adjustedTotal,
            'payrollBreakdown.netPay': _payrollDoubleFromValue(data['totalNetPay']),
            'status': balanceDue <= 0.01 ? 'completed' : 'active',
            'frequency': 'oneTime',
            'lastPaidDate': expData['lastPaidDate'],
            'nextDueDate': null,
            'paidAmount': paidAmount,
            'balanceDue': balanceDue,
            'payableStatus': balanceDue <= 0.01
                ? 'paid'
                : (paidAmount > 0 ? 'partial' : 'payable'),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
        return PayrollAdjustmentResult(
          mode: PayrollAdjustmentMode.directUnpaid,
          operationId: adjustmentId,
          message: 'Payroll adjustment saved.',
        );
      } catch (e, st) {
        debugPrint('🔥 [PayrollService] TX ADD CRASH: $e\n$st');
        rethrow;
      }
    }).timeout(const Duration(seconds: 15), onTimeout: () {
      throw Exception('Add adjustment timed out. Please try again.');
    });
    await _auditPayrollEvent(
      type: result.mode == PayrollAdjustmentMode.directUnpaid
          ? 'payroll_adjustment_added'
          : 'payroll_correction_created',
      runId: runId,
      actor: addedBy,
      data: {
        'staffId': staffId,
        'type': type,
        'label': label,
        'amount': amount,
        'mode': result.mode.key,
        'operationId': result.operationId,
        if (result.correctionRecordId != null)
          'correctionRecordId': result.correctionRecordId,
        if (result.correctionExpenseId != null)
          'correctionExpenseId': result.correctionExpenseId,
      },
    );
    return result;
  }

  Future<void> removeAdjustment({
    required String runId,
    required String staffId,
    required Map<String, dynamic> adjustment,
    String removedBy = '',
  }) async {
    await ConnectionUtils.requireOnline(action: 'remove payroll adjustments');
    await _assertPayrollExpenseCreationEnabled();
    final cleanRunId = runId.trim();
    final cleanStaffId = staffId.trim();
    if (cleanRunId.isEmpty || cleanStaffId.isEmpty) {
      throw Exception('Payroll run or staff reference is missing.');
    }

    final adjId = (adjustment['id'] ?? adjustment['operationId'])?.toString() ?? '';
    // Route to server-authoritative Cloud Function in production
    if (_mutationService != null || !kDebugMode) {
      if (adjId.isEmpty) {
        throw Exception('Adjustment ID is required for server removal.');
      }
      try {
        await (_mutationService ?? AttendanceMutationService()).removePayrollAdjustment(
          runId: cleanRunId,
          staffId: cleanStaffId,
          adjustmentId: adjId,
        );
        return;
      } catch (e) {
        debugPrint('❌ [Payroll] Cloud Function removePayrollAdjustment failed: $e');
        rethrow;
      }
    }

    final docRef = _db.collection('payroll_runs').doc(cleanRunId);
    await _db.runTransaction((tx) async {
      try {
        final snap = await tx.get(docRef);
        if (!snap.exists) {
          throw Exception('Payroll run was not found. Please refresh history.');
        }

        final data = snap.data() as Map<String, dynamic>;
        _assertPayrollRunMutableForAdjustment(data);
        final rawAdj = data['adjustments'];
        final Map<String, dynamic> adjMap =
            rawAdj is Map ? Map<String, dynamic>.from(rawAdj) : {};

        final rawStaffAdj = adjMap[staffId];
        final list = List<Map<String, dynamic>>.from(
            (rawStaffAdj is List ? rawStaffAdj : [])
                .map((e) => Map<String, dynamic>.from(e as Map)));

        final matchId = adjustment['id'];
        final matchType = adjustment['type'];
        final matchLabel = adjustment['label'];
        final matchAmt = (adjustment['amount'] as num?)?.toDouble();

        if (matchId != null && matchId.toString().isNotEmpty) {
          list.removeWhere((a) => a['id'] == matchId);
        } else {
          int firstMatchIndex = list.indexWhere((a) =>
              a['type'] == matchType &&
              a['label'] == matchLabel &&
              (a['amount'] as num?)?.toDouble() == matchAmt);
          if (firstMatchIndex != -1) {
            list.removeAt(firstMatchIndex);
          }
        }

        final newAdjMap = Map<String, dynamic>.from(adjMap);
        newAdjMap[staffId] = list;

        double adjustedTotal = (data['totalNetPay'] as num?)?.toDouble() ?? 0;
        // CRIT-A: Guard against NaN/Infinity/negative corruption on base total
        if (!adjustedTotal.isFinite || adjustedTotal < 0) adjustedTotal = 0;
        for (final l in newAdjMap.values) {
          if (l is List) {
            for (final a in l) {
              if (a is Map) {
                final amt = (a['amount'] as num?)?.toDouble() ?? 0;
                adjustedTotal += (a['type'] == 'bonus') ? amt : -amt;
              }
            }
          }
        }

        final linkedExpenseId = data['linkedExpenseId'] as String?;
        DocumentReference? expRef;
        DocumentSnapshot? expSnap;
        if (linkedExpenseId != null && linkedExpenseId.isNotEmpty) {
          expRef = _db.collection('expenses').doc(linkedExpenseId);
          expSnap = await tx.get(expRef);
        }
        if (expSnap != null && expSnap.exists) {
          _assertLinkedExpenseMutableForAdjustment(
            expSnap.data() as Map<String, dynamic>? ?? {},
          );
        }

        tx.update(docRef, {
          'adjustments': newAdjMap,
          'adjustedTotalNetPay': adjustedTotal,
          'updatedAt': FieldValue.serverTimestamp(),
        });

        if (expSnap != null && expSnap.exists && expRef != null) {
          final expData = expSnap.data() as Map<String, dynamic>? ?? {};
          final payments = expData['paymentHistory'] as List? ?? const [];
          final paidAmount = payments.fold<double>(0.0, (runningSum, raw) {
            if (raw is! Map) return runningSum;
            return runningSum + _payrollDoubleFromValue(raw['amount']);
          });
          final balanceDue = (adjustedTotal - paidAmount)
              .clamp(0.0, double.infinity)
              .toDouble();
          tx.update(expRef, {
            'amount': adjustedTotal,
            'basePayrollAmount': _payrollDoubleFromValue(data['totalNetPay']),
            'payrollBreakdown.adjustedNetPay': adjustedTotal,
            'payrollBreakdown.netPay': _payrollDoubleFromValue(data['totalNetPay']),
            'status': balanceDue <= 0.01 ? 'completed' : 'active',
            'frequency': 'oneTime',
            'lastPaidDate': expData['lastPaidDate'],
            'nextDueDate': null,
            'paidAmount': paidAmount,
            'balanceDue': balanceDue,
            'payableStatus': balanceDue <= 0.01
                ? 'paid'
                : (paidAmount > 0 ? 'partial' : 'payable'),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      } catch (e, st) {
        debugPrint('🔥 [PayrollService] TX REMOVE CRASH: $e\n$st');
        rethrow;
      }
    }).timeout(const Duration(seconds: 15), onTimeout: () {
      throw Exception('Remove adjustment timed out. Please try again.');
    });
    await _auditPayrollEvent(
      type: 'payroll_adjustment_removed',
      runId: runId,
      actor: removedBy,
      data: {
        'staffId': staffId,
        'adjustmentId': adjustment['id']?.toString() ?? '',
        'operationId': adjustment['operationId']?.toString() ?? '',
      },
    );
  }

  Future<PayrollRun?> getPayrollRunById(String runId) async {
    final doc = await _db.collection('payroll_runs').doc(runId).get();
    if (!doc.exists) return null;
    return PayrollRun.fromFirestore(doc);
  }

  Future<String?> findExistingPayrollRunId({
    required DateTime startDate,
    required DateTime endDate,
    required List<String> branchIds,
  }) async {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    final targetScopeKey = buildScopeKey(normalizedBranchIds);
    final deterministicId = buildPayrollRunId(
      startDate: startDate,
      endDate: endDate,
      branchIds: normalizedBranchIds,
    );

    final deterministicDoc =
        await _db.collection('payroll_runs').doc(deterministicId).get();
    if (deterministicDoc.exists) {
      final status =
          deterministicDoc.data()?['status']?.toString().toLowerCase().trim() ?? '';
      if (status != 'cancelled' && status != 'voided' && status != 'deleted') {
        return deterministicDoc.id;
      }
    }

    try {
      final snap = await _db
          .collection('payroll_runs')
          .where('scopeKey', isEqualTo: targetScopeKey)
          .get();
      for (final doc in snap.docs) {
        final data = doc.data();
        final status = data['status']?.toString().toLowerCase().trim() ?? '';
        if (status == 'cancelled' || status == 'voided' || status == 'deleted') continue;

        DateTime runStart;
        DateTime runEnd;
        if (data.containsKey('startDate') && data['startDate'] != null) {
          runStart = _payrollDateFromValue(data['startDate']);
        } else {
          final m = _payrollIntFromValue(data['month'], fallback: 1);
          final y = _payrollIntFromValue(data['year'], fallback: 2024);
          runStart = DateTime(y, m, 1);
        }

        if (data.containsKey('endDate') && data['endDate'] != null) {
          runEnd = _payrollDateFromValue(data['endDate']);
        } else {
          final m = _payrollIntFromValue(data['month'], fallback: 1);
          final y = _payrollIntFromValue(data['year'], fallback: 2024);
          runEnd = DateTime(y, m + 1, 0, 23, 59, 59, 999);
        }

        if (runStart.year == startDate.year &&
            runStart.month == startDate.month &&
            runStart.day == startDate.day &&
            runEnd.year == endDate.year &&
            runEnd.month == endDate.month &&
            runEnd.day == endDate.day) {
          return doc.id;
        }
      }
    } catch (e) {
      debugPrint('⚠️ [Payroll] scopeKey lookup fallback: $e');
    }
    return null;
  }

  Future<PayrollRun?> findOverlappingPayrollRun({
    required DateTime startDate,
    required DateTime endDate,
    required List<String> branchIds,
  }) async {
    final normalized = _normalizeBranchIds(branchIds);
    // NOTE: Do NOT bail out when normalized.isEmpty (All Branches mode).
    // An All-Branches run overlaps with ANY existing per-branch run for
    // the same period, and vice versa — a per-branch run overlaps with an
    // existing All-Branches run covering the same period.

    try {
      final List<QueryDocumentSnapshot<Map<String, dynamic>>> snapDocs = [];
      final seen = <String>{};
      var cur = DateTime(startDate.year, startDate.month, 1);
      final limit = DateTime(endDate.year, endDate.month + 1, 1);
      while (cur.isBefore(limit)) {
        final monthSnap = await _db
            .collection('payroll_runs')
            .where('year', isEqualTo: cur.year)
            .where('month', isEqualTo: cur.month)
            .get();
        for (final d in monthSnap.docs) {
          if (seen.add(d.id)) snapDocs.add(d);
        }
        cur = DateTime(cur.year, cur.month + 1, 1);
      }

      for (final doc in snapDocs) {
        final data = doc.data();
        final status = data['status']?.toString().toLowerCase().trim() ?? '';
        if (status == 'cancelled' ||
            status == 'voided' ||
            status == 'deleted' ||
            status == 'reopened' ||
            status == 'unlocked') {
          continue;
        }
        final runBranches = _normalizeBranchIds(_payrollBranchIdsFromValue(data['branchIds']));
        // All-Branches (normalized.isEmpty) overlaps with any run.
        // A per-branch run also overlaps with an existing All-Branches run (runBranches.isEmpty).
        final hasOverlappingScope = normalized.isEmpty ||
            runBranches.isEmpty ||
            normalized.toSet().intersection(runBranches.toSet()).isNotEmpty;
        if (!hasOverlappingScope) continue;

        DateTime runStart;
        DateTime runEnd;
        if (data.containsKey('startDate') && data['startDate'] != null) {
          runStart = _payrollDateFromValue(data['startDate']);
        } else {
          final m = _payrollIntFromValue(data['month'], fallback: 1);
          final y = _payrollIntFromValue(data['year'], fallback: 2024);
          runStart = DateTime(y, m, 1);
        }

        if (data.containsKey('endDate') && data['endDate'] != null) {
          runEnd = _payrollDateFromValue(data['endDate']);
        } else {
          final m = _payrollIntFromValue(data['month'], fallback: 1);
          final y = _payrollIntFromValue(data['year'], fallback: 2024);
          runEnd = DateTime(y, m + 1, 0, 23, 59, 59, 999);
        }

        if ((startDate.isBefore(runEnd) || startDate.isAtSameMomentAs(runEnd)) &&
            (endDate.isAfter(runStart) || endDate.isAtSameMomentAs(runStart))) {
          return PayrollRun.fromFirestore(doc);
        }
      }
    } catch (e) {
      debugPrint('⚠️ [Payroll] findOverlappingPayrollRun error: $e');
    }
    return null;
  }

  Future<void> deletePayrollRun(String runId, {String cancelledBy = ''}) async {
    await cancelPayrollRun(
      runId: runId,
      cancelledBy: cancelledBy,
      reason: 'Payroll run was cancelled.',
    );
  }

  Future<void> cancelPayrollRun({
    required String runId,
    required String cancelledBy,
    required String reason,
  }) async {
    await ConnectionUtils.requireOnline(action: 'delete payroll runs');
    final cleanRunId = runId.trim();
    if (cleanRunId.isEmpty) {
      throw Exception('Payroll run reference is missing.');
    }
    final normalizedReason =
        reason.trim().isEmpty ? 'Payroll run was cancelled.' : reason.trim();

    // 1. Primary authoritative path: Cloud Function delegation
    final mutationService = _mutationService ?? AttendanceMutationService();
    try {
      await mutationService.cancelPayrollRun(
        runId: cleanRunId,
        reason: normalizedReason,
      );
      return;
    } catch (e) {
      if (!kDebugMode) {
        // In production, always rethrow — client-side writes to payroll_runs
        // are blocked by Firestore security rules and bypass server guards.
        debugPrint('❌ [PayrollService.cancelPayrollRun] Cloud Function delegation failed: $e');
        rethrow;
      }
      debugPrint('⚠️ [PayrollService.cancelPayrollRun] Cloud Function delegation failed, evaluating fallback: $e');
      final msg = e.toString().toLowerCase();
      // If it's a definitive business rule exception, surface it directly
      if (msg.contains('disbursement') ||
          msg.contains('recorded payment') ||
          msg.contains('unauthorized') ||
          msg.contains('permission-denied')) {
        rethrow;
      }
      // Otherwise, in test/debug mode gracefully fall back to client-side Firestore transaction
    }

    final docRef = _db.collection('payroll_runs').doc(cleanRunId);
    List<PayrollSummary> summariesToUnlock = [];
    bool requiresManagerReview = false;
    bool alreadyCancelled = false;

    await _db.runTransaction((transaction) async {
      final docSnap = await transaction.get(docRef);
      if (!docSnap.exists) {
        throw Exception('Payroll run $cleanRunId does not exist.');
      }
      final rawData = docSnap.data();
      final data = (rawData != null)
          ? Map<String, dynamic>.from(rawData)
          : <String, dynamic>{};
      final currentStatus = HrSafety.normalizeStatus(data['status']);
      if (_isPayrollRunTerminal(currentStatus)) {
        alreadyCancelled = true;
        return; // Idempotent success
      }
      final rawExpenseId = (data['linkedExpenseId'] as String?)?.trim();
      final linkedExpenseId = (rawExpenseId != null && rawExpenseId.isNotEmpty)
          ? rawExpenseId
          : PayrollService.buildPayrollExpenseId(cleanRunId);
      final expenseRef = _db.collection('expenses').doc(linkedExpenseId);
      final expenseSnap = await transaction.get(expenseRef);

      if (!expenseSnap.exists) {
        final runObj = PayrollRun.tryFromFirestore(docSnap);
        if (runObj != null) {
          summariesToUnlock = runObj.summaries;
        }
        transaction.set(
            docRef,
            {
              'status': 'cancelled',
              'cancelledAt': FieldValue.serverTimestamp(),
              'cancelledBy': cancelledBy,
              'cancelledByName': cancelledBy,
              'cancelReason': normalizedReason,
              'linkedExpenseMissingAtCancel': true,
              'updatedAt': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true));
        return;
      }
      final rawExpData = expenseSnap.data();
      final expenseData = (rawExpData != null)
          ? Map<String, dynamic>.from(rawExpData)
          : <String, dynamic>{};
      final paymentHistory = expenseData['paymentHistory'] as List? ?? const [];
      final paidTotal = paymentHistory.fold<double>(0.0, (total, raw) {
        if (raw is! Map) return total;
        return total + _payrollDoubleFromValue(raw['amount']);
      });
      if (paidTotal > 0.01) {
        requiresManagerReview = true;
        transaction.set(
            docRef,
            {
              'status': 'manager_review_required',
              'cancellationStatus': 'manager_review_required',
              'cancellationReason': normalizedReason,
              'cancelledAt': FieldValue.serverTimestamp(),
              'cancelledBy': cancelledBy,
              'cancelledByName': cancelledBy,
              'updatedAt': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true));
        transaction.set(
            expenseRef,
            {
              'payableStatus': 'manager_review_required',
              'sourceCancellationStatus': 'manager_review_required',
              'sourceCancellationReason': normalizedReason,
              'sourceCancelledAt': FieldValue.serverTimestamp(),
              'sourceCancelledBy': cancelledBy,
              'sourceCancelledByName': cancelledBy,
              'paidAmount': paidTotal,
              'balanceDue':
                  (_payrollDoubleFromValue(expenseData['amount']) - paidTotal)
                      .clamp(0.0, double.infinity)
                      .toDouble(),
              'updatedAt': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true));
        return;
      }
      final runObj = PayrollRun.tryFromFirestore(docSnap);
      if (runObj != null) {
        summariesToUnlock = runObj.summaries;
      }
      transaction.set(
          docRef,
          {
            'status': 'cancelled',
            'cancelledAt': FieldValue.serverTimestamp(),
            'cancelledBy': cancelledBy,
            'cancelledByName': cancelledBy,
            'cancelReason': normalizedReason,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true));
      transaction.set(
          expenseRef,
          {
            'status': 'cancelled',
            'payableStatus': 'cancelled',
            'balanceDue': 0.0,
            'cancelledAt': FieldValue.serverTimestamp(),
            'cancelledBy': cancelledBy,
            'cancelledByName': cancelledBy,
            'voidReason': normalizedReason,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true));
    });

    if (!alreadyCancelled) {
      // CRITICAL AUDIT FIX: Never unlock attendance for runs requiring manager review or with recorded disbursements!
      if (!requiresManagerReview) {
        await _unlockAttendanceForPayrollRun(
          summaries: summariesToUnlock,
          runId: cleanRunId,
        );
      }
      await _auditPayrollEvent(
        type: requiresManagerReview
            ? 'payroll_cancellation_manager_review_required'
            : 'payroll_run_cancelled',
        runId: cleanRunId,
        actor: cancelledBy,
        data: {
          'reason': normalizedReason,
          'attendanceUnlocked': !requiresManagerReview,
        },
      );
    }
  }

  /// Unlocks an approved, un-disbursed payroll run and re-opens attendance records for edits/recalculation.
  Future<void> unlockPayrollRun({
    required String runId,
    required String unlockedBy,
    required String reason,
  }) async {
    final cleanRunId = runId.trim();
    if (cleanRunId.isEmpty) {
      throw Exception('Payroll run ID is required to unlock.');
    }
    final normalizedReason = reason.trim();
    if (normalizedReason.isEmpty) {
      throw Exception(
          'A mandatory reason is required to unlock an approved payroll run.');
    }

    // 1. Primary authoritative path: Cloud Function delegation
    final mutationService = _mutationService ?? AttendanceMutationService();
    try {
      await mutationService.unlockPayrollRun(
        runId: cleanRunId,
        reason: normalizedReason,
      );
      return;
    } catch (e) {
      debugPrint('⚠️ [PayrollService.unlockPayrollRun] Cloud Function delegation failed, evaluating fallback: $e');
      final msg = e.toString().toLowerCase();
      // If it's a definitive business rule exception, surface it directly
      if (msg.contains('disbursement') ||
          msg.contains('recorded disbursement') ||
          msg.contains('payment') ||
          msg.contains('unauthorized') ||
          msg.contains('permission-denied') ||
          msg.contains('already reopened') ||
          msg.contains('already unlocked')) {
        rethrow;
      }
      // Otherwise, gracefully fall back to client-side Firestore transaction
    }

    final docRef = _db.collection('payroll_runs').doc(cleanRunId);
    List<PayrollSummary> summariesToUnlock = [];
    bool alreadyUnlocked = false;

    await _db.runTransaction((transaction) async {
      final docSnap = await transaction.get(docRef);
      if (!docSnap.exists) {
        throw Exception('Payroll run $cleanRunId does not exist.');
      }
      final rawData = docSnap.data();
      final data = (rawData != null)
          ? Map<String, dynamic>.from(rawData)
          : <String, dynamic>{};
      final status = HrSafety.normalizeStatus(data['status']);
      if (status == 'cancelled' || status == 'voided' || status == 'deleted') {
        throw Exception('Cannot unlock a cancelled or voided payroll run.');
      }
      if (status == 'reopened' || status == 'unlocked') {
        alreadyUnlocked = true;
        return; // Idempotent success
      }

      final rawExpenseId = (data['linkedExpenseId'] as String?)?.trim();
      final expenseId = (rawExpenseId != null && rawExpenseId.isNotEmpty)
          ? rawExpenseId
          : PayrollService.buildPayrollExpenseId(cleanRunId);
      final expenseRef = _db.collection('expenses').doc(expenseId);
      final expenseSnap = await transaction.get(expenseRef);
      final rawExpData = expenseSnap.data();
      final expenseData = (expenseSnap.exists && rawExpData != null)
          ? Map<String, dynamic>.from(rawExpData)
          : null;

      if (_expenseHasPaymentHistory(expenseData)) {
        throw Exception(
          'Cannot unlock a payroll run with recorded disbursements or payments. '
          'To maintain accounting reconciliation, process an adjustment via Payroll Corrections or void existing payments first.',
        );
      }

      final runObj = PayrollRun.tryFromFirestore(docSnap);
      if (runObj != null) {
        summariesToUnlock = runObj.summaries;
      }

      transaction.set(
        docRef,
        {
          'status': 'reopened',
          'isLocked': false,
          'unlockedAt': FieldValue.serverTimestamp(),
          'unlockedBy': unlockedBy,
          'unlockReason': normalizedReason,
          'reopenedAt': FieldValue.serverTimestamp(),
          'reopenedBy': unlockedBy,
          'reopenReason': normalizedReason,
          'revision': FieldValue.increment(1),
          'attendanceLockStatus': 'unlocked',
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      if (expenseSnap.exists) {
        transaction.set(
          expenseRef,
          {
            'status': 'reopened',
            'payableStatus': 'reopened',
            'reopenedAt': FieldValue.serverTimestamp(),
            'reopenedBy': unlockedBy,
            'reopenReason': normalizedReason,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      }
    });

    if (!alreadyUnlocked) {
      await _unlockAttendanceForPayrollRun(
        summaries: summariesToUnlock,
        runId: cleanRunId,
      );
      await _auditPayrollEvent(
        type: 'payroll_run_unlocked',
        runId: cleanRunId,
        actor: unlockedBy,
        data: {'reason': normalizedReason},
      );
    }
  }

  bool _payrollRunAllowsAdjustmentOrCorrection(String status) {
    return !const {
      'cancelled',
      'voided',
      'deleted',
      'closed',
      'manager_review_required',
    }.contains(status);
  }

  bool _expenseHasPaymentHistory(Map<String, dynamic>? data) {
    if (data == null) return false;
    final payableStatus = HrSafety.normalizeStatus(data['payableStatus']);
    final status = HrSafety.normalizeStatus(data['status']);
    return _expensePaymentTotal(data) > 0.01 ||
        const {'paid', 'partial'}.contains(payableStatus) ||
        status == 'completed';
  }

  bool _expenseIsClosedForAdjustment(Map<String, dynamic>? data) {
    if (data == null) return false;
    final payableStatus = HrSafety.normalizeStatus(data['payableStatus']);
    final status = HrSafety.normalizeStatus(data['status']);
    return const {
          'cancelled',
          'voided',
          'manager_review_required',
        }.contains(payableStatus) ||
        const {
          'cancelled',
          'voided',
          'manager_review_required',
        }.contains(status);
  }

  Map<String, dynamic> _staffSummaryForAdjustment(
    Map<String, dynamic> runData,
    String staffId,
  ) {
    final summaries = _payrollMapListFromValue(runData['summaries']);
    for (final summary in summaries) {
      if (summary['staffId']?.toString() == staffId ||
          summary['staffEmail']?.toString() == staffId) {
        return summary;
      }
    }
    throw ArgumentError(
      'Staff member $staffId is not included in this payroll run.',
    );
  }

  Map<String, dynamic> _buildPayrollCorrectionSummary({
    required String id,
    required String operationId,
    required PayrollAdjustmentMode mode,
    required String type,
    required String label,
    required double amount,
    required String addedBy,
    String? correctionExpenseId,
  }) {
    final status = mode == PayrollAdjustmentMode.paidCorrectionPayable
        ? 'correction_payable_created'
        : 'recovery_review_required';
    return {
      'id': id,
      'operationId': operationId,
      'mode': mode.key,
      'status': status,
      'type': type,
      'label': label,
      'amount': amount,
      'signedAmount': type == 'bonus' ? amount : -amount,
      'addedBy': addedBy,
      'addedAt': Timestamp.now(),
      if (correctionExpenseId != null)
        'correctionExpenseId': correctionExpenseId,
    };
  }

  Map<String, dynamic> _buildPayrollCorrectionRecord({
    required String id,
    required String runId,
    required Map<String, dynamic> runData,
    required String staffId,
    required Map<String, dynamic> staffData,
    required PayrollAdjustmentMode mode,
    required String type,
    required String label,
    required double amount,
    required String addedBy,
    required String operationId,
    required String? sourceExpenseId,
    required String? correctionExpenseId,
    required Map<String, dynamic>? sourceExpenseData,
  }) {
    final month = _payrollIntFromValue(runData['month'], fallback: 1);
    final year = _payrollIntFromValue(
      runData['year'],
      fallback: DateTime.now().year,
    );
    final status = mode == PayrollAdjustmentMode.paidCorrectionPayable
        ? 'correction_payable_created'
        : 'recovery_review_required';
    return {
      'id': id,
      'operationId': operationId,
      'mode': mode.key,
      'status': status,
      'type': type,
      'label': label,
      'amount': amount,
      'signedAmount': type == 'bonus' ? amount : -amount,
      'runId': runId,
      'payrollMonth': month,
      'payrollYear': year,
      'payrollScopeKey': runData['scopeKey']?.toString() ?? '',
      'branchIds': _payrollBranchIdsFromValue(
        staffData['branchIds'] ?? runData['branchIds'],
      ),
      'staffId': staffId,
      'staffName': staffData['staffName']?.toString() ?? staffId,
      'staffEmail': staffData['staffEmail']?.toString() ?? '',
      'sourceExpenseId': sourceExpenseId,
      if (correctionExpenseId != null)
        'correctionExpenseId': correctionExpenseId,
      'sourceRunStatus': HrSafety.normalizeStatus(runData['status']),
      'sourceExpenseStatus':
          HrSafety.normalizeStatus(sourceExpenseData?['status']),
      'sourcePayableStatus':
          HrSafety.normalizeStatus(sourceExpenseData?['payableStatus']),
      'sourcePaidAmount': sourceExpenseData == null
          ? 0.0
          : _expensePaymentTotal(sourceExpenseData),
      'managerReviewRequired': mode == PayrollAdjustmentMode.paidRecoveryReview,
      'createdBy': addedBy,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  Map<String, dynamic> _buildPayrollCorrectionExpenseData({
    required String title,
    required double amount,
    required String runId,
    required String correctionId,
    required String staffId,
    required String staffName,
    required List<String> branchIds,
    required String createdBy,
    required int month,
    required int year,
    required String scopeKey,
  }) {
    final periodEnd = _payrollPeriodEnd(month, year);
    return {
      'title': title,
      'description':
          'Audited payroll correction payable for $staffName linked to payroll run $runId.',
      'category': 'salaries',
      'frequency': 'oneTime',
      'amount': amount,
      'correctionAmount': amount,
      'status': 'active',
      'startDate': Timestamp.fromDate(periodEnd),
      'endDate': null,
      'nextDueDate': Timestamp.fromDate(periodEnd),
      'lastPaidDate': null,
      'branchIds': _normalizeBranchIds(branchIds),
      'createdBy': createdBy,
      'createdByName': createdBy,
      'vendorName': 'Staff Payroll',
      'vendorContact': null,
      'tags': [
        'payroll',
        'payroll_correction',
        '$year-${month.toString().padLeft(2, '0')}',
      ],
      'isRecurring': false,
      'isSystemGenerated': true,
      'sourceType': 'payroll_correction',
      'payableSource': 'payroll_correction',
      'payableStatus': 'payable',
      'paidAmount': 0.0,
      'balanceDue': amount,
      'linkedPayrollRunId': runId,
      'linkedPayrollCorrectionId': correctionId,
      'payrollStaffId': staffId,
      'payrollStaffName': staffName,
      'payrollMonth': month,
      'payrollYear': year,
      'payrollScopeKey': scopeKey,
      'paymentHistory': <Map<String, dynamic>>[],
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  String _periodLabel(int month, int year) {
    return DateFormat('MMM yyyy').format(DateTime(year, month));
  }

  void _validateAdjustmentInput({
    required String runId,
    required String staffId,
    required String type,
    required String label,
    required double amount,
  }) {
    if (runId.trim().isEmpty || staffId.trim().isEmpty) {
      throw Exception('Payroll run or staff reference is missing.');
    }
    final normalizedType = HrSafety.normalizeStatus(type);
    if (normalizedType != 'bonus' && normalizedType != 'deduction') {
      throw Exception('Adjustment type must be bonus or deduction.');
    }
    if (label.trim().isEmpty) {
      throw Exception('Adjustment reason is required.');
    }
    if (amount <= 0 || amount.isNaN || amount.isInfinite || amount > 1000000) {
      throw Exception('Adjustment amount must be a valid positive amount.');
    }
  }

  bool _isPayrollRunTerminal(String status) {
    return const {
      'cancelled',
      'voided',
      'deleted',
      'paid',
      'closed',
      'manager_review_required',
    }.contains(status);
  }

  void _assertPayrollRunMutableForAdjustment(Map<String, dynamic> data) {
    final status = HrSafety.normalizeStatus(data['status']);
    if (_isPayrollRunTerminal(status)) {
      throw Exception(
          'This payroll run is closed or under review. Create a manager reversal instead of editing adjustments.');
    }
  }

  void _assertLinkedExpenseMutableForAdjustment(Map<String, dynamic> data) {
    final payableStatus = HrSafety.normalizeStatus(data['payableStatus']);
    final status = HrSafety.normalizeStatus(data['status']);
    final paymentHistory = data['paymentHistory'] as List? ?? const [];
    final paidTotal = paymentHistory.fold<double>(0.0, (total, raw) {
      if (raw is! Map) return total;
      return total + _payrollDoubleFromValue(raw['amount']);
    });
    if (paidTotal > 0.01 ||
        const {
          'paid',
          'partial',
          'cancelled',
          'voided',
          'manager_review_required'
        }.contains(payableStatus) ||
        const {'completed', 'cancelled', 'voided'}.contains(status)) {
      throw Exception(
          'This payroll expense has payment or closure history. Manager reversal is required.');
    }
  }

  static double _expensePaymentTotal(Map<String, dynamic> data) {
    final payments = data['paymentHistory'] as List? ?? const [];
    return payments.fold<double>(0.0, (total, raw) {
      if (raw is! Map) return total;
      return total + _payrollDoubleFromValue(raw['amount']);
    });
  }

  Future<void> _lockAttendanceForPayrollRun({
    required String runId,
    required DateTime startDate,
    required DateTime endDate,
    required String scopeKey,
    required String runBy,
    required List<PayrollSummary> summaries,
  }) async {
    final docIds = <String>{};
    for (final summary in summaries) {
      for (final record in summary.attendanceSnapshot) {
        final id = record['attendanceDocId']?.toString().trim() ?? '';
        if (id.isNotEmpty) docIds.add(id);
      }
    }
    if (docIds.isEmpty) return;

    final periodKey = '${startDate.year}-${startDate.month.toString().padLeft(2, '0')}';
    final ids = docIds.toList()..sort();
    for (var i = 0; i < ids.length; i += 450) {
      final batch = _db.batch();
      final chunk = ids.sublist(i, (i + 450).clamp(0, ids.length));
      for (final id in chunk) {
        batch.set(
          _db.collection('attendance').doc(id),
          {
            'payrollLocked': true,
            'payrollRunId': runId,
            'payrollPeriodKey': periodKey,
            'payrollScopeKey': scopeKey,
            'payrollLockedAt': FieldValue.serverTimestamp(),
            'payrollLockedBy': runBy,
            'lastUpdated': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      }
      await batch.commit();
    }
  }

  Future<void> _unlockAttendanceForPayrollRun({
    required List<PayrollSummary> summaries,
    String? runId,
  }) async {
    final docIds = <String>{};
    for (final summary in summaries) {
      for (final record in summary.attendanceSnapshot) {
        final id = record['attendanceDocId']?.toString().trim() ?? '';
        if (id.isNotEmpty) docIds.add(id);
      }
    }
    // Fallback: If snapshots were stripped (e.g. runs > 80 staff) or not available in root doc,
    // query attendance records directly by payrollRunId to ensure 100% attendance restoration.
    if (runId != null && runId.isNotEmpty) {
      try {
        final lockedSnaps = await _db
            .collection('attendance')
            .where('payrollRunId', isEqualTo: runId)
            .get();
        for (final doc in lockedSnaps.docs) {
          docIds.add(doc.id);
        }
      } catch (e) {
        debugPrint(
            '⚠️ [Payroll] Error querying locked attendance by payrollRunId $runId: $e');
      }
    }
    if (docIds.isEmpty) return;

    final ids = docIds.toList()..sort();
    for (var i = 0; i < ids.length; i += 30) {
      final chunk = ids.sublist(i, (i + 30).clamp(0, ids.length));
      final batch = _db.batch();
      var count = 0;

      if (runId != null && runId.isNotEmpty) {
        List<DocumentSnapshot<Map<String, dynamic>>> snaps = [];
        try {
          snaps = await Future.wait(
            chunk.map((id) => _db.collection('attendance').doc(id).get()),
          );
        } catch (e) {
          debugPrint('⚠️ [Payroll] Error fetching attendance chunk for unlock: $e');
        }
        for (final doc in snaps) {
          if (!doc.exists) continue;
          final rawData = doc.data();
          final currentRunId = (rawData != null)
              ? rawData['payrollRunId']?.toString().trim()
              : null;
          if (currentRunId == null || currentRunId == runId) {
            batch.set(
              doc.reference,
              {
                'payrollLocked': false,
                'payrollRunId': null,
                'payrollPeriodKey': null,
                'payrollScopeKey': null,
                'payrollLockedAt': null,
                'payrollLockedBy': null,
                'lastUpdated': FieldValue.serverTimestamp(),
              },
              SetOptions(merge: true),
            );
            count++;
          }
        }
      } else {
        for (final id in chunk) {
          batch.set(
            _db.collection('attendance').doc(id),
            {
              'payrollLocked': false,
              'payrollRunId': null,
              'payrollPeriodKey': null,
              'payrollScopeKey': null,
              'payrollLockedAt': null,
              'payrollLockedBy': null,
              'lastUpdated': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true),
          );
          count++;
        }
      }
      if (count > 0) {
        try {
          await batch.commit();
        } catch (e) {
          debugPrint('⚠️ [Payroll] Batch commit failed unlocking attendance chunk ($e), attempting individual doc updates:');
          for (final id in chunk) {
            try {
              await _db.collection('attendance').doc(id).set(
                {
                  'payrollLocked': false,
                  'payrollRunId': null,
                  'payrollPeriodKey': null,
                  'payrollScopeKey': null,
                  'payrollLockedAt': null,
                  'payrollLockedBy': null,
                  'lastUpdated': FieldValue.serverTimestamp(),
                },
                SetOptions(merge: true),
              );
            } catch (singleErr) {
              debugPrint('⚠️ [Payroll] Could not unlock single attendance doc $id: $singleErr');
            }
          }
        }
      }
    }
  }


  Future<void> _auditPayrollEvent({
    required String type,
    required String runId,
    required String actor,
    Map<String, dynamic> data = const {},
  }) async {
    try {
      await (_mutationService ?? AttendanceMutationService()).logPayrollAuditEvent(
        type: type,
        runId: runId,
        data: {
          'actor': actor,
          ...data,
        },
      );
    } catch (_) {
      try {
        await _db.collection('payroll_audit_events').doc().set({
          'type': type,
          'runId': runId,
          'actor': actor,
          'data': data,
          'createdAt': FieldValue.serverTimestamp(),
        });
      } catch (e) {
        debugPrint('⚠️ [Payroll] audit write failed for $type/$runId: $e');
      }
    }
  }

  Stream<QuerySnapshot> getPayrollRunsStream({
    List<String>? branchIds,
    bool isSuperAdmin = false,
    int limit = 100,
  }) {
    final normalizedBranchIds = _normalizeBranchIds(branchIds ?? const []);
    final q = _db
        .collection('payroll_runs')
        .orderBy('runAt', descending: true)
        .limit(limit);
    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: q,
      branchIds: normalizedBranchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Payroll runs stream',
    );
  }

  Future<HRAnalyticsSnapshot> getHRAnalyticsSnapshot({
    required List<String> branchIds,
    required int month,
    required int year,
  }) async {
    try {
      final normalizedBranchIds = _normalizeBranchIds(branchIds);
      final targetScopeKey = buildScopeKey(normalizedBranchIds);
      final snap = await _db
          .collection('payroll_runs')
          .where('month', isEqualTo: month)
          .where('year', isEqualTo: year)
          .orderBy('runAt', descending: true)
          .limit(20)
          .get();

      PayrollRun? run;
      for (final doc in snap.docs) {
        final data = doc.data();
        final sk = data['scopeKey'] as String? ??
            buildScopeKey(_payrollBranchIdsFromValue(data['branchIds']));
        if (sk == targetScopeKey) {
          run = PayrollRun.fromFirestore(doc);
          break;
        }
      }

      final staffDocs = await _fetchActiveStaffDocs(normalizedBranchIds);
      final staffCount = staffDocs.length;

      // ── Leave Management: aggregate leave_requests for this month ──────────
      final monthEnd = DateTime(year, month + 1, 0);
      final monthStartStr = '$year-${month.toString().padLeft(2, '0')}-01';
      final monthEndStr =
          '$year-${month.toString().padLeft(2, '0')}-${monthEnd.day.toString().padLeft(2, '0')}';

      int approvedLeaveDays = 0;
      int unpaidLeaveDays = 0;
      int pendingLeaveCount = 0;

      try {
        Query leaveQ = _db
            .collection('leave_requests')
            .where('status', whereIn: ['pending', 'approved'])
            .orderBy('requestedAt', descending: true);
        if (normalizedBranchIds.isNotEmpty &&
            normalizedBranchIds.length <= 10) {
          leaveQ =
              leaveQ.where('branchIds', arrayContainsAny: normalizedBranchIds);
        }
        QuerySnapshot leaveSnap;
        try {
          leaveSnap = await leaveQ.limit(500).get();
        } catch (_) {
          // Fallback if a composite index or requestedAt field is missing
          Query fallbackQ = _db
              .collection('leave_requests')
              .where('status', whereIn: ['pending', 'approved']);
          if (normalizedBranchIds.isNotEmpty &&
              normalizedBranchIds.length <= 10) {
            fallbackQ = fallbackQ.where(
              'branchIds',
              arrayContainsAny: normalizedBranchIds,
            );
          }
          leaveSnap = await fallbackQ.get();
        }
        for (final doc in leaveSnap.docs) {
          final ld = doc.data() as Map<String, dynamic>;
          if (normalizedBranchIds.isNotEmpty) {
            final docBranches = _normalizeBranchIds([
              ..._payrollBranchIdsFromValue(ld['branchIds']),
            ]);
            if (docBranches.isEmpty ||
                !docBranches.any(normalizedBranchIds.contains)) {
              continue;
            }
          }
          final status = ld['status'] as String? ?? '';
          final start = _nullableDateFromValue(ld['startDate']);
          final end = _nullableDateFromValue(ld['endDate']);
          final startDate = start == null ? '' : _dateStr(start);
          final endDate = end == null ? '' : _dateStr(end);
          // Check if this leave overlaps with the target month
          if (startDate.isEmpty || endDate.isEmpty) continue;
          if (startDate.compareTo(monthEndStr) > 0) continue;
          if (endDate.compareTo(monthStartStr) < 0) continue;
          final days = (ld['totalDays'] as num?)?.toInt() ?? 1;
          final isPaid = ld['isPaid'] as bool? ?? true;
          if (status == 'pending') {
            pendingLeaveCount++;
          } else if (status == 'approved') {
            if (isPaid) {
              approvedLeaveDays += days;
            } else {
              unpaidLeaveDays += days;
            }
          }
        }
      } catch (e) {
        debugPrint('⚠️ getHRAnalyticsSnapshot leave_requests warning: $e');
      }
      // ─────────────────────────────────────────────────────────────────────

      if (run == null) {
        final configService = PayrollConfigService();
        await configService.load();
        final computeResult = await computeForBranch(
          startDate: DateTime(year, month, 1),
          endDate: DateTime(year, month + 1, 0),
          config: configService,
          branchIds: normalizedBranchIds,
        );
        final payableSummaries = computeResult.summaries.where((summary) {
          final trackedDays = summary.presentDays +
              summary.absentDays +
              summary.partialDays +
              summary.approvedLeaveDays +
              summary.unpaidLeaveDays;
          return summary.netPay > 0 || trackedDays > 0;
        }).toList();
        if (payableSummaries.isNotEmpty) {
          final totalNetPay =
              payableSummaries.fold<double>(0, (a, s) => a + s.netPay);
          final avgNetPay = totalNetPay / payableSummaries.length;
          final totalPresent =
              payableSummaries.fold<int>(0, (a, s) => a + s.presentDays);
          final totalAbsent =
              payableSummaries.fold<int>(0, (a, s) => a + s.absentDays);
          final totalApprovedLeave =
              payableSummaries.fold<int>(0, (a, s) => a + s.approvedLeaveDays);
          final totalDays = totalPresent + totalAbsent;
          final attendanceRate = totalDays > 0 ? totalPresent / totalDays : 0.0;
          final absenteeRate = totalDays > 0 ? totalAbsent / totalDays : 0.0;
          // [BUG-13 FIX] Net attendance rate excludes approved leave days so
          // managers see actual clock-in rate, not inflated by paid leave.
          final actualPresentDays = (totalPresent - totalApprovedLeave).clamp(0, totalPresent);
          final netAttendanceRate = totalDays > 0 ? actualPresentDays / totalDays : 0.0;

          return HRAnalyticsSnapshot(
            staffCount: payableSummaries.length,
            totalPayrollCost: totalNetPay,
            avgNetPay: avgNetPay.toDouble(),
            attendanceRate: attendanceRate,
            absenteeRate: absenteeRate,
            netAttendanceRate: netAttendanceRate,
            month: month,
            year: year,
            hasData: true,
            isProjected: true,
            approvedLeaveDays: approvedLeaveDays,
            unpaidLeaveDays: unpaidLeaveDays,
            pendingLeaveCount: pendingLeaveCount,
          );
        }

        return HRAnalyticsSnapshot(
          staffCount: staffCount,
          totalPayrollCost: 0,
          avgNetPay: 0,
          attendanceRate: 0,
          absenteeRate: 0,
          month: month,
          year: year,
          hasData: false,
          approvedLeaveDays: approvedLeaveDays,
          unpaidLeaveDays: unpaidLeaveDays,
          pendingLeaveCount: pendingLeaveCount,
        );
      }

      final summaries = run.summaries;
      final totalNetPay = run.adjustedTotalNetPay;
      final avgNetPay =
          summaries.isNotEmpty ? totalNetPay / summaries.length : 0;
      final totalPresent = summaries.fold<int>(0, (a, s) => a + s.presentDays);
      final totalAbsent = summaries.fold<int>(0, (a, s) => a + s.absentDays);
      final totalApprovedLeave =
          summaries.fold<int>(0, (a, s) => a + s.approvedLeaveDays);
      final totalDays = totalPresent + totalAbsent;
      final attendanceRate = totalDays > 0 ? totalPresent / totalDays : 0.0;
      final absenteeRate = totalDays > 0 ? totalAbsent / totalDays : 0.0;
      // [BUG-13 FIX] Net attendance rate excludes approved leave days.
      final actualPresentDays = (totalPresent - totalApprovedLeave).clamp(0, totalPresent);
      final netAttendanceRate = totalDays > 0 ? actualPresentDays / totalDays : 0.0;

      return HRAnalyticsSnapshot(
        staffCount: staffCount,
        totalPayrollCost: totalNetPay,
        avgNetPay: avgNetPay.toDouble(),
        attendanceRate: attendanceRate,
        absenteeRate: absenteeRate,
        netAttendanceRate: netAttendanceRate,
        month: month,
        year: year,
        hasData: true,
        approvedLeaveDays: approvedLeaveDays,
        unpaidLeaveDays: unpaidLeaveDays,
        pendingLeaveCount: pendingLeaveCount,
      );
    } catch (e) {
      debugPrint('⚠️ getHRAnalyticsSnapshot error: $e');
      return HRAnalyticsSnapshot.empty(month, year);
    }
  }

  static String buildScopeKey(Iterable<String> branchIds) {
    final normalized = _normalizeBranchIds(branchIds);
    return normalized.isEmpty ? 'global' : normalized.join('::');
  }

  PayrollSummary _compute({
    required String staffId,
    required String staffName,
    required String staffEmail,
    required String staffRole,
    required double salary,
    required List<Map<String, dynamic>> records,
    required DateTime startDate,
    required DateTime endDate,
    required PayrollConfigData config,
    List<String> branchIds = const [],
    List<Map<String, dynamic>> shifts = const [],
    DateTime? joiningDate,
    DateTime? createdAt,
    DateTime? terminationDate,
    double posAdvanceDeductions = 0.0,
    bool isFinalSettlement = false,
    String qid = '',
    String bankName = '',
    String iban = '',
  }) {
    final periodEnd = DateTime(endDate.year, endDate.month, endDate.day, 23, 59, 59, 999);
    final employeeStartDate = joiningDate ?? createdAt ?? DateTime(1970, 1, 1);
    final employeeEndDate = terminationDate;
    final effectivePeriodEnd = (employeeEndDate != null && employeeEndDate.isBefore(periodEnd))
        ? employeeEndDate
        : periodEnd;
    final month = startDate.month;
    final year = startDate.year;

    // Case 1: Employee was hired/registered AFTER the payroll period, or terminated BEFORE the payroll period
    if (employeeStartDate.isAfter(periodEnd) || (employeeEndDate != null && employeeEndDate.isBefore(startDate))) {
      final minWageThreshold =
          config.enableMinimumWage ? config.minimumWageFloor : 1000.0;
      return PayrollSummary(
        staffId: staffId,
        staffName: staffName,
        staffEmail: staffEmail,
        staffRole: staffRole,
        monthlySalary: salary,
        hasSalaryWarning: true,
        presentDays: 0,
        absentDays: 0,
        lateDays: 0,
        overtimeDays: 0,
        partialDays: 0,
        rejectedDays: 0,
        regularizedDays: 0,
        approvedLeaveDays: 0,
        unpaidLeaveDays: 0,
        totalHoursWorked: 0.0,
        totalLateMinutes: 0,
        totalOvertimeMinutes: 0,
        totalEarlyLeaveMinutes: 0,
        dailyRate: 0.0,
        hourlyRate: 0.0,
        grossBasePay: 0.0,
        overtimePay: 0.0,
        absentDeduction: 0.0,
        partialDeduction: 0.0,
        lateDeduction: 0.0,
        earlyLeaveDeduction: 0.0,
        totalDeductions: 0.0,
        netPay: 0.0,
        housingAllowance: 0.0,
        transportAllowance: 0.0,
        monthlyHousingAllowance: config.housingAllowance,
        monthlyTransportAllowance: config.transportAllowance,
        allowanceProrationFactor: 0.0,
        attendanceSnapshot: const [],
        currency: config.currency,
        branchIds: branchIds,
        month: month,
        year: year,
        computedAt: TimeUtils.nowQatar(),
        startDate: startDate,
        endDate: endDate,
        hasDeductionWarning: false,
        hasMinWageWarning: salary > 0 && salary < minWageThreshold,
        qid: qid,
        bankName: bankName,
        iban: iban,
        gratuityPay: 0.0,
        deductionCarryover: 0.0,
      );
    }

    // Daily proration based on active days in the selected range (both joiners AND leavers)
    double proratedSalary = 0.0;
    double activeMonthFraction = 0.0;
    int calendarDaysInPeriod = 0;
    int activeDaysInPeriod = 0;

    DateTime dateOnly(DateTime dt) => DateTime(dt.year, dt.month, dt.day);
    final startD = dateOnly(startDate);
    final endD = dateOnly(endDate);

    final safeSalary = salary.isFinite && salary >= 0 ? salary : 0.0;

    for (var d = startD; !d.isAfter(endD); d = DateTime(d.year, d.month, d.day + 1)) {
      calendarDaysInPeriod++;
      final isAfterStart = !d.isBefore(dateOnly(employeeStartDate));
      final isBeforeEnd = !d.isAfter(dateOnly(effectivePeriodEnd));
      if (isAfterStart && isBeforeEnd) {
        activeDaysInPeriod++;
        final daysInMonth = DateTime(d.year, d.month + 1, 0).day;
        final safeDaysInMonth = daysInMonth > 0 ? daysInMonth : 30;
        activeMonthFraction += 1.0 / safeDaysInMonth;
        proratedSalary += safeSalary / safeDaysInMonth;
      }
    }

    final workingDays =
        config.workingDaysPerMonth > 0 ? config.workingDaysPerMonth : 26;
    final dailyRate = safeSalary / workingDays;
    final hourlyRate = dailyRate / 8.0;

    int presentDays = 0, absentDays = 0, lateDays = 0, overtimeDays = 0;
    int partialDays = 0, rejectedDays = 0, regularizedDays = 0;
    int suspiciousDays = 0; // [BUG-1 FIX] suspicious sessions for audit trail
    int approvedLeaveDays = 0, unpaidLeaveDays = 0;
    double totalHoursWorked = 0.0;
    int totalLateMinutes = 0,
        totalOvertimeMinutes = 0,
        totalEarlyLeaveMinutes = 0;
    // [BUG-2 FIX] Track early-leave minutes that come from partial-shift records
    // separately so they are not double-deducted when a half-day deduction rule applies.
    int partialShiftEarlyLeaveMinutes = 0;

    final mutableRecords = List<Map<String, dynamic>>.from(records);
    final Set<String> recordedDates = records
        .map((r) => (r['date'] as String? ?? '').trim())
        .where((d) => d.isNotEmpty)
        .toSet();

    // Group work shifts by weekday for quick lookup
    final workShiftsByWeekday = <int, Map<String, dynamic>>{};
    for (final s in shifts) {
      if (s['isOff'] == false) {
        final dow = (s['dayOfWeek'] as num?)?.toInt();
        if (dow != null) {
          workShiftsByWeekday[dow] = s;
        }
      }
    }
    final hasAnyWorkShifts = workShiftsByWeekday.isNotEmpty;

    if (hasAnyWorkShifts) {
      final yesterdayQatar = TimeUtils.nowQatar().subtract(const Duration(days: 1));
      final minDate = employeeStartDate.isAfter(startDate) ? employeeStartDate : startDate;
      final maxDate = endDate.isAfter(yesterdayQatar) ? yesterdayQatar : endDate;

      final minD = dateOnly(minDate);
      final maxD = dateOnly(maxDate);

      for (var d = minD; !d.isAfter(maxD); d = DateTime(d.year, d.month, d.day + 1)) {
        final dateStr = _dateStr(d);
        if (!recordedDates.contains(dateStr)) {
          final hasShift = workShiftsByWeekday.containsKey(d.weekday);
          if (hasShift) {
            mutableRecords.add({
              'date': dateStr,
              'status': 'absent',
              'totalHoursWorked': 0.0,
              'lateMinutes': 0,
              'overtimeMinutes': 0,
              'earlyLeaveMinutes': 0,
              'note': 'Scheduled work day with no attendance or leave record.',
              'branchIds': branchIds,
            });
          }
        }
      }
    }

    // Group records by date to handle multiple clock-ins on the same day safely
    final Map<String, List<Map<String, dynamic>>> recordsByDate = {};
    for (final r in mutableRecords) {
      final date = r['date'] as String? ?? 'unknown';
      recordsByDate.putIfAbsent(date, () => []).add(r);
    }

    for (final dateEntries in recordsByDate.values) {
      double dayHours = 0.0;
      int dayLate = 0, dayOvertime = 0, dayEarly = 0;

      String bestStatus = '';
      int statusPriority(String s) {
        if (_presentStatuses.contains(s)) return 5;
        if (s == 'unpaid_leave') {
          return 5; // treat same priority as absent for selection
        }
        if (s == 'suspicious') return 4;
        if (_partialStatuses.contains(s)) return 3;
        if (s == 'absent') return 2;
        if (s == 'rejected') return 1;
        return 0;
      }

      for (final r in dateEntries) {
        final status = r['status'] as String? ?? '';
        
        DateTime? cIn;
        if (r['clockIn'] is Timestamp) {
          cIn = (r['clockIn'] as Timestamp).toDate();
        } else if (r['clockIn'] is String) {
          cIn = DateTime.tryParse(r['clockIn'] as String);
        }

        DateTime? cOut;
        if (r['clockOut'] is Timestamp) {
          cOut = (r['clockOut'] as Timestamp).toDate();
        } else if (r['clockOut'] is String) {
          cOut = DateTime.tryParse(r['clockOut'] as String);
        }

        double calcHours = _payrollDoubleFromValue(r['totalHoursWorked']);
        if (calcHours <= 0.0 && cIn != null && cOut != null) {
          final rawHours = cOut.difference(cIn).inSeconds / 3600.0;
          final breakMinutes = _payrollIntFromValue(r['totalBreakMinutes']);
          final netHours = rawHours - (breakMinutes / 60.0);
          calcHours = netHours < 0 ? 0.0 : netHours;
        }

        int calcLate = _payrollIntFromValue(r['lateMinutes']);
        int calcEarly = _payrollIntFromValue(r['earlyLeaveMinutes']);
        int calcOvertime = _payrollIntFromValue(r['overtimeMinutes']);

        final schedStartStr = r['scheduledStart'] as String? ?? '';
        final schedEndStr = r['scheduledEnd'] as String? ?? '';

        if (calcLate == 0 && schedStartStr.isNotEmpty && cIn != null) {
          final parts = schedStartStr.split(':');
          if (parts.length >= 2) {
             final h = int.tryParse(parts[0]) ?? 0;
             final m = int.tryParse(parts[1]) ?? 0;
             final schedStart = DateTime(cIn.year, cIn.month, cIn.day, h, m);
             final diff = cIn.difference(schedStart).inMinutes;
             if (diff > config.payrollGracePeriodMinutes) {
               calcLate = diff - config.payrollGracePeriodMinutes;
             } else {
               calcLate = 0;
             }
          }
        }

        if (calcEarly == 0 && calcOvertime == 0 && schedEndStr.isNotEmpty && cIn != null && cOut != null) {
          final endParts = schedEndStr.split(':');
          if (endParts.length >= 2) {
             final endH = int.tryParse(endParts[0]) ?? 0;
             final endM = int.tryParse(endParts[1]) ?? 0;
             var schedEnd = DateTime(cIn.year, cIn.month, cIn.day, endH, endM);
             if (schedStartStr.isNotEmpty) {
               final startParts = schedStartStr.split(':');
               if (startParts.length >= 2) {
                 final startH = int.tryParse(startParts[0]) ?? 0;
                 final startM = int.tryParse(startParts[1]) ?? 0;
                 if (endH < startH || (endH == startH && endM < startM)) {
                   schedEnd = schedEnd.add(const Duration(days: 1));
                 }
               }
             }
             final diff = cOut.difference(schedEnd).inMinutes;
             if (diff < 0) {
                calcEarly = diff.abs();
                calcOvertime = 0;
             } else if (diff > _overtimeTriggerFallbackMinutes) {
                calcEarly = 0;
                if (schedStartStr.isNotEmpty) {
                  final startParts = schedStartStr.split(':');
                  if (startParts.length >= 2) {
                    final startH = int.tryParse(startParts[0]) ?? 0;
                    final startM = int.tryParse(startParts[1]) ?? 0;
                    var schedStart = DateTime(cIn.year, cIn.month, cIn.day, startH, startM);
                    if (schedEnd.isBefore(schedStart)) {
                      schedStart = schedStart.subtract(const Duration(days: 1));
                    }
                    final scheduledDuration = schedEnd.difference(schedStart).inMinutes;
                    final actualWorkedMinutes = (calcHours * 60).round();
                    final netExcess = actualWorkedMinutes - scheduledDuration;
                    if (netExcess > 0) {
                      calcOvertime = math.min(diff - _overtimeTriggerFallbackMinutes, netExcess);
                    } else {
                      calcOvertime = 0;
                    }
                  } else {
                    calcOvertime = diff - _overtimeTriggerFallbackMinutes;
                  }
                } else {
                  calcOvertime = diff - _overtimeTriggerFallbackMinutes;
                }
             } else {
                calcEarly = 0;
                calcOvertime = 0;
             }
          }
        }

        if (status != 'rejected') {
          dayHours += calcHours;
          dayLate += calcLate;
          dayOvertime += calcOvertime;
          dayEarly += calcEarly;
        }

        r['totalHoursWorked'] = calcHours;
        r['lateMinutes'] = calcLate;
        r['overtimeMinutes'] = calcOvertime;
        r['earlyLeaveMinutes'] = calcEarly;

        if (statusPriority(status) > statusPriority(bestStatus)) {
          bestStatus = status;
        }
      }

      if (bestStatus.isEmpty) bestStatus = 'absent';

      // MED-6: Safeguard daily sums against duplicate record glitches or split shifts.
      // Use config.maxHoursPerDay (default 16) so this respects user settings.
      // Clamp between 8 and 24 to protect against misconfiguration.
      final maxDailyHours = config.maxHoursPerDay.clamp(8, 24).toDouble();
      dayHours = dayHours.clamp(0.0, maxDailyHours);
      dayLate = dayLate.clamp(0, 480);
      dayOvertime = dayOvertime.clamp(0, 480);
      dayEarly = dayEarly.clamp(0, 480);

      bool shouldAccumulateHoursAndDeductions = false;
      if (bestStatus == 'approved_leave') {
        // Paid leave: count as present, no deduction
        presentDays++;
        approvedLeaveDays++;
      } else if (bestStatus == 'unpaid_leave') {
        // Unpaid leave: count as absent for deduction purposes
        absentDays++;
        unpaidLeaveDays++;
      } else if (_presentStatuses.contains(bestStatus)) {
        presentDays++;
        if (_lateStatuses.contains(bestStatus)) lateDays++;
        if (bestStatus == 'overtime') overtimeDays++;
        if (bestStatus == 'regularized') regularizedDays++;
        shouldAccumulateHoursAndDeductions = true;
      } else if (bestStatus == 'absent') {
        absentDays++;
      } else if (_partialStatuses.contains(bestStatus)) {
        partialDays++;
        presentDays++;
        // [BUG-2 FIX] Accumulate early minutes that belong to partial-shift
        // records separately. These are already covered by partialDeduction
        // and must not be double-counted in earlyLeaveDeduction.
        partialShiftEarlyLeaveMinutes += dayEarly;
        shouldAccumulateHoursAndDeductions = true;
      } else if (bestStatus == 'rejected') {
        rejectedDays++;
      } else if (bestStatus == 'suspicious') {
        // Unapproved suspicious attendance cannot be paid as present
        final isApproved = dateEntries.any((r) =>
            r['isApproved'] == true || r['approved'] == true);
        if (isApproved) {
          presentDays++;
          suspiciousDays++;
          shouldAccumulateHoursAndDeductions = true;
        } else {
          suspiciousDays++;
          absentDays++;
        }
      }

      if (shouldAccumulateHoursAndDeductions) {
        totalHoursWorked += dayHours;
        totalLateMinutes += dayLate;
        totalOvertimeMinutes += dayOvertime;
        totalEarlyLeaveMinutes += dayEarly;
      }
    }

    // Effective late minutes after shift grace period
    final effectiveLateMinutes = totalLateMinutes;

    final grossBasePay = proratedSalary;
    final payableOvertimeMinutes =
        config.enableOvertime ? totalOvertimeMinutes : 0;
    final overtimePay = (payableOvertimeMinutes / 60.0) *
        hourlyRate *
        config.overtimeMultiplier;

    final double expectedWorkingDays = hasAnyWorkShifts
        ? (presentDays + absentDays).toDouble()
        : workingDays.toDouble();
    final attendanceProrationFactor = expectedWorkingDays > 0
        ? (presentDays / expectedWorkingDays).clamp(0.0, 1.0)
        : 1.0;

    final double joiningDateRatio = calendarDaysInPeriod > 0
        ? activeDaysInPeriod / calendarDaysInPeriod
        : 1.0;

    final double effectiveAllowanceProration =
        (joiningDateRatio < 1.0 ? activeMonthFraction : (activeMonthFraction * attendanceProrationFactor))
            .clamp(0.0, double.infinity);

    // [BUG-10 NOTE] Unpaid leave days are always deducted as an absent-equivalent
    // regardless of config.absentDeductionEnabled. This is intentional.
    final unexcusedAbsentDays =
        (absentDays - unpaidLeaveDays).clamp(0, absentDays);
    final absentDeduction = (unpaidLeaveDays * dailyRate) +
        (config.absentDeductionEnabled ? unexcusedAbsentDays * dailyRate : 0.0);

    final standaloneEarlyLeaveMinutes =
        (totalEarlyLeaveMinutes - partialShiftEarlyLeaveMinutes)
            .clamp(0, totalEarlyLeaveMinutes);

    double partialDeduction = 0.0;
    if (config.earlyLeaveDeductionEnabled) {
      if (config.partialShiftDeductionType == 'half_day') {
        partialDeduction = partialDays * (dailyRate * 0.5);
      } else {
        // [BUG-COMPUTE-1 FIX] 'minutes' mode: deduct ONLY partial-shift early-leave
        // minutes here. Standalone early-leave minutes (non-partial-shift records)
        // are deducted separately below in earlyLeaveDeduction to avoid double-counting.
        partialDeduction =
            (partialShiftEarlyLeaveMinutes / _standardDayMinutes) * dailyRate;
      }
    }

    double lateDeduction = 0.0;
    if (config.lateDeductionEnabled && effectiveLateMinutes > 0) {
      if (config.lateDeductionFractionBased ||
          config.lateDeductionPerMinute == 0.0) {
        final rawFraction = effectiveLateMinutes / _standardDayMinutes;
        lateDeduction =
            rawFraction.clamp(0.0, config.lateDeductionMaxFraction) * dailyRate;
      } else {
        lateDeduction = effectiveLateMinutes * config.lateDeductionPerMinute;
      }
    }

    double earlyLeaveDeduction = 0.0;
    // In both 'half_day' and 'minutes' mode, standalone early-leave records
    // (those NOT from partial_shift/early_leave status days) are always deducted
    // by the minute. The guard on 'minutes' mode is removed because the
    // partialDeduction above no longer overlaps with standaloneEarlyLeaveMinutes.
    if (config.earlyLeaveDeductionEnabled && standaloneEarlyLeaveMinutes > 0) {
      earlyLeaveDeduction =
          (standaloneEarlyLeaveMinutes / _standardDayMinutes) * dailyRate;
    }

    final housingAllowancePay = config.housingAllowance * effectiveAllowanceProration;
    final transportAllowancePay = config.transportAllowance * effectiveAllowanceProration;
    double grossWithAllowances =
        grossBasePay + housingAllowancePay + transportAllowancePay;
    final totalDeductionsRaw = absentDeduction +
        partialDeduction +
        lateDeduction +
        earlyLeaveDeduction +
        posAdvanceDeductions;

    final totalGrossEarnings = grossWithAllowances + overtimePay;
    // Qatar Labor Law Article 70: deductions shall not exceed 50% of the wage
    final maxAllowedDeductions = totalGrossEarnings > 0 ? (totalGrossEarnings * 0.50) : 0.0;
    final hasDeductionWarning =
        totalDeductionsRaw > maxAllowedDeductions && totalDeductionsRaw > 0;
    final totalDeductions = totalDeductionsRaw;
    final deductionCarryover = hasDeductionWarning ? (totalDeductionsRaw - maxAllowedDeductions) : 0.0;

    double rawNetPay = totalGrossEarnings - totalDeductions;
    if (rawNetPay < 0) rawNetPay = 0.0;

    // Apply minimum wage floor
    if (config.enableMinimumWage) {
      final proratedFloor =
          config.minimumWageFloor * (calendarDaysInPeriod > 0 ? activeDaysInPeriod / calendarDaysInPeriod : 1.0);
      if (rawNetPay < proratedFloor) {
        rawNetPay = proratedFloor;
      }
    }

    // End-of-service gratuity calculation (Article 54)
    double gratuityPay = 0.0;
    if (isFinalSettlement || (employeeEndDate != null && !employeeEndDate.isAfter(periodEnd))) {
      gratuityPay = calculateEndOfServiceGratuity(
        basicMonthlySalary: safeSalary,
        joiningDate: employeeStartDate,
        lastWorkingDate: employeeEndDate ?? periodEnd,
      );
    }
    rawNetPay += gratuityPay;

    // Qatar Law No. 17 of 2020: Minimum wage is QAR 1,000 / month
    final minWageThreshold =
        config.enableMinimumWage ? config.minimumWageFloor : 1000.0;
    final hasMinWageWarning = safeSalary > 0 && safeSalary < minWageThreshold;

    return PayrollSummary(
      staffId: staffId,
      staffName: staffName,
      staffEmail: staffEmail,
      staffRole: staffRole,
      monthlySalary: _sanitizeMoney(safeSalary),
      hasSalaryWarning: safeSalary == 0 || employeeStartDate.isAfter(periodEnd),
      presentDays: presentDays,
      absentDays: absentDays,
      lateDays: lateDays,
      overtimeDays: overtimeDays,
      partialDays: partialDays,
      rejectedDays: rejectedDays,
      regularizedDays: regularizedDays,
      suspiciousDays: suspiciousDays, // [BUG-1 FIX]
      approvedLeaveDays: approvedLeaveDays,
      unpaidLeaveDays: unpaidLeaveDays,
      totalHoursWorked: _sanitizeMoney(totalHoursWorked),
      totalLateMinutes: totalLateMinutes,
      totalOvertimeMinutes: totalOvertimeMinutes,
      totalEarlyLeaveMinutes: totalEarlyLeaveMinutes,
      dailyRate: _sanitizeMoney(dailyRate),
      hourlyRate: _sanitizeMoney(hourlyRate),
      grossBasePay: _sanitizeMoney(grossBasePay),
      overtimePay: _sanitizeMoney(overtimePay),
      absentDeduction: _sanitizeMoney(absentDeduction),
      partialDeduction: _sanitizeMoney(partialDeduction),
      lateDeduction: _sanitizeMoney(lateDeduction),
      earlyLeaveDeduction: _sanitizeMoney(earlyLeaveDeduction),
      totalDeductions: _sanitizeMoney(totalDeductions),
      netPay: _sanitizeMoney(rawNetPay),
      housingAllowance: _sanitizeMoney(housingAllowancePay),
      transportAllowance: _sanitizeMoney(transportAllowancePay),
      monthlyHousingAllowance: _sanitizeMoney(config.housingAllowance),
      monthlyTransportAllowance: _sanitizeMoney(config.transportAllowance),
      allowanceProrationFactor: effectiveAllowanceProration.isFinite ? effectiveAllowanceProration : 0.0, // [BUG-3 FIX]
      attendanceSnapshot: _buildAttendanceSnapshot(mutableRecords),
      currency: config.currency,
      branchIds: branchIds,
      month: month,
      year: year,
      computedAt: TimeUtils.nowQatar(), // [BUG-14 FIX] use Qatar timezone
      startDate: startDate,
      endDate: endDate,
      hasDeductionWarning: hasDeductionWarning,
      hasMinWageWarning: hasMinWageWarning,
      qid: qid,
      bankName: bankName,
      iban: iban,
      gratuityPay: _sanitizeMoney(gratuityPay),
      deductionCarryover: _sanitizeMoney(deductionCarryover),
    );
  }

  /// Public helper to compute payroll projection for P&L or other reports
  /// without actually creating a payroll run document.
  PayrollSummary computePnlPayrollProjection({
    required String staffId,
    required String staffName,
    required String staffEmail,
    required String staffRole,
    required double salary,
    required List<Map<String, dynamic>> records,
    required DateTime startDate,
    required DateTime endDate,
    required PayrollConfigData config,
    List<String> branchIds = const [],
    List<Map<String, dynamic>> shifts = const [],
    DateTime? joiningDate,
    DateTime? createdAt,
    DateTime? terminationDate,
    String qid = '',
    String bankName = '',
    String iban = '',
  }) {
    return _compute(
      staffId: staffId,
      staffName: staffName,
      staffEmail: staffEmail,
      staffRole: staffRole,
      salary: salary,
      records: records,
      startDate: startDate,
      endDate: endDate,
      config: config,
      branchIds: branchIds,
      shifts: shifts,
      joiningDate: joiningDate,
      createdAt: createdAt,
      terminationDate: terminationDate,
      qid: qid,
      bankName: bankName,
      iban: iban,
    );
  }

  Future<PayrollConfigData> _defaultConfigForPeriod(
    PayrollConfigService config,
    DateTime periodEnd,
  ) async {
    final history = await _latestConfigHistoryForPeriod(periodEnd: periodEnd);
    if (history != null) return PayrollConfigData.fromMap(history);

    final liveDefault = await _fetchPayrollConfigDoc('default');
    if (liveDefault != null) return liveDefault;
    return config.getConfigForBranch(null);
  }

  Future<Map<String, dynamic>?> _latestConfigHistoryForPeriod({
    String? branchId,
    required DateTime periodEnd,
  }) async {
    try {
      Query<Map<String, dynamic>> query =
          _db.collection('payroll_config_history');
      final normalizedBranchId = branchId?.trim() ?? '';
      if (normalizedBranchId.isNotEmpty) {
        query = query.where('branchIds', arrayContains: normalizedBranchId);
      } else {
        query = query.where('scope', isEqualTo: 'default');
      }
      final snap = await query.limit(500).get();

      Map<String, dynamic>? latest;
      DateTime? latestAt;
      for (final doc in snap.docs) {
        final data = doc.data();
        final effectiveAt = _nullableDateFromValue(data['effective_at']) ??
            _nullableDateFromValue(data['created_at']) ??
            _nullableDateFromValue(data['updated_at']);
        if (effectiveAt == null || effectiveAt.isAfter(periodEnd)) continue;
        if (latestAt == null || effectiveAt.isAfter(latestAt)) {
          latest = data;
          latestAt = effectiveAt;
        }
      }
      return latest;
    } catch (e) {
      debugPrint('⚠️ [Payroll] config history fallback: $e');
      return null;
    }
  }

  // HIGH-1: Cache config doc reads per branch with a 5-minute TTL to prevent N+1 Firestore reads
  static final Map<String, _PayrollConfigDocCacheEntry> _configDocCache = {};

  Future<PayrollConfigData?> _fetchPayrollConfigDoc(String docId, {bool forceRefresh = false}) async {
    final cached = _configDocCache[docId];
    if (!forceRefresh && cached != null && !cached.isExpired) {
      return cached.data;
    }
    try {
      final snap = await _db.collection('payroll_config').doc(docId).get();
      final data = snap.data();
      if (!snap.exists || data == null) {
        _configDocCache[docId] = _PayrollConfigDocCacheEntry(null, DateTime.now());
        return null;
      }
      final parsed = PayrollConfigData.fromMap(data);
      _configDocCache[docId] = _PayrollConfigDocCacheEntry(parsed, DateTime.now());
      return parsed;
    } catch (_) {
      return null;
    }
  }

  Future<List<QueryDocumentSnapshot>> _fetchActiveStaffDocs(
      List<String> branchIds) async {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) {
      final snap = await _db
          .collection('staff')
          .where('isActive', isEqualTo: true)
          .get();
      return snap.docs
          .where((doc) =>
              !_payrollIsDevAdminData(doc.data() as Map<String, dynamic>?))
          .toList();
    }

    final docsById = <String, QueryDocumentSnapshot>{};
    for (var i = 0; i < normalizedBranchIds.length; i += 10) {
      final chunk = normalizedBranchIds.sublist(
        i,
        (i + 10).clamp(0, normalizedBranchIds.length),
      );
      final snap = await _db
          .collection('staff')
          .where('isActive', isEqualTo: true)
          .where('branchIds', arrayContainsAny: chunk)
          .get();
      for (final doc in snap.docs) {
        if (!_payrollIsDevAdminData(doc.data() as Map<String, dynamic>?)) {
          docsById[doc.id] = doc;
        }
      }
    }
    return docsById.values.toList();
  }

  Map<String, dynamic> _buildLinkedPayrollExpenseData({
    required String title,
    required String runId,
    required String runBy,
    required double amount,
    required double baseAmount,
    required double grossAmount,
    required double deductionsAmount,
    required double basePayAmount,
    required double allowanceAmount,
    required double overtimeAmount,
    required int staffCount,
    required List<String> branchIds,
    required DateTime payrollPeriodEnd,
    required int month,
    required int year,
    required String scopeKey,
    required bool isNew,
  }) {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    final data = <String, dynamic>{
      'title': title,
      'description':
          'System-generated salary expense linked to payroll run $runId.',
      'category': 'salaries',
      'frequency': 'oneTime',
      'amount': amount,
      'basePayrollAmount': baseAmount,
      'grossPayrollAmount': grossAmount,
      'payrollDeductionsAmount': deductionsAmount,
      'payrollBasePayAmount': basePayAmount,
      'payrollAllowanceAmount': allowanceAmount,
      'payrollOvertimeAmount': overtimeAmount,
      'payrollStaffCount': staffCount,
      'payrollBreakdown': {
        'staffCount': staffCount,
        'grossPay': grossAmount,
        'netPay': baseAmount,
        'adjustedNetPay': amount,
        'basePay': basePayAmount,
        'allowances': allowanceAmount,
        'overtimePay': overtimeAmount,
        'deductions': deductionsAmount,
      },
      'status': 'active',
      'startDate': Timestamp.fromDate(payrollPeriodEnd),
      'endDate': null,
      'nextDueDate': Timestamp.fromDate(payrollPeriodEnd),
      'lastPaidDate': null,
      'branchIds': normalizedBranchIds,
      'createdBy': runBy,
      'createdByName': runBy,
      'vendorName': 'Staff Payroll',
      'vendorContact': null,
      'tags': ['payroll', '$year-${month.toString().padLeft(2, '0')}'],
      'isRecurring': false,
      'isSystemGenerated': true,
      'sourceType': 'payroll',
      'payableSource': 'payroll',
      'payableStatus': 'payable',
      'paidAmount': 0.0,
      'balanceDue': amount,
      'linkedPayrollRunId': runId,
      'payrollMonth': month,
      'payrollYear': year,
      'payrollScopeKey': scopeKey,
      'updatedAt': FieldValue.serverTimestamp(),
      'paymentHistory': <Map<String, dynamic>>[],
    };
    if (isNew) {
      data['createdAt'] = FieldValue.serverTimestamp();
    }
    return data;
  }

  static DateTime _payrollPeriodEnd(int month, int year) {
    return DateTime(year, month + 1, 0, 23, 59, 59, 999);
  }

  static DateTime? _nullableDateFromValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  static Map<String, List<Map<String, dynamic>>> _parseAdjustments(
      dynamic rawAdj) {
    final parsed = <String, List<Map<String, dynamic>>>{};
    if (rawAdj is! Map) return parsed;
    rawAdj.forEach((key, value) {
      if (value is List) {
        parsed[key.toString()] = value
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    });
    return parsed;
  }

  static double _adjustedTotalNetPay(
    double baseTotal,
    Map<String, List<Map<String, dynamic>>> adjustments,
  ) {
    // CRIT-A: Always start from a valid, finite, non-negative base
    double adjusted = baseTotal.isFinite && baseTotal >= 0 ? baseTotal : 0;
    for (final list in adjustments.values) {
      for (final adjustment in list) {
        final amount = (adjustment['amount'] as num?)?.toDouble() ?? 0.0;
        if (!amount.isFinite) continue; // skip corrupt adjustment entries
        adjusted += adjustment['type'] == 'bonus' ? amount : -amount;
      }
    }
    return adjusted < 0 ? 0.0 : adjusted;
  }

  static String buildPayrollRunId({
    required DateTime startDate,
    required DateTime endDate,
    required Iterable<String> branchIds,
  }) {
    final scopeKey = buildScopeKey(branchIds);
    final qatarStart = TimeUtils.getRestaurantTime(startDate);
    final qatarEnd = TimeUtils.getRestaurantTime(endDate);
    final startStr = DateFormat('yyyyMMdd').format(qatarStart);
    final endStr = DateFormat('yyyyMMdd').format(qatarEnd);
    return 'payroll_${startStr}_${endStr}_${_safeDocSegment(scopeKey)}';
  }

  static String buildPayrollExpenseId(String runId) {
    return 'payroll_${runId.trim()}';
  }

  static String _safeDocSegment(String value) {
    final safe = value
        .trim()
        .replaceAll(RegExp(r'[/\\.#$\[\]]'), '_')
        .replaceAll(RegExp(r'\s+'), '_');
    return safe.isEmpty ? 'global' : safe;
  }

  String _dateStr(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  static List<String> _normalizeBranchIds(Iterable<String> branchIds) {
    return branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }
}

class _PayrollConfigDocCacheEntry {
  final PayrollConfigData? data;
  final DateTime cachedAt;
  _PayrollConfigDocCacheEntry(this.data, this.cachedAt);
  bool get isExpired => DateTime.now().difference(cachedAt).inMinutes >= 5;
}

