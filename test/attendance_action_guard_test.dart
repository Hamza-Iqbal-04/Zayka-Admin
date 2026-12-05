import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/attendance_action_guard.dart';

void main() {
  group('AttendanceActionGuard config validation', () {
    test('allows sane attendance settings', () {
      final result = AttendanceActionGuard.validateConfig(
        gracePeriodMinutes: 10,
        earlyArrivalMinutes: 15,
        overtimeTriggerMinutes: 10,
        autoAbsentAfterMinutes: 30,
        veryLateThresholdMinutes: 60,
        maxHoursPerDay: 16,
      );

      expect(result.allowed, isTrue);
      expect(result.message, isEmpty);
    });

    test('blocks unsafe ranges and dependent values', () {
      final result = AttendanceActionGuard.validateConfig(
        gracePeriodMinutes: 40,
        earlyArrivalMinutes: 15,
        overtimeTriggerMinutes: 10,
        autoAbsentAfterMinutes: 20,
        veryLateThresholdMinutes: 30,
        maxHoursPerDay: 100,
      );

      expect(result.allowed, isFalse);
      expect(result.reason, 'attendance_config_invalid');
      expect(result.message, contains('Maximum hours per day'));
      expect(result.message, contains('Very late threshold'));
      expect(result.message, contains('Auto-absent window'));
    });

    test('throwIfBlocked throws the friendly guard result', () {
      const result = AttendanceGuardResult.blocked(
        'Blocked for test',
        reason: 'blocked_test',
      );

      expect(result.throwIfBlocked, throwsA(result));
    });
  });
}
