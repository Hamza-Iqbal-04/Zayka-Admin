import 'package:flutter/foundation.dart';

import '../../Widgets/Permissions.dart';
import '../core/app_feature_service.dart';
import '../core/feature_access_matrix.dart';
import 'payroll_config_service.dart';

class PayrollActionGuard {
  const PayrollActionGuard._();

  static bool payrollOperational(AppFeatureService features) {
    return FeatureAccessMatrix.forTab(AppTab.payroll)
        .allowsOperational(features);
  }

  static PayrollGuardResult checkPayrollFeature(AppFeatureService features) {
    if (payrollOperational(features)) return PayrollGuardResult.allowed();
    return PayrollGuardResult.blocked(
      'Payroll requires both Payroll and Attendance to be enabled for this tier.',
      reason: 'payroll_feature_disabled',
    );
  }

  static PayrollGuardResult checkManagePermission({
    required Map<String, dynamic> permissions,
    required String role,
  }) {
    final normalizedRole =
        role.trim().toLowerCase().replaceAll(RegExp(r'[\s\-]+'), '_');
    if (normalizedRole == 'super_admin' ||
        normalizedRole == 'superadmin' ||
        normalizedRole == 'admin' ||
        normalizedRole == 'owner' ||
        normalizedRole == 'manager' ||
        normalizedRole == 'branch_admin' ||
        normalizedRole == 'dev_admin') {
      return PayrollGuardResult.allowed();
    }
    if (permissions[Permissions.canManagePayroll] == true) {
      return PayrollGuardResult.allowed();
    }
    return PayrollGuardResult.blocked(
      'You do not have permission to manage payroll.',
      reason: 'payroll_permission_denied',
    );
  }

  static PayrollGuardResult checkBranchScope({
    required Iterable<String> requestedBranchIds,
    required Iterable<String> allowedBranchIds,
    bool isSuperAdmin = false,
  }) {
    final requested = _normalize(requestedBranchIds);
    if (requested.isEmpty) {
      return PayrollGuardResult.blocked(
        'Select at least one branch before running payroll.',
        reason: 'payroll_branch_missing',
      );
    }
    if (isSuperAdmin) return PayrollGuardResult.allowed();
    final allowed = _normalize(allowedBranchIds);
    if (allowed.isEmpty) {
      return PayrollGuardResult.blocked(
        'No branches are assigned to your account. Contact an administrator.',
        reason: 'payroll_branch_denied',
      );
    }
    final allowedSet = allowed.toSet();
    if (requested.every(allowedSet.contains)) {
      return PayrollGuardResult.allowed();
    }
    return PayrollGuardResult.blocked(
      'Payroll branch access changed. Refresh and select an allowed branch.',
      reason: 'payroll_branch_denied',
    );
  }

  static PayrollGuardResult checkConfigReady(
    PayrollConfigService configService, {
    String? branchId,
  }) {
    if (!configService.isLoaded) {
      return PayrollGuardResult.blocked(
        'Payroll settings are still loading. Please wait and try again.',
        reason: 'payroll_config_loading',
      );
    }
    final validation = PayrollConfigValidationResult.validate(
      configService.getConfigForBranch(branchId),
    );
    if (validation.isValid) return PayrollGuardResult.allowed();
    return PayrollGuardResult.blocked(
      validation.message,
      reason: validation.reason,
    );
  }

  static String friendlyError(Object error) {
    final raw = error.toString().replaceAll('Exception: ', '').trim();
    final normalized = raw.toLowerCase();
    if (normalized.contains('payroll_feature_disabled') ||
        normalized.contains('requires both payroll and attendance') ||
        normalized.contains('payroll salary expenses require')) {
      return 'Payroll requires both Payroll and Attendance to be enabled for this tier.';
    }
    if (normalized.contains('attendance_feature_disabled') ||
        normalized.contains('attendance is not available')) {
      return 'Attendance is not available for this tier. Payroll actions are blocked until Attendance is enabled.';
    }
    if (normalized.contains('re-compute') ||
        normalized.contains('recompute') ||
        normalized.contains('stale')) {
      return 'Payroll preview is stale. Re-compute before approving this run.';
    }
    if (normalized.contains('payroll locked') ||
        normalized.contains('locked by payroll')) {
      return 'This attendance record is locked by an approved payroll run.';
    }
    if (normalized.contains('manager_review_required') ||
        normalized.contains('manager review') ||
        normalized.contains('manager reversal')) {
      return 'This payroll record has payment or closure history. Manager review is required.';
    }
    if (normalized.contains('permission-denied') ||
        normalized.contains('permission denied')) {
      return 'Permission denied. Please contact your administrator.';
    }
    if (normalized.contains('network') ||
        normalized.contains('timeout') ||
        normalized.contains('unavailable') ||
        normalized.contains('deadline-exceeded')) {
      return 'Network issue while updating payroll. Please retry.';
    }
    if (raw.isNotEmpty && raw.length <= 180) return raw;
    debugPrint('PayrollActionGuard mapped technical error: $raw');
    return 'Payroll could not be updated safely. Please refresh and try again.';
  }

  static List<String> _normalize(Iterable<String> values) {
    return values
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }
}

class PayrollGuardResult {
  final bool isAllowed;
  final String message;
  final String reason;

  const PayrollGuardResult._({
    required this.isAllowed,
    required this.message,
    required this.reason,
  });

  factory PayrollGuardResult.allowed() {
    return const PayrollGuardResult._(
      isAllowed: true,
      message: '',
      reason: 'allowed',
    );
  }

  factory PayrollGuardResult.blocked(
    String message, {
    required String reason,
  }) {
    return PayrollGuardResult._(
      isAllowed: false,
      message: message,
      reason: reason,
    );
  }

  void throwIfBlocked() {
    if (!isAllowed) throw Exception('$reason: $message');
  }
}
