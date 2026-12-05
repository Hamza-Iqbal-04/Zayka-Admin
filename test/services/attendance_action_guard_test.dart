import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/attendance_action_guard.dart';

void main() {
  group('AttendanceActionGuard comprehensive unit tests', () {
    test('validateConfig accepts standard configuration', () {
      final res = AttendanceActionGuard.validateConfig(
        gracePeriodMinutes: 10,
        earlyArrivalMinutes: 15,
        overtimeTriggerMinutes: 10,
        autoAbsentAfterMinutes: 30,
        veryLateThresholdMinutes: 60,
        maxHoursPerDay: 16,
      );
      expect(res.allowed, isTrue);
      expect(res.message, isEmpty);
      expect(res.reason, isNull);
    });

    test('validateConfig enforces grace period within [0, 240]', () {
      final negativeGrace = AttendanceActionGuard.validateConfig(
        gracePeriodMinutes: -5,
        earlyArrivalMinutes: 15,
        overtimeTriggerMinutes: 10,
        autoAbsentAfterMinutes: 30,
        veryLateThresholdMinutes: 60,
        maxHoursPerDay: 16,
      );
      expect(negativeGrace.allowed, isFalse);
      expect(negativeGrace.message, contains('Grace period'));

      final excessiveGrace = AttendanceActionGuard.validateConfig(
        gracePeriodMinutes: 245,
        earlyArrivalMinutes: 15,
        overtimeTriggerMinutes: 10,
        autoAbsentAfterMinutes: 300,
        veryLateThresholdMinutes: 350,
        maxHoursPerDay: 16,
      );
      expect(excessiveGrace.allowed, isFalse);
      expect(excessiveGrace.message, contains('Grace period'));
    });

    test('validateConfig rejects autoAbsentAfterMinutes <= gracePeriodMinutes', () {
      final res = AttendanceActionGuard.validateConfig(
        gracePeriodMinutes: 30,
        earlyArrivalMinutes: 15,
        overtimeTriggerMinutes: 10,
        autoAbsentAfterMinutes: 25,
        veryLateThresholdMinutes: 60,
        maxHoursPerDay: 16,
      );
      expect(res.allowed, isFalse);
      expect(res.message, contains('Auto-absent window'));
    });

    test('validateConfig rejects veryLateThresholdMinutes <= gracePeriodMinutes', () {
      final res = AttendanceActionGuard.validateConfig(
        gracePeriodMinutes: 20,
        earlyArrivalMinutes: 15,
        overtimeTriggerMinutes: 10,
        autoAbsentAfterMinutes: 40,
        veryLateThresholdMinutes: 15,
        maxHoursPerDay: 16,
      );
      expect(res.allowed, isFalse);
      expect(res.message, contains('Very late threshold'));
    });

    test('validateConfig rejects excessive maxHoursPerDay > 72', () {
      final res = AttendanceActionGuard.validateConfig(
        gracePeriodMinutes: 10,
        earlyArrivalMinutes: 15,
        overtimeTriggerMinutes: 10,
        autoAbsentAfterMinutes: 30,
        veryLateThresholdMinutes: 60,
        maxHoursPerDay: 80,
      );
      expect(res.allowed, isFalse);
      expect(res.message, contains('Maximum hours per day'));
    });

    test('cleanBranchId strips invalid characters and trims whitespace', () {
      expect(AttendanceActionGuard.cleanBranchId(' branch-123 '), equals('branch-123'));
      expect(AttendanceActionGuard.cleanBranchId(''), equals(''));
      expect(AttendanceActionGuard.cleanBranchId('branch/456'), equals('branch_456'));
    });

    test('AttendanceGuardResult throwIfBlocked behaves properly', () {
      const allowedResult = AttendanceGuardResult.allowed();
      expect(() => allowedResult.throwIfBlocked(), returnsNormally);

      const blockedResult = AttendanceGuardResult.blocked(
        'Payroll is locked for branch',
        reason: 'payroll_locked',
      );
      expect(
        () => blockedResult.throwIfBlocked(),
        throwsA(isA<AttendanceGuardResult>()),
      );
    });
  });
}
