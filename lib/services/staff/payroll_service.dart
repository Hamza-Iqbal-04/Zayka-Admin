import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../core/app_feature_service.dart';
import '../core/branch_query_snapshot_helper.dart';
import 'payroll_config_service.dart';

double _payrollDoubleFromValue(dynamic value) {
  if (value is num) return value.toDouble();
  if (value is String) {
    return double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
  }
  return 0.0;
}

int _payrollIntFromValue(dynamic value, {int fallback = 0}) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

DateTime _payrollDateFromValue(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  if (value is String) return DateTime.tryParse(value) ?? DateTime.now();
  return DateTime.now();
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
  final Map<String, dynamic> configSnapshot;
  final double totalNetPay;
  final double totalGrossPay;
  final double totalDeductions;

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
    this.configSnapshot = const {},
    this.totalNetPay = 0,
    this.totalGrossPay = 0,
    this.totalDeductions = 0,
  });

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

  factory PayrollRun.fromFirestore(DocumentSnapshot doc) {
    final d = doc.data() as Map<String, dynamic>;
    final rawAdj = (d['adjustments'] as Map<String, dynamic>?) ?? {};
    final Map<String, List<Map<String, dynamic>>> parsedAdj = {};
    rawAdj.forEach((k, v) {
      parsedAdj[k] = _payrollMapListFromValue(v);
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
      configSnapshot: (d['configSnapshot'] as Map<String, dynamic>?) ?? {},
      totalNetPay: _payrollDoubleFromValue(d['totalNetPay']),
      totalGrossPay: computedGross > 0 ? computedGross : storedGross,
      totalDeductions: _payrollDoubleFromValue(d['totalDeductions']),
    );
  }
}

