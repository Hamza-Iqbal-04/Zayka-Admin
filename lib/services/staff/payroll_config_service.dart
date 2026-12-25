import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import 'hr_safety.dart';

double _configDouble(dynamic value, {double fallback = 0}) {
  final parsed = HrSafety.number(value, fallback: fallback);
  return parsed.isFinite ? parsed : fallback;
}

int _configInt(dynamic value, {int fallback = 0}) {
  return HrSafety.integer(value, fallback: fallback);
}

bool _configBool(dynamic value, {bool fallback = false}) {
  if (value is bool) return value;
  if (value is String) {
    final normalized = value.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1' || normalized == 'yes') {
      return true;
    }
    if (normalized == 'false' || normalized == '0' || normalized == 'no') {
      return false;
    }
  }
  return fallback;
}

List<int> _configWeekendDays(dynamic value) {
  final parsed = <int>{};
  if (value is Iterable) {
    for (final item in value) {
      final day = _configInt(item, fallback: -1);
      if (day >= DateTime.monday && day <= DateTime.sunday) {
        parsed.add(day);
      }
    }
  }
  if (parsed.isEmpty) return [DateTime.friday, DateTime.saturday];
  return parsed.toList()..sort();
}

// ═══════════════════════════════════════════════════════════════════════════
// PAYROLL CONFIG DATA MODEL
// ═══════════════════════════════════════════════════════════════════════════

class PayrollConfigData {
  final int workingDaysPerMonth;
  final double overtimeMultiplier;
  final bool absentDeductionEnabled;
  final String partialShiftDeductionType;
  final bool lateDeductionEnabled;
  final double lateDeductionPerMinute;
  final bool lateDeductionFractionBased;
  final double lateDeductionMaxFraction;
  final int maxHoursPerDay;
  final bool earlyLeaveDeductionEnabled;
  final bool enableOvertime;
  final double housingAllowance;
  final double transportAllowance;
  final String currency;
  final double minimumWageFloor;
  final bool enableMinimumWage;
  final int payrollGracePeriodMinutes;
  final String payrollApprovalMode;
  // ── LMS Settings ──
  final List<int> weekendDays;
  final int annualLeaveQuota;
  final int sickLeaveQuota;
  final DateTime? updatedAt;

  const PayrollConfigData({
    this.workingDaysPerMonth = 26,
    this.overtimeMultiplier = 1.5,
    this.absentDeductionEnabled = true,
    this.partialShiftDeductionType = 'half_day',
    this.lateDeductionEnabled = true,
    this.lateDeductionPerMinute = 0.0,
    this.lateDeductionFractionBased = true,
    this.lateDeductionMaxFraction = 0.5,
    this.maxHoursPerDay = 16,
    this.earlyLeaveDeductionEnabled = true,
    this.enableOvertime = true,
    this.housingAllowance = 0.0,
    this.transportAllowance = 0.0,
    this.currency = 'QAR',
    this.minimumWageFloor = 1000.0,
    this.enableMinimumWage = false,
    this.payrollGracePeriodMinutes = 0,
    this.payrollApprovalMode = 'auto',
    this.weekendDays = const [DateTime.friday, DateTime.saturday],
    this.annualLeaveQuota = 30,
    this.sickLeaveQuota = 14,
    this.updatedAt,
  });

  factory PayrollConfigData.fromMap(Map<String, dynamic> d) {
    return PayrollConfigData(
      workingDaysPerMonth:
          _configInt(d['working_days_per_month'], fallback: 26),
      overtimeMultiplier:
          _configDouble(d['overtime_multiplier'], fallback: 1.5),
      absentDeductionEnabled:
          _configBool(d['absent_deduction_enabled'], fallback: true),
      partialShiftDeductionType:
          d['partial_shift_deduction_type']?.toString() ?? 'half_day',
      lateDeductionEnabled:
          _configBool(d['late_deduction_enabled'], fallback: true),
      lateDeductionPerMinute: _configDouble(d['late_deduction_per_minute']),
      lateDeductionFractionBased:
          _configBool(d['late_deduction_fraction_based'], fallback: true),
      lateDeductionMaxFraction:
          _configDouble(d['late_deduction_max_fraction'], fallback: 0.5),
      maxHoursPerDay: _configInt(d['max_hours_per_day'], fallback: 16),
      earlyLeaveDeductionEnabled:
          _configBool(d['early_leave_deduction_enabled'], fallback: true),
      currency: (d['currency']?.toString().trim().isNotEmpty ?? false)
          ? d['currency'].toString().trim()
          : 'QAR',
      minimumWageFloor: _configDouble(d['minimum_wage_floor']),
      enableMinimumWage: _configBool(d['enable_minimum_wage']),
      payrollGracePeriodMinutes: _configInt(d['payroll_grace_period_minutes']),
      payrollApprovalMode: d['payroll_approval_mode']?.toString() ?? 'auto',
      enableOvertime: _configBool(d['enable_overtime'], fallback: true),
      housingAllowance: _configDouble(d['housing_allowance']),
      transportAllowance: _configDouble(d['transport_allowance']),
      weekendDays: _configWeekendDays(d['weekend_days']),
      annualLeaveQuota: _configInt(d['annual_leave_quota'], fallback: 30),
      sickLeaveQuota: _configInt(d['sick_leave_quota'], fallback: 14),
      updatedAt: HrSafety.date(d['updated_at']),
    );
  }

