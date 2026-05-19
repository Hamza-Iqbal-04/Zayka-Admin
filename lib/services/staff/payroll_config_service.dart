import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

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
    this.minimumWageFloor = 0.0,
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
      workingDaysPerMonth: (d['working_days_per_month'] as num?)?.toInt() ?? 26,
      overtimeMultiplier: (d['overtime_multiplier'] as num?)?.toDouble() ?? 1.5,
      absentDeductionEnabled: d['absent_deduction_enabled'] as bool? ?? true,
      partialShiftDeductionType:
          d['partial_shift_deduction_type'] as String? ?? 'half_day',
      lateDeductionEnabled: d['late_deduction_enabled'] as bool? ?? true,
      lateDeductionPerMinute:
          (d['late_deduction_per_minute'] as num?)?.toDouble() ?? 0.0,
      lateDeductionFractionBased:
          d['late_deduction_fraction_based'] as bool? ?? true,
      lateDeductionMaxFraction:
          (d['late_deduction_max_fraction'] as num?)?.toDouble() ?? 0.5,
      maxHoursPerDay: (d['max_hours_per_day'] as num?)?.toInt() ?? 16,
      earlyLeaveDeductionEnabled:
          d['early_leave_deduction_enabled'] as bool? ?? true,
      currency: d['currency'] as String? ?? 'QAR',
      minimumWageFloor: (d['minimum_wage_floor'] as num?)?.toDouble() ?? 0.0,
      enableMinimumWage: d['enable_minimum_wage'] as bool? ?? false,
      payrollGracePeriodMinutes:
          (d['payroll_grace_period_minutes'] as num?)?.toInt() ?? 0,
      payrollApprovalMode: d['payroll_approval_mode'] as String? ?? 'auto',
      enableOvertime: d['enable_overtime'] as bool? ?? true,
      housingAllowance: (d['housing_allowance'] as num?)?.toDouble() ?? 0.0,
      transportAllowance: (d['transport_allowance'] as num?)?.toDouble() ?? 0.0,
      weekendDays: (d['weekend_days'] as List?)
              ?.map((e) => (e as num).toInt())
              .toList() ??
          [DateTime.friday, DateTime.saturday],
      annualLeaveQuota: (d['annual_leave_quota'] as num?)?.toInt() ?? 30,
      sickLeaveQuota: (d['sick_leave_quota'] as num?)?.toInt() ?? 14,
      updatedAt: (d['updated_at'] as Timestamp?)?.toDate(),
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

// ═══════════════════════════════════════════════════════════════════════════
// PAYROLL CONFIG SERVICE  — Multi-Branch Enabled
// ═══════════════════════════════════════════════════════════════════════════
// Reads and caches payroll computation rules from the `payroll_config`
// Firestore collection.
// Provides branch-specific overrides with graceful fallbacks to the 'default' doc.
// ═══════════════════════════════════════════════════════════════════════════