class PayrollService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  static const String payrollFeatureDisabledMessage =
      'Payroll salary expenses require both Payroll and Attendance to be enabled for this tier.';

  static const Set<String> _presentStatuses = {
    'present', 'early', 'late', 'very_late', 'overtime', 'regularized',
    'unscheduled_present',
    'auto_closed',
    'approved_leave', // Paid leave — treated as present, no deduction
  };
  static const Set<String> _lateStatuses = {'late', 'very_late'};
  static const Set<String> _partialStatuses = {'partial_shift', 'early_leave'};
  static const int _standardDayMinutes = 480;

  Future<void> _assertPayrollExpenseCreationEnabled() async {
    final snap = await _db
        .collection(AppFeatureService.configCollection)
        .doc(AppFeatureService.configDocument)
        .get();
    final data = snap.data();
    if (!snap.exists || data == null) return;

    final normalized = AppFeatureService.normalizeFeatureMap(data);
    if (!_normalizedSubFeatureEnabled(normalized, 'finance', 'payroll') ||
        !_normalizedSubFeatureEnabled(
            normalized, 'human_resources', 'attendance')) {
      throw Exception(payrollFeatureDisabledMessage);
    }
  }

  bool _normalizedSubFeatureEnabled(
    Map<String, dynamic> features,
    String module,
    String subFeature,
  ) {
    final moduleMap = features[module];
    if (moduleMap is! Map) return true;
    if (moduleMap['enabled'] == false) return false;
    final value = moduleMap[subFeature];
    return value is bool ? value : true;
  }

  List<Map<String, dynamic>> _buildAttendanceSnapshot(
      List<Map<String, dynamic>> records) {
    return records.map((record) {
      final branchIds = _payrollBranchIdsFromValue(record['branchIds']);
      final dateStr = record['date']?.toString() ?? '';
      if (dateStr.isEmpty) {
        debugPrint('⚠️ [Payroll] Drop corrupt attendance record: missing date field. Record: $record');
      }
      return {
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
            .where('effective_at', isLessThanOrEqualTo: Timestamp.fromDate(periodEnd))
            .orderBy('effective_at', descending: true)
            .limit(1)
            .get();
        if (snap.docs.isNotEmpty) {
          final snapshot = snap.docs.first.data();
          if (snapshot.containsKey('salary') || snapshot.containsKey('monthlySalary')) {
            return _doubleFromValue(snapshot['salary'] ?? snapshot['monthlySalary']);
          }
        }
      } on FirebaseException catch (fe) {
        if (fe.code == 'failed-precondition' || fe.message?.contains('index') == true) {
          debugPrint('⚠️ [Payroll] Index missing for staff_compensation_history, falling back to full scan');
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
            return _doubleFromValue(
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
    required int month,
    required int year,
    required PayrollConfigService config,
    String staffRole = '',
  }) async {
    final startDate = DateTime(year, month, 1);
    final endDate = DateTime(year, month + 1, 0);
    final periodEnd = _payrollPeriodEnd(month, year);
    final snap = await _db
        .collection('attendance')
        .where('staffId', isEqualTo: staffId)
        .where('date', isGreaterThanOrEqualTo: _dateStr(startDate))
        .where('date', isLessThanOrEqualTo: _dateStr(endDate))
        .get();
    final records = snap.docs.map((d) => d.data()).toList();
    List<String> staffBranchIds = [];
    if (records.isNotEmpty) {
      staffBranchIds = _normalizeBranchIds(
        records.expand((record) => _payrollBranchIdsFromValue(
              record['branchIds'],
            )),
      );
    } else {
      final staffDoc = await _db.collection('staff').doc(staffId).get();
      if (staffDoc.exists) {
        final data = staffDoc.data() ?? {};
        staffBranchIds = _payrollBranchIdsFromValue(data['branchIds']);
      }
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
    final staffShifts = shiftSnap.docs
        .map((d) => d.data())
        .toList();

    return _compute(
      staffId: staffId,
      staffName: staffName,
      staffEmail: staffEmail,
      salary: periodSalary,
      staffRole: staffRole,
      records: records,
      month: month,
      year: year,
      config: staffConfig,
      branchIds: staffBranchIds,
      shifts: staffShifts,
    );
  }

  Future<List<PayrollSummary>> computeForBranch({
    required int month,
    required int year,
    required PayrollConfigService config,
    required List<String> branchIds,
  }) async {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    final periodEnd = _payrollPeriodEnd(month, year);
    // EC-5: chunk staff query for >10 branches
    List<QueryDocumentSnapshot> allStaffDocs = [];
    if (normalizedBranchIds.isEmpty) {
      final snap = await _db.collection('staff').get();
      allStaffDocs = snap.docs
          .where((doc) =>
              !_payrollIsDevAdminData(doc.data() as Map<String, dynamic>?))
          .toList();
    } else {
      for (var i = 0; i < normalizedBranchIds.length; i += 10) {
        final chunk = normalizedBranchIds.sublist(
            i, (i + 10).clamp(0, normalizedBranchIds.length));
        final snap = await _db
            .collection('staff')
            .where('branchIds', arrayContainsAny: chunk)
            .get();
        // Deduplicate by doc ID (staff may belong to multiple branches in different chunks)
        final existing = allStaffDocs.map((d) => d.id).toSet();
        allStaffDocs.addAll(snap.docs.where((d) =>
            !existing.contains(d.id) &&
            !_payrollIsDevAdminData(d.data() as Map<String, dynamic>?)));
      }
    }

    final startStr = _dateStr(DateTime(year, month, 1));
    final endStr = _dateStr(DateTime(year, month + 1, 0));

    // EC-5: chunk attendance query for >10 branches
    List<QueryDocumentSnapshot> allAttDocs = [];
    if (normalizedBranchIds.isEmpty) {
      final snap = await _db
          .collection('attendance')
          .where('date', isGreaterThanOrEqualTo: startStr)
          .where('date', isLessThanOrEqualTo: endStr)
          .get();
      allAttDocs = snap.docs;
    } else {
      for (var i = 0; i < normalizedBranchIds.length; i += 10) {
        final chunk = normalizedBranchIds.sublist(
            i, (i + 10).clamp(0, normalizedBranchIds.length));
        final snap = await _db
            .collection('attendance')
            .where('date', isGreaterThanOrEqualTo: startStr)
            .where('date', isLessThanOrEqualTo: endStr)
            .where('branchIds', arrayContainsAny: chunk)
            .get();
        final existing = allAttDocs.map((d) => d.id).toSet();
        allAttDocs.addAll(snap.docs.where((d) => !existing.contains(d.id)));
      }
    }

    final Map<String, List<Map<String, dynamic>>> byStaff = {};
    for (final doc in allAttDocs) {
      final data = doc.data() as Map<String, dynamic>;
      final sid = data['staffId'] as String? ?? '';
      if (sid.isEmpty) continue;
      (byStaff[sid] ??= []).add(data);
    }

    // Fetch shifts for the branch(es) chunk by chunk to be efficient and avoid arrayContainsAny limits
    List<QueryDocumentSnapshot> allShiftDocs = [];
    if (normalizedBranchIds.isEmpty) {
      final snap = await _db.collection('shifts').get();
      allShiftDocs = snap.docs;
    } else {
      for (var i = 0; i < normalizedBranchIds.length; i += 10) {
        final chunk = normalizedBranchIds.sublist(
            i, (i + 10).clamp(0, normalizedBranchIds.length));
        final snap = await _db
            .collection('shifts')
            .where('branchIds', arrayContainsAny: chunk)
            .get();
        final existing = allShiftDocs.map((d) => d.id).toSet();
        allShiftDocs.addAll(snap.docs.where((d) => !existing.contains(d.id)));
      }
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
    for (final sid in byStaff.keys) {
      if (staffDocsById.containsKey(sid)) continue;
      final staffDoc = await _db.collection('staff').doc(sid).get();
      if (staffDoc.exists) staffDocsById[sid] = staffDoc;
    }

    final summaries = <PayrollSummary>[];
    for (final staffDoc in staffDocsById.values) {
      final sd = staffDoc.data() as Map<String, dynamic>? ?? {};
      final sid = staffDoc.id;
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
      final salary = await resolveSalaryForPeriod(
        staffId: sid,
        currentSalary: _doubleFromValue(sd['salary']),
        periodEnd: periodEnd,
      );

      summaries.add(_compute(
        staffId: sid,
        staffName: sd['name'] as String? ?? sid,
        staffEmail: sd['email'] as String? ?? sid,
        staffRole: sd['role'] as String? ?? '',
        salary: salary,
        records: staffRecords,
        month: month,
        year: year,
        config: staffConfig,
        branchIds: payrollBranchIds,
        shifts: shiftsByStaff[sid] ?? const [],
      ));
    }
    summaries.sort((a, b) => a.staffName.compareTo(b.staffName));
    return summaries;
  }

  Future<String> savePayrollRun({
    required int month,
    required int year,
    required String runBy,
    required List<PayrollSummary> summaries,
    required List<String> branchIds,
    required PayrollConfigService config,
    String? existingRunId,
    bool forceRegenerate = false,
  }) async {
    await ConnectionUtils.requireOnline(action: 'save payroll runs');
    await _assertPayrollExpenseCreationEnabled();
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
    final periodStr = DateFormat('MMMM yyyy').format(DateTime(year, month));

    final runDocId = existingRunId?.trim().isNotEmpty == true
        ? existingRunId!.trim()
        : buildPayrollRunId(
            month: month, year: year, branchIds: normalizedBranchIds);
    final docRef = _db.collection('payroll_runs').doc(runDocId);
    
    final payrollPeriodEnd = _payrollPeriodEnd(month, year);
    final defaultConfigSnapshot = (await resolveConfigForPeriod(
      config: config,
      periodEnd: payrollPeriodEnd,
    )).toMap();
    final configSnapshotsByBranch = <String, dynamic>{};
    for (final branchId in normalizedBranchIds) {
      configSnapshotsByBranch[branchId] = (await resolveConfigForPeriod(
        config: config,
        branchId: branchId,
        periodEnd: payrollPeriodEnd,
      )).toMap();
    }

    final runAtTime = DateTime.now();

    await _db.runTransaction((transaction) async {
      final existingRun = await transaction.get(docRef);
      final existingRunData = existingRun.data();
      if (existingRun.exists && !forceRegenerate) {
        throw Exception(
            'This payroll period is already approved and locked. Add an adjustment instead of regenerating the run.');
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

      final runData = <String, dynamic>{
        'month': month,
        'year': year,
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
        'summaries': summaries.map((s) {
          final map = s.toMap();
          map['computedAt'] = Timestamp.fromDate(runAtTime);
          return map;
        }).toList(),
        'status': 'approved',
        'configSnapshot': defaultConfigSnapshot,
        'configSnapshotsByBranch': configSnapshotsByBranch,
        'linkedExpenseId': linkedExpenseId,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (!existingRun.exists) {
        runData['createdAt'] = FieldValue.serverTimestamp();
      }

      final expenseData = _buildLinkedPayrollExpenseData(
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

      transaction.set(docRef, runData, SetOptions(merge: true));
      transaction.set(expenseRef, expenseData, SetOptions(merge: true));
    });

    debugPrint(
        '✅ [Payroll] Run saved via transaction: $runDocId (${summaries.length} staff)');
    return runDocId;
  }

  Future<void> addAdjustment({
    required String runId,
    required String staffId,
    required String type,
    required String label,
    required double amount,
    required String addedBy,
  }) async {
    await ConnectionUtils.requireOnline(action: 'add payroll adjustments');
    if (amount <= 0 || amount.isNaN || amount.isInfinite) {
      throw Exception('Adjustment amount must be greater than zero.');
    }
    final docRef = _db.collection('payroll_runs').doc(runId);
    await _db.runTransaction((tx) async {
      try {
        final snap = await tx.get(docRef);
        if (!snap.exists) return;

        final data = snap.data() as Map<String, dynamic>;

        // Safer cast for web
        final rawAdj = data['adjustments'];
        final Map<String, dynamic> adjMap =
            rawAdj is Map ? Map<String, dynamic>.from(rawAdj) : {};

        final rawStaffAdj = adjMap[staffId];
        final list = List<Map<String, dynamic>>.from(
            (rawStaffAdj is List ? rawStaffAdj : [])
                .map((e) => Map<String, dynamic>.from(e as Map)));

        final String adjustmentId = _db.collection('payroll_runs').doc().id;
        list.add({
          'id': adjustmentId,
          'type': type,
          'label': label,
          'amount': amount,
          'addedBy': addedBy,
          'addedAt': Timestamp.now(),
        });

        final newAdjMap = Map<String, dynamic>.from(adjMap);
        newAdjMap[staffId] = list;

        double adjustedTotal = (data['totalNetPay'] as num?)?.toDouble() ?? 0;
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
            return runningSum + _doubleFromValue(raw['amount']);
          });
          final balanceDue = (adjustedTotal - paidAmount)
              .clamp(0.0, double.infinity)
              .toDouble();
          tx.update(expRef, {
            'amount': adjustedTotal,
            'basePayrollAmount': _doubleFromValue(data['totalNetPay']),
            'payrollBreakdown.adjustedNetPay': adjustedTotal,
            'payrollBreakdown.netPay': _doubleFromValue(data['totalNetPay']),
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
        debugPrint('🔥 [PayrollService] TX ADD CRASH: $e\n$st');
        rethrow;
      }
    }).timeout(const Duration(seconds: 15), onTimeout: () {
      throw Exception('Add adjustment timed out. Please try again.');
    });
  }

  Future<void> removeAdjustment({
    required String runId,
    required String staffId,
    required Map<String, dynamic> adjustment,
  }) async {
    await ConnectionUtils.requireOnline(action: 'remove payroll adjustments');
    final docRef = _db.collection('payroll_runs').doc(runId);
    await _db.runTransaction((tx) async {
      try {
        final snap = await tx.get(docRef);
        if (!snap.exists) return;

        final data = snap.data() as Map<String, dynamic>;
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
            return runningSum + _doubleFromValue(raw['amount']);
          });
          final balanceDue = (adjustedTotal - paidAmount)
              .clamp(0.0, double.infinity)
              .toDouble();
          tx.update(expRef, {
            'amount': adjustedTotal,
            'basePayrollAmount': _doubleFromValue(data['totalNetPay']),
            'payrollBreakdown.adjustedNetPay': adjustedTotal,
            'payrollBreakdown.netPay': _doubleFromValue(data['totalNetPay']),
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
  }

  Future<PayrollRun?> getPayrollRunById(String runId) async {
    final doc = await _db.collection('payroll_runs').doc(runId).get();
    if (!doc.exists) return null;
    return PayrollRun.fromFirestore(doc);
  }

  Future<String?> findExistingPayrollRunId({
    required int month,
    required int year,
    required List<String> branchIds,
  }) async {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    final targetScopeKey = buildScopeKey(normalizedBranchIds);
    final deterministicId = buildPayrollRunId(
      month: month,
      year: year,
      branchIds: normalizedBranchIds,
    );

    final deterministicDoc =
        await _db.collection('payroll_runs').doc(deterministicId).get();
    if (deterministicDoc.exists) return deterministicDoc.id;

    try {
      final snap = await _db
          .collection('payroll_runs')
          .where('month', isEqualTo: month)
          .where('year', isEqualTo: year)
          .where('scopeKey', isEqualTo: targetScopeKey)
          .orderBy('runAt', descending: true)
          .limit(1)
          .get();
      if (snap.docs.isNotEmpty) return snap.docs.first.id;
    } catch (e) {
      debugPrint('⚠️ [Payroll] scopeKey lookup fallback: $e');
    }

    final fallback = await _db
        .collection('payroll_runs')
        .where('month', isEqualTo: month)
        .where('year', isEqualTo: year)
        .orderBy('runAt', descending: true)
        .limit(100)
        .get();
    for (final doc in fallback.docs) {
      final data = doc.data();
      final docScope = data['scopeKey'] as String? ??
          buildScopeKey(_payrollBranchIdsFromValue(data['branchIds']));
      if (docScope == targetScopeKey) return doc.id;
    }
    return null;
  }

  Future<void> deletePayrollRun(String runId) async {
    await ConnectionUtils.requireOnline(action: 'delete payroll runs');
    final docRef = _db.collection('payroll_runs').doc(runId);
    await _db.runTransaction((transaction) async {
      final docSnap = await transaction.get(docRef);
      if (!docSnap.exists) return;
      final data = docSnap.data() ?? const <String, dynamic>{};
      final linkedExpenseId =
          (data['linkedExpenseId'] as String?)?.trim().isNotEmpty == true
              ? (data['linkedExpenseId'] as String).trim()
              : 'payroll_$runId';
      final expenseRef = _db.collection('expenses').doc(linkedExpenseId);
      final expenseSnap = await transaction.get(expenseRef);

      transaction.delete(docRef);

      if (!expenseSnap.exists) return;
      final expenseData = expenseSnap.data() ?? const <String, dynamic>{};
      final paymentHistory = expenseData['paymentHistory'] as List? ?? const [];
      final paidTotal = paymentHistory.fold<double>(0.0, (sum, raw) {
        if (raw is! Map) return sum;
        return sum + _payrollDoubleFromValue(raw['amount']);
      });
      if (paidTotal > 0.01) {
        transaction.set(expenseRef, {
          'payableStatus': 'manager_review_required',
          'sourceCancellationStatus': 'manager_review_required',
          'sourceCancellationReason':
              'Payroll run was deleted after payments were recorded.',
          'sourceCancelledAt': FieldValue.serverTimestamp(),
          'sourceCancelledBy': '',
          'sourceCancelledByName': '',
          'paidAmount': paidTotal,
          'balanceDue': (_payrollDoubleFromValue(expenseData['amount']) -
                  paidTotal)
              .clamp(0.0, double.infinity)
              .toDouble(),
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
        return;
      }
      transaction.set(expenseRef, {
        'status': 'cancelled',
        'payableStatus': 'cancelled',
        'balanceDue': 0.0,
        'cancelledAt': FieldValue.serverTimestamp(),
        'cancelledBy': '',
        'cancelledByName': '',
        'voidReason': 'Payroll run was deleted.',
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    });
  }

  Stream<QuerySnapshot> getPayrollRunsStream(
      {List<String>? branchIds, int limit = 100}) {
    final normalizedBranchIds = _normalizeBranchIds(branchIds ?? const []);
    final q = _db
        .collection('payroll_runs')
        .orderBy('runAt', descending: true)
        .limit(limit);
    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: q,
      branchIds: normalizedBranchIds,
      isSuperAdmin: normalizedBranchIds.isEmpty,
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
        Query leaveQ = _db.collection('leave_requests');
        if (normalizedBranchIds.isNotEmpty &&
            normalizedBranchIds.length <= 10) {
          leaveQ =
              leaveQ.where('branchIds', arrayContainsAny: normalizedBranchIds);
        }
        final leaveSnap = await leaveQ.get();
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
      } catch (_) {}
      // ─────────────────────────────────────────────────────────────────────

      if (run == null) {
        final projectedSummaries = await computeForBranch(
          month: month,
          year: year,
          config: PayrollConfigService(),
          branchIds: normalizedBranchIds,
        );
        final payableSummaries = projectedSummaries.where((summary) {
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
          final totalDays = totalPresent + totalAbsent;
          final attendanceRate = totalDays > 0 ? totalPresent / totalDays : 0.0;
          final absenteeRate = totalDays > 0 ? totalAbsent / totalDays : 0.0;

          return HRAnalyticsSnapshot(
            staffCount: payableSummaries.length,
            totalPayrollCost: totalNetPay,
            avgNetPay: avgNetPay.toDouble(),
            attendanceRate: attendanceRate,
            absenteeRate: absenteeRate,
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
      final totalDays = totalPresent + totalAbsent;
      final attendanceRate = totalDays > 0 ? totalPresent / totalDays : 0.0;
      final absenteeRate = totalDays > 0 ? totalAbsent / totalDays : 0.0;

      return HRAnalyticsSnapshot(
        staffCount: staffCount,
        totalPayrollCost: totalNetPay,
        avgNetPay: avgNetPay.toDouble(),
        attendanceRate: attendanceRate,
        absenteeRate: absenteeRate,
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
    required int month,
    required int year,
    required PayrollConfigData config,
    List<String> branchIds = const [],
    List<Map<String, dynamic>> shifts = const [],
  }) {
    final workingDays =
        config.workingDaysPerMonth > 0 ? config.workingDaysPerMonth : 26;
    final dailyRate = salary / workingDays;
    final hourlyRate = dailyRate / 8.0;

    int presentDays = 0, absentDays = 0, lateDays = 0, overtimeDays = 0;
    int partialDays = 0, rejectedDays = 0, regularizedDays = 0;
    int approvedLeaveDays = 0, unpaidLeaveDays = 0;
    double totalHoursWorked = 0.0;
    int totalLateMinutes = 0,
        totalOvertimeMinutes = 0,
        totalEarlyLeaveMinutes = 0;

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
      final now = TimeUtils.nowQatar();
      final totalDaysInMonth = DateTime(year, month + 1, 0).day;
      final int maxDayToCheck;
      if (year == now.year && month == now.month) {
        maxDayToCheck = now.day;
      } else if (year < now.year || (year == now.year && month < now.month)) {
        maxDayToCheck = totalDaysInMonth;
      } else {
        maxDayToCheck = 0;
      }

      for (int day = 1; day <= maxDayToCheck; day++) {
        final date = DateTime(year, month, day);
        final dateStr =
            '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
        if (!recordedDates.contains(dateStr)) {
          final hasShift = workShiftsByWeekday.containsKey(date.weekday);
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

      String bestStatus = 'absent';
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
        dayHours += (r['totalHoursWorked'] as num?)?.toDouble() ?? 0.0;
        dayLate += (r['lateMinutes'] as num?)?.toInt() ?? 0;
        dayOvertime += (r['overtimeMinutes'] as num?)?.toInt() ?? 0;
        dayEarly += (r['earlyLeaveMinutes'] as num?)?.toInt() ?? 0;

        if (statusPriority(status) > statusPriority(bestStatus)) {
          bestStatus = status;
        }
      }

      // Safeguard daily sums against duplicate record glitches or split shifts
      dayHours = dayHours.clamp(0.0, 16.0);
      dayLate = dayLate.clamp(0, 480);
      dayOvertime = dayOvertime.clamp(0, 480);
      dayEarly = dayEarly.clamp(0, 480);

      totalHoursWorked += dayHours;
      totalLateMinutes += dayLate;
      totalOvertimeMinutes += dayOvertime;
      totalEarlyLeaveMinutes += dayEarly;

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
      } else if (bestStatus == 'absent') {
        absentDays++;
      } else if (_partialStatuses.contains(bestStatus)) {
        partialDays++;
        presentDays++;
      } else if (bestStatus == 'rejected') {
        rejectedDays++;
      } else if (bestStatus == 'suspicious') {
        presentDays++;
      }
    }

    // Apply payroll grace period (forgive late minutes below threshold)
    final effectiveLateMinutes =
        (totalLateMinutes - config.payrollGracePeriodMinutes)
            .clamp(0, totalLateMinutes);

    // PAY-1 FIX: Gross Pay shows the full contractual salary for all working
    // days in the month. Absent deduction is then applied transparently so
    // payslips clearly show: Full Salary → Deductions → Net Pay.
    // Industry standard: grossBasePay = workingDays × dailyRate.
    final grossBasePay = workingDays * dailyRate;
    final payableOvertimeMinutes =
        config.enableOvertime ? totalOvertimeMinutes : 0;
    final overtimePay = (payableOvertimeMinutes / 60.0) *
        hourlyRate *
        config.overtimeMultiplier;

    // Dynamically calculate the proration factor for allowances and minimum wage based on attendance
    // Use actual presentDays so partial month attendance accurately scales allowances.
    final allowanceProrationFactor =
        workingDays > 0 ? (presentDays / workingDays).clamp(0.0, 1.0) : 1.0;

    final unexcusedAbsentDays = (absentDays - unpaidLeaveDays).clamp(0, absentDays);
    final absentDeduction = (unpaidLeaveDays * dailyRate) +
        (config.absentDeductionEnabled ? unexcusedAbsentDays * dailyRate : 0.0);

    double partialDeduction = 0.0;
    if (config.earlyLeaveDeductionEnabled) {
      if (config.partialShiftDeductionType == 'half_day') {
        partialDeduction = partialDays * (dailyRate * 0.5);
      } else {
        partialDeduction =
            (totalEarlyLeaveMinutes / _standardDayMinutes) * dailyRate;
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
    if (config.earlyLeaveDeductionEnabled &&
        totalEarlyLeaveMinutes > 0 &&
        partialDays == 0) {
      earlyLeaveDeduction =
          (totalEarlyLeaveMinutes / _standardDayMinutes) * dailyRate;
    }

    final housingAllowancePay =
        config.housingAllowance * allowanceProrationFactor;
    final transportAllowancePay =
        config.transportAllowance * allowanceProrationFactor;
    double grossWithAllowances =
        grossBasePay + housingAllowancePay + transportAllowancePay;
    final totalDeductions = absentDeduction +
        partialDeduction +
        lateDeduction +
        earlyLeaveDeduction;
    double rawNetPay = grossWithAllowances + overtimePay - totalDeductions;
    if (rawNetPay < 0) rawNetPay = 0.0;

    // Apply minimum wage floor
    if (config.enableMinimumWage) {
      final proratedFloor = config.minimumWageFloor * allowanceProrationFactor;
      if (rawNetPay < proratedFloor) {
        rawNetPay = proratedFloor;
      }
    }

    return PayrollSummary(
      staffId: staffId,
      staffName: staffName,
      staffEmail: staffEmail,
      staffRole: staffRole,
      monthlySalary: salary,
      hasSalaryWarning: salary == 0,
      presentDays: presentDays,
      absentDays: absentDays,
      lateDays: lateDays,
      overtimeDays: overtimeDays,
      partialDays: partialDays,
      rejectedDays: rejectedDays,
      regularizedDays: regularizedDays,
      approvedLeaveDays: approvedLeaveDays,
      unpaidLeaveDays: unpaidLeaveDays,
      totalHoursWorked: totalHoursWorked,
      totalLateMinutes: totalLateMinutes,
      totalOvertimeMinutes: totalOvertimeMinutes,
      totalEarlyLeaveMinutes: totalEarlyLeaveMinutes,
      dailyRate: dailyRate,
      hourlyRate: hourlyRate,
      grossBasePay: grossBasePay,
      overtimePay: overtimePay,
      absentDeduction: absentDeduction,
      partialDeduction: partialDeduction,
      lateDeduction: lateDeduction,
      earlyLeaveDeduction: earlyLeaveDeduction,
      totalDeductions: totalDeductions,
      netPay: rawNetPay,
      housingAllowance: housingAllowancePay,
      transportAllowance: transportAllowancePay,
      monthlyHousingAllowance: config.housingAllowance,
      monthlyTransportAllowance: config.transportAllowance,
      allowanceProrationFactor: allowanceProrationFactor,
      attendanceSnapshot: _buildAttendanceSnapshot(mutableRecords),
      currency: config.currency,
      branchIds: branchIds,
      month: month,
      year: year,
      computedAt: DateTime.now(),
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
    required int month,
    required int year,
    required PayrollConfigData config,
    List<String> branchIds = const [],
    List<Map<String, dynamic>> shifts = const [],
  }) {
    return _compute(
      staffId: staffId,
      staffName: staffName,
      staffEmail: staffEmail,
      staffRole: staffRole,
      salary: salary,
      records: records,
      month: month,
      year: year,
      config: config,
      branchIds: branchIds,
      shifts: shifts,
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

  Future<PayrollConfigData?> _fetchPayrollConfigDoc(String docId) async {
    try {
      final snap = await _db.collection('payroll_config').doc(docId).get();
      final data = snap.data();
      if (!snap.exists || data == null) return null;
      return PayrollConfigData.fromMap(data);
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
    double adjusted = baseTotal;
    for (final list in adjustments.values) {
      for (final adjustment in list) {
        final amount = (adjustment['amount'] as num?)?.toDouble() ?? 0.0;
        adjusted += adjustment['type'] == 'bonus' ? amount : -amount;
      }
    }
    return adjusted < 0 ? 0.0 : adjusted;
  }

  static double _doubleFromValue(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
    }
    return 0.0;
  }

  static String buildPayrollRunId({
    required int month,
    required int year,
    required Iterable<String> branchIds,
  }) {
    final scopeKey = buildScopeKey(branchIds);
    return 'payroll_${year}_${month.toString().padLeft(2, '0')}_${_safeDocSegment(scopeKey)}';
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