  Map<String, dynamic> toMap() => {
        'working_days_per_month': workingDaysPerMonth,
        'overtime_multiplier': overtimeMultiplier,
        'absent_deduction_enabled': absentDeductionEnabled,
        'partial_shift_deduction_type': partialShiftDeductionType,
        'late_deduction_enabled': lateDeductionEnabled,
        'late_deduction_per_minute': lateDeductionPerMinute,
        'late_deduction_fraction_based': lateDeductionFractionBased,
        'late_deduction_max_fraction': lateDeductionMaxFraction,
        'max_hours_per_day': maxHoursPerDay,
        'early_leave_deduction_enabled': earlyLeaveDeductionEnabled,
        'currency': currency,
        'minimum_wage_floor': minimumWageFloor,
        'enable_minimum_wage': enableMinimumWage,
        'payroll_grace_period_minutes': payrollGracePeriodMinutes,
        'payroll_approval_mode': payrollApprovalMode,
        'enable_overtime': enableOvertime,
        'housing_allowance': housingAllowance,
        'transport_allowance': transportAllowance,
        'weekend_days': weekendDays,
        'annual_leave_quota': annualLeaveQuota,
        'sick_leave_quota': sickLeaveQuota,
      };
}

class PayrollConfigValidationResult {
  final bool isValid;
  final String message;
  final String reason;

  const PayrollConfigValidationResult._({
    required this.isValid,
    required this.message,
    required this.reason,
  });

  const PayrollConfigValidationResult.valid()
      : this._(isValid: true, message: '', reason: 'valid');

  const PayrollConfigValidationResult.invalid(
    this.message, {
    required this.reason,
  }) : isValid = false;

