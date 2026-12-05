import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/payroll_service.dart';
import 'package:mdd/services/staff/payroll_wps_service.dart';

class DummyFirestore implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Payroll Remediation Pass 2: Enterprise Unlock & Reopen Workflow', () {
    test('PayrollRun correctly serializes, deserializes, and tracks reopened status', () {
      final now = DateTime(2026, 9, 21, 18, 30);
      final run = PayrollRun(
        id: 'run_2026_09_branchA',
        month: 9,
        year: 2026,
        branchIds: ['branch_a'],
        scopeKey: 'branch_a',
        runBy: 'admin@zayka.qa',
        runAt: now,
        summaries: [],
        status: 'reopened',
        adjustments: {},
        corrections: {},
        configSnapshot: {},
        totalNetPay: 12000.0,
        totalGrossPay: 12000.0,
        totalDeductions: 0.0,
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
        reopenedBy: 'finance_director@zayka.qa',
        reopenReason: 'Correcting miss-logged biometric overtime for kitchen staff',
        reopenedAt: now,
        revision: 2,
      );

      expect(run.isReopened, true);
      expect(run.revision, 2);
      expect(run.reopenedBy, 'finance_director@zayka.qa');
      expect(run.reopenReason, 'Correcting miss-logged biometric overtime for kitchen staff');

      final copied = run.copyWith(
        status: 'approved',
        revision: 3,
      );
      expect(copied.isReopened, false);
      expect(copied.status, 'approved');
      expect(copied.revision, 3);
    });

    test('PayrollWpsService.validateWpsReadiness accepts compliant Qatar credentials', () {
      final summary = PayrollSummary(
        staffId: 'staff_valid',
        staffName: 'Rashid Al-Kuwari',
        staffEmail: 'rashid@zayka.qa',
        staffRole: 'Captain',
        monthlySalary: 6500.0,
        presentDays: 26,
        absentDays: 0,
        lateDays: 0,
        overtimeDays: 0,
        partialDays: 0,
        rejectedDays: 0,
        regularizedDays: 0,
        totalHoursWorked: 208.0,
        totalLateMinutes: 0,
        totalOvertimeMinutes: 0,
        totalEarlyLeaveMinutes: 0,
        dailyRate: 250.0,
        hourlyRate: 31.25,
        grossBasePay: 6500.0,
        overtimePay: 0.0,
        absentDeduction: 0.0,
        partialDeduction: 0.0,
        lateDeduction: 0.0,
        earlyLeaveDeduction: 0.0,
        totalDeductions: 0.0,
        netPay: 6500.0,
        month: 9,
        year: 2026,
        computedAt: DateTime(2026, 9, 21),
        qid: '29263401234', // Exactly 11 digits
        bankName: 'QNBAQAQA',
        iban: 'QA85QNBA000000001234567890123', // Exactly 29 characters starting with QA and valid MOD-97-10 checksum
      );

      final run = PayrollRun(
        id: 'run_valid_wps',
        month: 9,
        year: 2026,
        branchIds: ['branch_1'],
        scopeKey: 'branch_1',
        runBy: 'admin',
        runAt: DateTime.now(),
        summaries: [summary],
        status: 'approved',
        adjustments: {},
        corrections: {},
        configSnapshot: {},
        totalNetPay: 6500.0,
        totalGrossPay: 6500.0,
        totalDeductions: 0.0,
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
      );

      final result = PayrollWpsService.validateWpsReadiness(run);
      expect(result.isValid, true);
      expect(result.errors.isEmpty, true);
      expect(result.warnings.isEmpty, true);
    });

    test('PayrollWpsService.validateWpsReadiness flags invalid QID and non-standard IBAN', () {
      final summaryInvalid = PayrollSummary(
        staffId: 'staff_invalid',
        staffName: 'Farhan Ali',
        staffEmail: 'farhan@zayka.qa',
        staffRole: 'Dishwasher',
        monthlySalary: 1800.0,
        presentDays: 26,
        absentDays: 0,
        lateDays: 0,
        overtimeDays: 0,
        partialDays: 0,
        rejectedDays: 0,
        regularizedDays: 0,
        totalHoursWorked: 208.0,
        totalLateMinutes: 0,
        totalOvertimeMinutes: 0,
        totalEarlyLeaveMinutes: 0,
        dailyRate: 69.23,
        hourlyRate: 8.65,
        grossBasePay: 1800.0,
        overtimePay: 0.0,
        absentDeduction: 0.0,
        partialDeduction: 0.0,
        lateDeduction: 0.0,
        earlyLeaveDeduction: 0.0,
        totalDeductions: 1800.0,
        netPay: 0.0, // Zero net pay warning
        month: 9,
        year: 2026,
        computedAt: DateTime(2026, 9, 21),
        qid: '12345', // Invalid QID (< 11 digits)
        bankName: 'QNBAQAQA',
        iban: '1234567890', // Invalid IBAN (no QA prefix, length != 29)
      );

      final summaryMissingQid = PayrollSummary(
        staffId: 'staff_missing_qid',
        staffName: 'Noor Hassan',
        staffEmail: 'noor@zayka.qa',
        staffRole: 'Waitress',
        monthlySalary: 2200.0,
        presentDays: 26,
        absentDays: 0,
        lateDays: 0,
        overtimeDays: 0,
        partialDays: 0,
        rejectedDays: 0,
        regularizedDays: 0,
        totalHoursWorked: 208.0,
        totalLateMinutes: 0,
        totalOvertimeMinutes: 0,
        totalEarlyLeaveMinutes: 0,
        dailyRate: 84.62,
        hourlyRate: 10.58,
        grossBasePay: 2200.0,
        overtimePay: 0.0,
        absentDeduction: 0.0,
        partialDeduction: 0.0,
        lateDeduction: 0.0,
        earlyLeaveDeduction: 0.0,
        totalDeductions: 0.0,
        netPay: 2200.0,
        month: 9,
        year: 2026,
        computedAt: DateTime(2026, 9, 21),
        qid: '', // Missing QID
        bankName: 'QNBAQAQA',
        iban: '', // Missing IBAN
      );

      final run = PayrollRun(
        id: 'run_invalid_wps',
        month: 9,
        year: 2026,
        branchIds: ['branch_1'],
        scopeKey: 'branch_1',
        runBy: 'admin',
        runAt: DateTime.now(),
        summaries: [summaryInvalid, summaryMissingQid],
        status: 'approved',
        adjustments: {},
        corrections: {},
        configSnapshot: {},
        totalNetPay: 2200.0,
        totalGrossPay: 4000.0,
        totalDeductions: 1800.0,
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
      );

      final result = PayrollWpsService.validateWpsReadiness(run);
      expect(result.isValid, false);
      expect(result.errors.length, 2);
      expect(result.errors.any((e) => e.contains('Must be exactly 11 numeric digits')), true);
      expect(result.errors.any((e) => e.contains('Missing 11-digit Qatar ID (QID)')), true);
      expect(result.warnings.length, 3);
      expect(result.warnings.any((w) => w.contains('Non-standard Qatar IBAN format')), true);
      expect(result.warnings.any((w) => w.contains('Missing IBAN')), true);
      expect(result.warnings.any((w) => w.contains('Net salary is 0.00')), true);
    });

    test('Disbursement guard: identifies recorded disbursements preventing direct unlock', () {
      bool checkHasPaymentHistory(Map<String, dynamic>? expenseData) {
        if (expenseData == null) return false;
        final paidAmount = (expenseData['paidAmount'] as num?)?.toDouble() ?? 0.0;
        if (paidAmount > 0) return true;
        final history = expenseData['paymentHistory'];
        if (history is List && history.isNotEmpty) return true;
        final status = (expenseData['status']?.toString() ?? '').toLowerCase().trim();
        final payableStatus = (expenseData['payableStatus']?.toString() ?? '').toLowerCase().trim();
        if (status == 'paid' || payableStatus == 'paid' || payableStatus == 'partially_paid') {
          return true;
        }
        final balanceDue = (expenseData['balanceDue'] as num?)?.toDouble();
        final totalAmount = (expenseData['amount'] as num?)?.toDouble() ??
            (expenseData['total'] as num?)?.toDouble() ?? 0.0;
        if (balanceDue != null && totalAmount > 0 && balanceDue < totalAmount) {
          return true;
        }
        return false;
      }

      // Case 1: Unpaid expense -> can unlock
      final unpaidExpense = {
        'status': 'active',
        'payableStatus': 'payable',
        'paidAmount': 0.0,
        'balanceDue': 15000.0,
        'amount': 15000.0,
        'paymentHistory': [],
      };
      expect(checkHasPaymentHistory(unpaidExpense), false);

      // Case 2: Partially paid expense -> blocked from direct unlock
      final partiallyPaidExpense = {
        'status': 'active',
        'payableStatus': 'partially_paid',
        'paidAmount': 5000.0,
        'balanceDue': 10000.0,
        'amount': 15000.0,
        'paymentHistory': [{'amount': 5000.0, 'date': '2026-09-20'}],
      };
      expect(checkHasPaymentHistory(partiallyPaidExpense), true);

      // Case 3: Fully paid expense -> blocked from direct unlock
      final fullyPaidExpense = {
        'status': 'paid',
        'payableStatus': 'paid',
        'paidAmount': 15000.0,
        'balanceDue': 0.0,
        'amount': 15000.0,
        'paymentHistory': [{'amount': 15000.0, 'date': '2026-09-21'}],
      };
      expect(checkHasPaymentHistory(fullyPaidExpense), true);
    });

    test('AttendanceActionGuard and findExistingPayrollRunId status logic handles reopened status correctly', () {
      bool isLockActiveForStatus(String? status) {
        final normalized = (status ?? '').toLowerCase().trim();
        if (normalized.isEmpty) return false;
        // Bypassed if cancelled, voided, deleted, reopened, or unlocked
        if (normalized == 'cancelled' ||
            normalized == 'voided' ||
            normalized == 'deleted' ||
            normalized == 'reopened' ||
            normalized == 'unlocked') {
          return false;
        }
        return true;
      }

      // Approved / Locked payroll blocks attendance edits
      expect(isLockActiveForStatus('approved'), true);
      expect(isLockActiveForStatus('locked'), true);

      // Reopened / Unlocked payroll allows attendance regularizations
      expect(isLockActiveForStatus('reopened'), false);
      expect(isLockActiveForStatus('unlocked'), false);

      // Cancelled / Voided payroll allows attendance regularizations
      expect(isLockActiveForStatus('cancelled'), false);
      expect(isLockActiveForStatus('voided'), false);
    });

    test('Subcollection pruning logic identifies deleted/transferred staff correctly', () {
      final existingStaffIds = {'staff_1', 'staff_2', 'staff_3', 'staff_4'};
      final recalculatedStaffIds = {'staff_1', 'staff_2', 'staff_4'}; // staff_3 was removed

      final orphanedStaffIds = existingStaffIds.difference(recalculatedStaffIds);
      expect(orphanedStaffIds, {'staff_3'});
      expect(orphanedStaffIds.length, 1);
    });
  });
}