class PayrollConfigService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  StreamSubscription<QuerySnapshot>? _sub;

  final Map<String, PayrollConfigData> _configs = {};
  bool isLoaded = false;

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

  Future<void> startListening() async {
    _sub?.cancel();

    if (kIsWeb) {
      await Future.delayed(const Duration(milliseconds: 1500));
    }

    try {
      _sub = _db.collection(_collection).snapshots().listen(_onSnapshot,
          onError: (e) {
        debugPrint('⚠️ PayrollConfigService error: $e');
      });
    } catch (e) {
      debugPrint('⚠️ Ignored PayrollConfigService listener error: $e');
    }
  }

  Future<void> stopListening() async {
    await _sub?.cancel();
    _sub = null;
  }

  void _onSnapshot(QuerySnapshot snap) {
    _configs.clear();
    for (final doc in snap.docs) {
      final d = doc.data() as Map<String, dynamic>?;
      if (d != null) {
        _configs[doc.id] = PayrollConfigData.fromMap(d);
      }
    }

    // Ensure default exists in our local map. If it's missing in Firestore,
    // we should create it to initialize the system properly.
    if (!_configs.containsKey(_defaultDocId)) {
      _createDefaults(_defaultDocId);
    }

    isLoaded = true;
    notifyListeners();
  }

  Future<void> _createDefaults(String docId) async {
    final def = const PayrollConfigData();
    await _db.collection(_collection).doc(docId).set(def.toMap());
  }

  // ── Public Write ─────────────────────────────────────────────────────────

  Future<void> updateConfig({
    required String? branchId,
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

    if (workingDaysPerMonth != null)
      updates['working_days_per_month'] = workingDaysPerMonth;
    if (overtimeMultiplier != null)
      updates['overtime_multiplier'] = overtimeMultiplier;
    if (absentDeductionEnabled != null)
      updates['absent_deduction_enabled'] = absentDeductionEnabled;
    if (partialShiftDeductionType != null)
      updates['partial_shift_deduction_type'] = partialShiftDeductionType;
    if (lateDeductionEnabled != null)
      updates['late_deduction_enabled'] = lateDeductionEnabled;
    if (lateDeductionPerMinute != null)
      updates['late_deduction_per_minute'] = lateDeductionPerMinute;
    if (lateDeductionFractionBased != null)
      updates['late_deduction_fraction_based'] = lateDeductionFractionBased;
    if (lateDeductionMaxFraction != null)
      updates['late_deduction_max_fraction'] = lateDeductionMaxFraction;
    if (maxHoursPerDay != null) updates['max_hours_per_day'] = maxHoursPerDay;
    if (earlyLeaveDeductionEnabled != null)
      updates['early_leave_deduction_enabled'] = earlyLeaveDeductionEnabled;
    if (currency != null) updates['currency'] = currency;
    if (minimumWageFloor != null)
      updates['minimum_wage_floor'] = minimumWageFloor;
    if (enableMinimumWage != null)
      updates['enable_minimum_wage'] = enableMinimumWage;
    if (payrollGracePeriodMinutes != null)
      updates['payroll_grace_period_minutes'] = payrollGracePeriodMinutes;
    if (payrollApprovalMode != null)
      updates['payroll_approval_mode'] = payrollApprovalMode;
    if (enableOvertime != null) updates['enable_overtime'] = enableOvertime;
    if (housingAllowance != null)
      updates['housing_allowance'] = housingAllowance;
    if (transportAllowance != null)
      updates['transport_allowance'] = transportAllowance;
    if (weekendDays != null) updates['weekend_days'] = weekendDays;
    if (annualLeaveQuota != null)
      updates['annual_leave_quota'] = annualLeaveQuota;
    if (sickLeaveQuota != null) updates['sick_leave_quota'] = sickLeaveQuota;

    if (updates.isNotEmpty) {
      updates['updated_at'] = FieldValue.serverTimestamp();
      final targetDoc = branchId ?? _defaultDocId;
      final previous = _configs[targetDoc] ??
          _configs[_defaultDocId] ??
          const PayrollConfigData();
      final snapshotUpdates = Map<String, dynamic>.from(updates)
        ..remove('updated_at');
      final historySnapshot = <String, dynamic>{
        ...previous.toMap(),
        ...snapshotUpdates,
        'branchIds': targetDoc == _defaultDocId ? <String>[] : [targetDoc],
        'scope': targetDoc == _defaultDocId ? 'default' : 'branch',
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
  Future<void> removeBranchOverride(String branchId) async {
    if (branchId == _defaultDocId) return; // Cannot delete default
    final defaultSnapshot = getConfigForBranch(null).toMap();
    final batch = _db.batch();
    batch.delete(_db.collection(_collection).doc(branchId));
    batch.set(_db.collection('payroll_config_history').doc(), {
      ...defaultSnapshot,
      'branchIds': [branchId],
      'scope': 'branch',
      'overrideDeleted': true,
      'effective_at': FieldValue.serverTimestamp(),
      'created_at': FieldValue.serverTimestamp(),
    });
    await batch.commit();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