  static PayrollConfigValidationResult validate(PayrollConfigData config) {
    bool finiteInRange(double value, double min, double max) {
      return value.isFinite && value >= min && value <= max;
    }

    if (config.currency.trim().isEmpty || config.currency.length > 12) {
      return const PayrollConfigValidationResult.invalid(
        'Payroll currency is missing or invalid.',
        reason: 'payroll_config_currency_invalid',
      );
    }
    if (config.workingDaysPerMonth < 1 || config.workingDaysPerMonth > 31) {
      return const PayrollConfigValidationResult.invalid(
        'Working days must be between 1 and 31.',
        reason: 'payroll_config_working_days_invalid',
      );
    }
    if (!finiteInRange(config.overtimeMultiplier, 1, 10)) {
      return const PayrollConfigValidationResult.invalid(
        'Overtime multiplier must be between 1 and 10.',
        reason: 'payroll_config_overtime_invalid',
      );
    }
    if (!finiteInRange(config.lateDeductionPerMinute, 0, 10000)) {
      return const PayrollConfigValidationResult.invalid(
        'Late deduction per minute must be a valid non-negative amount.',
        reason: 'payroll_config_late_deduction_invalid',
      );
    }
    if (!finiteInRange(config.lateDeductionMaxFraction, 0, 1)) {
      return const PayrollConfigValidationResult.invalid(
        'Late deduction max fraction must be between 0 and 1.',
        reason: 'payroll_config_late_fraction_invalid',
      );
    }
    if (config.maxHoursPerDay < 1 || config.maxHoursPerDay > 72) {
      return const PayrollConfigValidationResult.invalid(
        'Maximum hours per day must be between 1 and 72.',
        reason: 'payroll_config_max_hours_invalid',
      );
    }
    if (!finiteInRange(config.housingAllowance, 0, 1000000) ||
        !finiteInRange(config.transportAllowance, 0, 1000000) ||
        !finiteInRange(config.minimumWageFloor, 0, 1000000)) {
      return const PayrollConfigValidationResult.invalid(
        'Allowance and wage floor values must be valid non-negative amounts.',
        reason: 'payroll_config_amount_invalid',
      );
    }
    if (config.payrollGracePeriodMinutes < 0 ||
        config.payrollGracePeriodMinutes > 240) {
      return const PayrollConfigValidationResult.invalid(
        'Payroll grace period must be between 0 and 240 minutes.',
        reason: 'payroll_config_grace_invalid',
      );
    }
    if (config.payrollApprovalMode != 'auto' &&
        config.payrollApprovalMode != 'manual') {
      return const PayrollConfigValidationResult.invalid(
        'Payroll approval mode is invalid.',
        reason: 'payroll_config_approval_mode_invalid',
      );
    }
    if (config.weekendDays.any(
      (day) => day < DateTime.monday || day > DateTime.sunday,
    )) {
      return const PayrollConfigValidationResult.invalid(
        'Weekend configuration is invalid.',
        reason: 'payroll_config_weekend_invalid',
      );
    }
    if (config.annualLeaveQuota < 0 ||
        config.annualLeaveQuota > 365 ||
        config.sickLeaveQuota < 0 ||
        config.sickLeaveQuota > 365) {
      return const PayrollConfigValidationResult.invalid(
        'Leave quotas must be between 0 and 365 days.',
        reason: 'payroll_config_leave_quota_invalid',
      );
    }
    return const PayrollConfigValidationResult.valid();
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// PAYROLL CONFIG SERVICE  — Multi-Branch Enabled
// ═══════════════════════════════════════════════════════════════════════════
// Reads and caches payroll computation rules from the `payroll_config`
// Firestore collection.
// Provides branch-specific overrides with graceful fallbacks to the 'default' doc.
// ═══════════════════════════════════════════════════════════════════════════

class PayrollConfigService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  final Map<String, PayrollConfigData> _configs = {};
  StreamSubscription<QuerySnapshot>? _subscription;
  bool isLoaded = false;
  String? _loadError;
  String? get loadError => _loadError;

  static const String _collection = 'payroll_config';
  static const String _defaultDocId = 'default';

  // ── Accessors ────────────────────────────────────────────────────────────

  /// Get config for a specific branch. Falls back to global default if no
  /// branch-specific override exists.
  PayrollConfigData getConfigForBranch(String? branchId) {
    if (branchId != null && _configs.containsKey(branchId)) {
      return _configs[branchId]!;
    }
    return _configs[_defaultDocId] ?? const PayrollConfigData();
  }

  /// Whether a specific branch has its own override
  bool hasBranchOverride(String branchId) {
    return _configs.containsKey(branchId) && branchId != _defaultDocId;
  }

  /// Returns a plain map snapshot of current config values (for auditability).
  /// Typically called with null for the global snapshot, or specific branchId.
  Map<String, dynamic> toConfigSnapshot([String? branchId]) {
    return getConfigForBranch(branchId).toMap();
  }

  // ── Lifecycle ────────────────────────────────────────────────────────────

  Future<void> load() async {
    _loadError = null;
    try {
      await _subscription?.cancel();
      _subscription = _db.collection(_collection).snapshots().listen(
        _onSnapshot,
        onError: (e) {
          _loadError = e.toString();
          isLoaded = true;
          debugPrint('⛔ PayrollConfigService listener error: $e');
          notifyListeners();
        },
      );
    } catch (e) {
      _loadError = e.toString();
      isLoaded = true;
      debugPrint('⛔ PayrollConfigService load error: $e');
      notifyListeners();
    }
  }

  void _onSnapshot(QuerySnapshot snap) {
    _loadError = null;
    _configs.clear();
    for (final doc in snap.docs) {
      final d = doc.data() as Map<String, dynamic>?;
      if (d != null) {
        _configs[doc.id] = PayrollConfigData.fromMap(d);
      }
    }

    // Populate in-memory defaults without attempting a client write (rules restrict
    // payroll_config writes to super admins).
    _configs.putIfAbsent(_defaultDocId, () => const PayrollConfigData());

    isLoaded = true;
    notifyListeners();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  // ── Public Write ─────────────────────────────────────────────────────────

  Future<void> updateConfig({
    required String? branchId,
    String? changedBy,
    int? workingDaysPerMonth,
    double? overtimeMultiplier,
    bool? absentDeductionEnabled,
    String? partialShiftDeductionType,
    bool? lateDeductionEnabled,
    double? lateDeductionPerMinute,
    bool? lateDeductionFractionBased,
    double? lateDeductionMaxFraction,
    int? maxHoursPerDay,
    bool? earlyLeaveDeductionEnabled,
    String? currency,
    double? minimumWageFloor,
    bool? enableMinimumWage,
    int? payrollGracePeriodMinutes,
    String? payrollApprovalMode,
    bool? enableOvertime,
    double? housingAllowance,
    double? transportAllowance,
    List<int>? weekendDays,
    int? annualLeaveQuota,
    int? sickLeaveQuota,
  }) async {
    final updates = <String, dynamic>{};

    if (workingDaysPerMonth != null) {
      updates['working_days_per_month'] = workingDaysPerMonth;
    }
    if (overtimeMultiplier != null) {
      updates['overtime_multiplier'] = overtimeMultiplier;
    }
    if (absentDeductionEnabled != null) {
      updates['absent_deduction_enabled'] = absentDeductionEnabled;
    }
    if (partialShiftDeductionType != null) {
      updates['partial_shift_deduction_type'] = partialShiftDeductionType;
    }
    if (lateDeductionEnabled != null) {
      updates['late_deduction_enabled'] = lateDeductionEnabled;
    }
    if (lateDeductionPerMinute != null) {
      updates['late_deduction_per_minute'] = lateDeductionPerMinute;
    }
    if (lateDeductionFractionBased != null) {
      updates['late_deduction_fraction_based'] = lateDeductionFractionBased;
    }
    if (lateDeductionMaxFraction != null) {
      updates['late_deduction_max_fraction'] = lateDeductionMaxFraction;
    }
    if (maxHoursPerDay != null) {
      updates['max_hours_per_day'] = maxHoursPerDay;
    }
    if (earlyLeaveDeductionEnabled != null) {
      updates['early_leave_deduction_enabled'] = earlyLeaveDeductionEnabled;
    }
    if (currency != null) {
      updates['currency'] = currency;
    }
    if (minimumWageFloor != null) {
      updates['minimum_wage_floor'] = minimumWageFloor;
    }
    if (enableMinimumWage != null) {
      updates['enable_minimum_wage'] = enableMinimumWage;
    }
    if (payrollGracePeriodMinutes != null) {
      updates['payroll_grace_period_minutes'] = payrollGracePeriodMinutes;
    }
    if (payrollApprovalMode != null) {
      updates['payroll_approval_mode'] = payrollApprovalMode;
    }
    if (enableOvertime != null) {
      updates['enable_overtime'] = enableOvertime;
    }
    if (housingAllowance != null) {
      updates['housing_allowance'] = housingAllowance;
    }
    if (transportAllowance != null) {
      updates['transport_allowance'] = transportAllowance;
    }
    if (weekendDays != null) {
      updates['weekend_days'] = weekendDays;
    }
    if (annualLeaveQuota != null) {
      updates['annual_leave_quota'] = annualLeaveQuota;
    }
    if (sickLeaveQuota != null) {
      updates['sick_leave_quota'] = sickLeaveQuota;
    }

    if (updates.isNotEmpty) {
      updates['updated_at'] = FieldValue.serverTimestamp();
      final targetDoc = branchId ?? _defaultDocId;
      final previous = _configs[targetDoc] ??
          _configs[_defaultDocId] ??
          const PayrollConfigData();
      final snapshotUpdates = Map<String, dynamic>.from(updates)
        ..remove('updated_at');
      final candidate = PayrollConfigData.fromMap({
        ...previous.toMap(),
        ...snapshotUpdates,
      });
      final validation = PayrollConfigValidationResult.validate(candidate);
      if (!validation.isValid) {
        throw Exception('${validation.reason}: ${validation.message}');
      }
      final historySnapshot = <String, dynamic>{
        ...previous.toMap(),
        ...snapshotUpdates,
        'branchIds': targetDoc == _defaultDocId ? <String>[] : [targetDoc],
        'scope': targetDoc == _defaultDocId ? 'default' : 'branch',
        'changed_by': changedBy ?? 'system',
        'changed_fields': snapshotUpdates.keys.toList(),
        'effective_at': FieldValue.serverTimestamp(),
        'created_at': FieldValue.serverTimestamp(),
      };

      final batch = _db.batch();
      batch.set(
        _db.collection(_collection).doc(targetDoc),
        updates,
        SetOptions(merge: true),
      );
      batch.set(
          _db.collection('payroll_config_history').doc(), historySnapshot);
      await batch.commit();
    }
  }

  /// Helper to delete a branch-specific override and revert to global default
  Future<void> removeBranchOverride(String branchId, {String? changedBy}) async {
    if (branchId == _defaultDocId) return; // Cannot delete default
    final defaultSnapshot = getConfigForBranch(null).toMap();
    final batch = _db.batch();
    batch.delete(_db.collection(_collection).doc(branchId));
    batch.set(_db.collection('payroll_config_history').doc(), {
      ...defaultSnapshot,
      'branchIds': [branchId],
      'scope': 'branch',
      'overrideDeleted': true,
      'changed_by': changedBy ?? 'system',
      'effective_at': FieldValue.serverTimestamp(),
      'created_at': FieldValue.serverTimestamp(),
    });
    await batch.commit();
  }

  /// Stream recent configuration audit history
  Stream<QuerySnapshot> getConfigHistoryStream({String? branchId, int limit = 10}) {
    Query q = _db
        .collection('payroll_config_history')
        .orderBy('created_at', descending: true)
        .limit(limit);
    if (branchId != null) {
      q = q.where('branchIds', arrayContains: branchId);
    }
    return q.snapshots();
  }
}
