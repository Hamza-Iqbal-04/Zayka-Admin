import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/Permissions.dart';
import 'package:mdd/services/core/feature_access_matrix.dart';
import 'package:mdd/services/staff/hr_safety.dart';
import 'package:mdd/services/staff/payroll_config_service.dart';
import 'package:mdd/services/staff/payroll_service.dart';

void main() {
  group('HrSafety', () {
    test('parses common Firestore date shapes safely', () {
      final date = DateTime(2026, 6, 10, 9, 30);
      expect(HrSafety.date(Timestamp.fromDate(date)), date);
      expect(HrSafety.date(date), date);
      expect(HrSafety.date(date.millisecondsSinceEpoch), date);
      expect(HrSafety.date(date.toIso8601String()), date);
      expect(HrSafety.date('not-a-date'), isNull);
    });

    test('normalizes branch and status data safely', () {
      expect(HrSafety.stringList(['b2', 'b1', 'b1', '', null]), ['b2', 'b1']);
      expect(HrSafety.normalizeStatus('Very Late'), 'very_late');
      expect(HrSafety.normalizeStatus('manager-review-required'),
          'manager_review_required');
    });

    test('detects payroll-locked attendance records from additive metadata',
        () {
      expect(HrSafety.isPayrollLocked({'payrollLocked': true}), isTrue);
      expect(HrSafety.isPayrollLocked({'payrollRunId': 'run_1'}), isTrue);
      expect(HrSafety.isPayrollLocked({'payrollPeriodKey': '2026-06'}), isTrue);
      expect(HrSafety.isPayrollLocked({'status': 'approved'}), isFalse);
    });
  });

  group('payroll/attendance operational gates', () {
    Map<String, dynamic> features({
      bool attendance = true,
      bool payroll = true,
    }) {
      return {
        'human_resources': {
          'enabled': true,
          'attendance': attendance,
        },
        'finance': {
          'enabled': true,
          'payroll': payroll,
        },
      };
    }

    test('attendance operational gate fails closed on missing config', () {
      expect(
        FeatureAccessMatrix.forTab(AppTab.attendance)
            .allowsRawOperational(const {}),
        isFalse,
      );
    });

    test('payroll operational gate requires payroll and attendance', () {
      expect(
        FeatureAccessMatrix.forTab(AppTab.payroll)
            .allowsRawOperational(features()),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.payroll)
            .allowsRawOperational(features(attendance: false)),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.payroll)
            .allowsRawOperational(features(payroll: false)),
        isFalse,
      );
    });
  });

  group('payroll safety helpers', () {
    test('validates payroll configuration before operational save', () {
      expect(
        PayrollConfigValidationResult.validate(const PayrollConfigData())
            .isValid,
        isTrue,
      );

      final invalid = PayrollConfigValidationResult.validate(
        const PayrollConfigData(
          currency: '',
          workingDaysPerMonth: 0,
          overtimeMultiplier: -2,
          lateDeductionPerMinute: double.infinity,
          lateDeductionMaxFraction: 2,
          maxHoursPerDay: 0,
          payrollGracePeriodMinutes: -1,
          payrollApprovalMode: 'magic',
          weekendDays: [0, 8],
        ),
      );

      expect(invalid.isValid, isFalse);
      expect(invalid.message, isNotEmpty);
    });

    test('preview fingerprint changes when payroll inputs change', () {
      final first = PayrollPreviewFingerprint.fromSummaries(
        month: 6,
        year: 2026,
        branchIds: const ['branch_a'],
        summaries: [
          _summary(
            staffId: 'staff_1',
            attendanceDocId: 'att_1',
            netPay: 1200,
          ),
        ],
        configSnapshot: const {'standardWorkingDays': 26},
      );

      final same = PayrollPreviewFingerprint.fromSummaries(
        month: 6,
        year: 2026,
        branchIds: const ['branch_a'],
        summaries: [
          _summary(
            staffId: 'staff_1',
            attendanceDocId: 'att_1',
            netPay: 1200,
          ),
        ],
        configSnapshot: const {'standardWorkingDays': 26},
      );

      final changedAttendance = PayrollPreviewFingerprint.fromSummaries(
        month: 6,
        year: 2026,
        branchIds: const ['branch_a'],
        summaries: [
          _summary(
            staffId: 'staff_1',
            attendanceDocId: 'att_2',
            netPay: 1200,
          ),
        ],
        configSnapshot: const {'standardWorkingDays': 26},
      );

      final changedPay = PayrollPreviewFingerprint.fromSummaries(
        month: 6,
        year: 2026,
        branchIds: const ['branch_a'],
        summaries: [
          _summary(
            staffId: 'staff_1',
            attendanceDocId: 'att_1',
            netPay: 1300,
          ),
        ],
        configSnapshot: const {'standardWorkingDays': 26},
      );

      expect(first, same);
      expect(first, isNot(changedAttendance));
      expect(first, isNot(changedPay));
    });
  });
}

PayrollSummary _summary({
  required String staffId,
  required String attendanceDocId,
  required double netPay,
}) {
  return PayrollSummary(
    staffId: staffId,
    staffName: 'Staff $staffId',
    staffEmail: '$staffId@example.com',
    monthlySalary: 1500,
    presentDays: 20,
    absentDays: 0,
    lateDays: 0,
    overtimeDays: 0,
    partialDays: 0,
    rejectedDays: 0,
    regularizedDays: 0,
    totalHoursWorked: 160,
    totalLateMinutes: 0,
    totalOvertimeMinutes: 0,
    totalEarlyLeaveMinutes: 0,
    dailyRate: 60,
    hourlyRate: 7.5,
    grossBasePay: 1500,
    overtimePay: 0,
    absentDeduction: 0,
    partialDeduction: 0,
    lateDeduction: 0,
    earlyLeaveDeduction: 0,
    totalDeductions: 0,
    netPay: netPay,
    attendanceSnapshot: [
      {
        'attendanceDocId': attendanceDocId,
        'status': 'approved',
        'updatedAt': DateTime(2026, 6, 10).toIso8601String(),
      }
    ],
    branchIds: const ['branch_a'],
    month: 6,
    year: 2026,
    computedAt: DateTime(2026, 6, 10, 12),
  );
}
