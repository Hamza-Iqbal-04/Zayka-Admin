// test/attendance_overtime_and_shifts_edge_cases_test.dart
// Unit tests covering edge cases in shift calculations, late arrivals,
// overnight shifts, break deductions, and overtime gating.

import 'package:flutter_test/flutter_test.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:mdd/services/staff/staff_service.dart';
import 'package:mdd/services/staff/payroll_service.dart';
import 'package:mdd/services/staff/payroll_config_service.dart';
import 'package:mdd/services/staff/payroll_wps_service.dart';

class _DummyFirestore implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Attendance & Overtime Core Edge Cases (Qatar Labor Law Article 73)', () {
    test('USER ANOMALY: Scheduled 9am-6pm, clocked in at 9:28pm -> Overtime MUST be 0', () {
      final date = DateTime(2026, 9, 26);
      final clockInAt = DateTime(date.year, date.month, date.day, 21, 28); // 9:28 PM (12h 28m late)
      final clockOutAt = DateTime(date.year, date.month, date.day, 22, 30); // 10:30 PM (worked 1h 2m)

      final metrics = StaffService.computeClockOutMetrics(
        clockInAt: clockInAt,
        clockOutAt: clockOutAt,
        scheduledStart: '09:00',
        scheduledEnd: '18:00',
        overtimeTrigger: 10,
        initialStatus: 'very_late',
      );

      // The employee only worked 1.033 hours, scheduled for 9.0 hours.
      // Even though departure (22:30) is past shiftEnd (18:00),
      // actual worked time (62 min) is less than scheduled duration (540 min).
      // They must receive 0 overtime!
      expect(metrics['overtimeMinutes'], equals(0));
      expect(metrics['status'], equals('very_late'));
      expect(metrics['isSuspicious'], isFalse);
    });

    test('Legitimate Overtime: Full 9h shift + 2h extra -> Awards correct overtime', () {
      final date = DateTime(2026, 9, 26);
      final clockInAt = DateTime(date.year, date.month, date.day, 9, 0); // 9:00 AM
      final clockOutAt = DateTime(date.year, date.month, date.day, 20, 0); // 8:00 PM (11 hours worked)

      final metrics = StaffService.computeClockOutMetrics(
        clockInAt: clockInAt,
        clockOutAt: clockOutAt,
        scheduledStart: '09:00',
        scheduledEnd: '18:00',
        overtimeTrigger: 10,
      );

      // Scheduled: 9 hours (540 min). Actual: 11 hours (660 min). Net excess: 120 min.
      // Diff from end: 120 min. Minus trigger (10 min) = 110 min overtime.
      expect(metrics['overtimeMinutes'], equals(110));
      expect(metrics['status'], equals('overtime'));
    });

    test('Late Arrival With Late Departure (< scheduled duration) -> 0 Overtime', () {
      final date = DateTime(2026, 9, 26);
      final clockInAt = DateTime(date.year, date.month, date.day, 14, 0); // 2:00 PM (5 hours late)
      final clockOutAt = DateTime(date.year, date.month, date.day, 19, 0); // 7:00 PM (1 hour past shiftEnd)

      final metrics = StaffService.computeClockOutMetrics(
        clockInAt: clockInAt,
        clockOutAt: clockOutAt,
        scheduledStart: '09:00',
        scheduledEnd: '18:00',
        overtimeTrigger: 10,
        initialStatus: 'very_late',
      );

      // Scheduled: 9 hours. Worked: 5 hours. Net excess: -4 hours.
      // Must not receive overtime for simply being in the building after 6 PM!
      expect(metrics['overtimeMinutes'], equals(0));
      expect(metrics['status'], equals('very_late'));
    });

    test('Late Arrival With Extended Departure (> scheduled duration) -> Capped by Net Excess', () {
      final date = DateTime(2026, 9, 26);
      final clockInAt = DateTime(date.year, date.month, date.day, 10, 0); // 10:00 AM (1 hour late)
      final clockOutAt = DateTime(date.year, date.month, date.day, 20, 0); // 8:00 PM (10 hours worked)

      final metrics = StaffService.computeClockOutMetrics(
        clockInAt: clockInAt,
        clockOutAt: clockOutAt,
        scheduledStart: '09:00',
        scheduledEnd: '18:00',
        overtimeTrigger: 10,
        initialStatus: 'late',
      );

      // Scheduled: 9 hours (540 min). Worked: 10 hours (600 min). Net excess: 60 min.
      // Diff from end: 120 min (20:00 - 18:00). Diff minus trigger = 110 min.
      // Overtime is capped by net excess: min(110, 60) = 60 min!
      expect(metrics['overtimeMinutes'], equals(60));
      expect(metrics['status'], equals('overtime'));
    });

    test('Break Deduction (Art. 73) Drops Worked Hours Below Shift -> 0 Overtime', () {
      final date = DateTime(2026, 9, 26);
      final clockInAt = DateTime(date.year, date.month, date.day, 9, 0); // 9:00 AM
      final clockOutAt = DateTime(date.year, date.month, date.day, 19, 0); // 7:00 PM (10h raw)

      final metrics = StaffService.computeClockOutMetrics(
        clockInAt: clockInAt,
        clockOutAt: clockOutAt,
        scheduledStart: '09:00',
        scheduledEnd: '18:00',
        sessionBreakMinutes: 90, // 1.5h unpaid break -> Net worked: 8.5 hours (< 9h scheduled)
        overtimeTrigger: 10,
      );

      expect(metrics['totalHoursWorked'], equals(8.5));
      expect(metrics['overtimeMinutes'], equals(0));
    });

    test('Inverted Timestamps Guard throws StateError', () {
      final date = DateTime(2026, 9, 26);
      final clockInAt = DateTime(date.year, date.month, date.day, 14, 0);
      final clockOutAt = DateTime(date.year, date.month, date.day, 13, 0); // Earlier than clockIn!

      expect(
        () => StaffService.computeClockOutMetrics(
          clockInAt: clockInAt,
          clockOutAt: clockOutAt,
          scheduledStart: '09:00',
          scheduledEnd: '18:00',
        ),
        throwsStateError,
      );
    });

    test('Abandoned / Zombie Session (> 16h) flagged suspicious and 0 overtime', () {
      final date = DateTime(2026, 9, 26);
      final clockInAt = DateTime(date.year, date.month, date.day, 9, 0);
      final clockOutAt = date.add(const Duration(hours: 36)); // Clock out 36 hours later

      final metrics = StaffService.computeClockOutMetrics(
        clockInAt: clockInAt,
        clockOutAt: clockOutAt,
        scheduledStart: '09:00',
        scheduledEnd: '18:00',
        maxHoursPerDay: 16.0,
      );

      expect(metrics['isSuspicious'], isTrue);
      expect(metrics['status'], equals('suspicious'));
      expect(metrics['totalHoursWorked'], equals(16.0));
      expect(metrics['overtimeMinutes'], equals(0));
    });
  });

  group('Overnight Shift Anchor & Date Resolution', () {
    test('Overnight Shift (22:00 to 06:00): Morning arrival at 01:00 AM resolves shiftEnd on same morning', () {
      // Worker scheduled 22:00 Saturday to 06:00 Sunday.
      // Clocks in at 01:00 AM Sunday.
      final clockInSunday = DateTime(2026, 9, 27, 1, 0);

      final shiftEnd = StaffService.shiftEndOnClockInDate(
        clockInDate: clockInSunday,
        scheduledStart: '22:00',
        scheduledEnd: '06:00',
      );

      final shiftStart = StaffService.shiftStartOnClockInDate(
        clockInDate: clockInSunday,
        scheduledStart: '22:00',
        scheduledEnd: '06:00',
      );

      // shiftStart must be Saturday 22:00
      expect(shiftStart, equals(DateTime(2026, 9, 26, 22, 0)));
      // shiftEnd must be Sunday 06:00 (NOT Monday 06:00!)
      expect(shiftEnd, equals(DateTime(2026, 9, 27, 6, 0)));

      // Shift duration must be exactly 8 hours (480 minutes)
      expect(shiftEnd!.difference(shiftStart!).inMinutes, equals(480));

      // Worker is 3 hours late (180 minutes)
      expect(clockInSunday.difference(shiftStart).inMinutes, equals(180));
    });

    test('Overnight Shift (22:00 to 06:00): Evening arrival at 22:30 Saturday adds 1 day to shiftEnd', () {
      final clockInSaturday = DateTime(2026, 9, 26, 22, 30);

      final shiftEnd = StaffService.shiftEndOnClockInDate(
        clockInDate: clockInSaturday,
        scheduledStart: '22:00',
        scheduledEnd: '06:00',
      );

      final shiftStart = StaffService.shiftStartOnClockInDate(
        clockInDate: clockInSaturday,
        scheduledStart: '22:00',
        scheduledEnd: '06:00',
      );

      expect(shiftStart, equals(DateTime(2026, 9, 26, 22, 0)));
      expect(shiftEnd, equals(DateTime(2026, 9, 27, 6, 0)));
      expect(shiftEnd!.difference(shiftStart!).inMinutes, equals(480));
    });
  });

  group('Payroll Projection Gating for Rejected & Suspicious Records', () {
    test('Rejected attendance record contributes 0 hours, 0 overtime, and 0 deductions', () {
      final payrollService = PayrollService(firestore: _DummyFirestore());
      final clockIn = DateTime(2026, 9, 10, 9, 0);
      final clockOut = DateTime(2026, 9, 10, 20, 0); // 11 hours

      final summary = payrollService.computePnlPayrollProjection(
        staffId: 'staff_rejected',
        staffName: 'Fraudulent Punch',
        staffEmail: 'fraud@example.com',
        staffRole: 'Server',
        salary: 3000.0,
        records: [
          {
            'date': '2026-09-10',
            'status': 'rejected', // MANAGER REJECTED
            'clockIn': clockIn.toIso8601String(),
            'clockOut': clockOut.toIso8601String(),
            'totalHoursWorked': 11.0,
            'overtimeMinutes': 110,
          }
        ],
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
        config: const PayrollConfigData(
          workingDaysPerMonth: 26,
          enableOvertime: true,
        ),
      );

      expect(summary.rejectedDays, equals(1));
      expect(summary.totalHoursWorked, equals(0.0));
      expect(summary.totalOvertimeMinutes, equals(0));
      expect(summary.overtimePay, equals(0.0));
    });

    test('Unapproved suspicious attendance contributes 0 hours, 0 overtime, treated as absent', () {
      final payrollService = PayrollService(firestore: _DummyFirestore());
      final clockIn = DateTime(2026, 9, 10, 9, 0);
      final clockOut = DateTime(2026, 9, 11, 18, 0); // 33 hours (forgot to clock out)

      final summary = payrollService.computePnlPayrollProjection(
        staffId: 'staff_suspicious_unapproved',
        staffName: 'Zombie Session Worker',
        staffEmail: 'zombie@example.com',
        staffRole: 'Kitchen',
        salary: 3000.0,
        records: [
          {
            'date': '2026-09-10',
            'status': 'suspicious',
            'isApproved': false, // UNAPPROVED
            'clockIn': clockIn.toIso8601String(),
            'clockOut': clockOut.toIso8601String(),
            'totalHoursWorked': 16.0,
            'overtimeMinutes': 480,
          }
        ],
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
        config: const PayrollConfigData(
          workingDaysPerMonth: 26,
          enableOvertime: true,
          absentDeductionEnabled: true,
        ),
      );

      expect(summary.suspiciousDays, equals(1));
      expect(summary.presentDays, equals(0));
      expect(summary.absentDays, equals(1));
      expect(summary.totalHoursWorked, equals(0.0));
      expect(summary.totalOvertimeMinutes, equals(0));
      expect(summary.overtimePay, equals(0.0));
    });
  });

  group('WPS & Statutory Salary Edge Cases', () {
    test('WPS validation rejects negative net salary as an error', () {
      final summary = PayrollSummary(
        staffId: 'staff_neg',
        staffName: 'High Deduction Staff',
        staffEmail: 'neg@example.com',
        staffRole: 'Waiter',
        monthlySalary: 2000.0,
        presentDays: 20,
        absentDays: 0,
        lateDays: 0,
        overtimeDays: 0,
        partialDays: 0,
        rejectedDays: 0,
        regularizedDays: 0,
        totalHoursWorked: 160.0,
        totalLateMinutes: 0,
        totalEarlyLeaveMinutes: 0,
        totalOvertimeMinutes: 0,
        dailyRate: 2000.0 / 26,
        hourlyRate: (2000.0 / 26) / 8,
        grossBasePay: 2000.0,
        overtimePay: 0.0,
        absentDeduction: 0.0,
        partialDeduction: 0.0,
        lateDeduction: 0.0,
        earlyLeaveDeduction: 0.0,
        totalDeductions: 2500.0,
        netPay: -500.0, // NEGATIVE NET PAY
        month: 9,
        year: 2026,
        computedAt: DateTime(2026, 9, 30),
        qid: '12345678901',
        iban: 'QA55CBQA000000000000000000000',
      );

      final run = PayrollRun(
        id: 'run_neg_test',
        month: 9,
        year: 2026,
        branchIds: ['branch_main'],
        scopeKey: 'branch_main',
        runBy: 'admin',
        runAt: DateTime(2026, 9, 30),
        status: 'draft',
        summaries: [summary],
      );

      final result = PayrollWpsService.validateWpsReadiness(run);
      expect(result.isValid, isFalse);
      expect(result.errors.any((e) => e.contains('Negative net salary')), isTrue);
    });
  });

  group('Shift Schedule Validation Edge Cases', () {
    test('Validating shift with identical start and end time throws Exception', () {
      // 09:00 to 09:00 is a 0-hour / malformed shift
      expect(
        () => StaffService.validateShiftInputs(
          dayOfWeek: 1,
          startTime: '09:00',
          endTime: '09:00',
          isOff: false,
        ),
        throwsA(predicate((e) => e.toString().contains('identical'))),
      );
    });
  });
}
