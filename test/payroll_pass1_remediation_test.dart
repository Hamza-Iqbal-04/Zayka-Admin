import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/payroll_config_service.dart';
import 'package:mdd/services/staff/payroll_service.dart';
import 'package:mdd/services/staff/payroll_wps_service.dart';

class DummyFirestore implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Payroll Remediation Pass 1: Statutory Compliance & WPS', () {
    test('PayrollConfigData defaults minimumWageFloor to 1000.0 (Qatar Law 17/2020)', () {
      const config = PayrollConfigData();
      expect(config.minimumWageFloor, 1000.0);
      expect(config.currency, 'QAR');
    });

    test('PayrollSummary properly serializes and deserializes statutory and WPS fields', () {
      final summary = PayrollSummary(
        staffId: 'staff_101',
        staffName: 'Hamad Al-Thani',
        staffEmail: 'hamad@example.com',
        staffRole: 'Head Chef',
        monthlySalary: 8500.0,
        presentDays: 26,
        absentDays: 0,
        lateDays: 0,
        overtimeDays: 4,
        partialDays: 0,
        rejectedDays: 0,
        regularizedDays: 0,
        totalHoursWorked: 208.0,
        totalLateMinutes: 0,
        totalOvertimeMinutes: 480,
        totalEarlyLeaveMinutes: 0,
        dailyRate: 326.92,
        hourlyRate: 40.87,
        grossBasePay: 8500.0,
        overtimePay: 490.44,
        absentDeduction: 0.0,
        partialDeduction: 0.0,
        lateDeduction: 0.0,
        earlyLeaveDeduction: 0.0,
        totalDeductions: 0.0,
        netPay: 8990.44,
        month: 9,
        year: 2026,
        computedAt: DateTime(2026, 9, 21),
        hasDeductionWarning: false,
        hasMinWageWarning: false,
        qid: '28963401234',
        bankName: 'QNBAQAQA',
        iban: 'QA12QNBA000000001234567890123',
      );

      final map = summary.toMap();
      expect(map['qid'], '28963401234');
      expect(map['bankName'], 'QNBAQAQA');
      expect(map['iban'], 'QA12QNBA000000001234567890123');
      expect(map['hasDeductionWarning'], false);
      expect(map['hasMinWageWarning'], false);

      final fromMap = PayrollSummary.fromMap(map);
      expect(fromMap.qid, '28963401234');
      expect(fromMap.bankName, 'QNBAQAQA');
      expect(fromMap.iban, 'QA12QNBA000000001234567890123');
      expect(fromMap.hasDeductionWarning, false);
      expect(fromMap.hasMinWageWarning, false);
    });

    test('Qatar Labor Law Article 70: Flags hasDeductionWarning when deductions exceed 50% of gross wage', () {
      // Gross: 1000 base + 0 OT = 1000. Deductions: 600 (> 50%).
      final payrollService = PayrollService(firestore: DummyFirestore());
      final summary = payrollService.computePnlPayrollProjection(
        staffId: 'staff_ded_01',
        staffName: 'Tariq Aziz',
        staffEmail: 'tariq@example.com',
        staffRole: 'Waiter',
        salary: 1000.0,
        records: [
          // 18 absent days out of 26 working days -> absent deduction > 50% of salary
          for (var i = 1; i <= 18; i++)
            {
              'date': '2026-09-${i.toString().padLeft(2, '0')}',
              'status': 'absent',
              'totalHoursWorked': 0.0,
            },
        ],
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
        config: const PayrollConfigData(
          workingDaysPerMonth: 26,
          absentDeductionEnabled: true,
        ),
      );

      expect(summary.totalDeductions > summary.totalGrossEarnings * 0.50, true);
      expect(summary.hasDeductionWarning, true);
    });

    test('Qatar Law 17/2020: Flags hasMinWageWarning when basic wage is below QAR 1,000', () {
      final payrollService = PayrollService(firestore: DummyFirestore());
      final summary = payrollService.computePnlPayrollProjection(
        staffId: 'staff_underpaid',
        staffName: 'Worker Underpaid',
        staffEmail: 'worker@example.com',
        staffRole: 'Kitchen Porter',
        salary: 800.0, // Below statutory QAR 1,000 minimum
        records: [],
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
        config: const PayrollConfigData(
          minimumWageFloor: 1000.0,
        ),
      );

      expect(summary.hasMinWageWarning, true);
    });

    test('PayrollWpsService generates compliant Qatar SIF and CSV files', () {
      final summary1 = PayrollSummary(
        staffId: 'staff_1',
        staffName: 'Ahmed Mansoor',
        staffEmail: 'ahmed@example.com',
        staffRole: 'Manager',
        monthlySalary: 6000.0,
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
        dailyRate: 230.77,
        hourlyRate: 28.85,
        grossBasePay: 6000.0,
        overtimePay: 0.0,
        absentDeduction: 0.0,
        partialDeduction: 0.0,
        lateDeduction: 0.0,
        earlyLeaveDeduction: 0.0,
        totalDeductions: 0.0,
        netPay: 6000.0,
        month: 9,
        year: 2026,
        computedAt: DateTime(2026, 9, 21),
        qid: '29012345678',
        bankName: 'QNBAQAQA',
        iban: 'QA32QNBA000000001111222233334',
      );

      final summary2 = PayrollSummary(
        staffId: 'staff_2',
        staffName: 'Rashid Khan',
        staffEmail: 'rashid@example.com',
        staffRole: 'Server',
        monthlySalary: 2500.0,
        presentDays: 26,
        absentDays: 0,
        lateDays: 0,
        overtimeDays: 2,
        partialDays: 0,
        rejectedDays: 0,
        regularizedDays: 0,
        totalHoursWorked: 216.0,
        totalLateMinutes: 0,
        totalOvertimeMinutes: 240,
        totalEarlyLeaveMinutes: 0,
        dailyRate: 96.15,
        hourlyRate: 12.02,
        grossBasePay: 2500.0,
        overtimePay: 72.12,
        absentDeduction: 0.0,
        partialDeduction: 0.0,
        lateDeduction: 0.0,
        earlyLeaveDeduction: 0.0,
        totalDeductions: 0.0,
        netPay: 2572.12,
        month: 9,
        year: 2026,
        computedAt: DateTime(2026, 9, 21),
        qid: '29387654321',
        bankName: 'CBQAQAQA',
        iban: 'QA34CBQA000000009999888877776',
      );

      final run = PayrollRun(
        id: 'run_2026_09_branch1',
        month: 9,
        year: 2026,
        branchIds: ['branch_1'],
        scopeKey: 'branch_1',
        runBy: 'admin@zayka.qa',
        runAt: DateTime(2026, 9, 21, 15, 0),
        summaries: [summary1, summary2],
        status: 'approved',
        adjustments: {},
        corrections: {},
        configSnapshot: {},
        totalNetPay: 8572.12,
        totalGrossPay: 8572.12,
        totalDeductions: 0.0,
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
      );

      // SIF generation
      final sif = PayrollWpsService.generateWpsSifContent(
        run: run,
        employerEstId: '12345678',
        payerBankBic: 'QNBAQAQA',
        payerIban: 'QA00QNBA000000009876543210123',
      );

      expect(sif.contains('EDR,12345678,QNBAQAQA,QA00QNBA000000009876543210123,2026-09,8572.12,2,'), true);
      expect(sif.contains('SDR,29012345678,Ahmed Mansoor,QNBAQAQA,QA32QNBA000000001111222233334,M,26,6000.00,6000.00,0.00,0.00,0.00,PENDING'), true);
      expect(sif.contains('SDR,29387654321,Rashid Khan,CBQAQAQA,QA34CBQA000000009999888877776,M,26,2572.12,2500.00,0.00,72.12,0.00,PENDING'), true);

      // CSV generation
      final csv = PayrollWpsService.generateWpsCsvContent(
        run: run,
        employerEstId: '12345678',
        payerBankBic: 'QNBAQAQA',
        payerIban: 'QA00QNBA000000009876543210123',
      );

      expect(csv.contains('Record Type,Employer Establishment ID'), true);
      expect(csv.contains('SDR,12345678,QNBAQAQA,QA00QNBA000000009876543210123,2026-09,29012345678,"Ahmed Mansoor"'), true);
    });
  });
}
