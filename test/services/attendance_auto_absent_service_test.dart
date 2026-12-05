import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/attendance_auto_absent_service.dart';

void main() {
  group('AttendanceAutoAbsentService unit tests', () {
    test('initial state is clean and not monitoring', () {
      final service = AttendanceAutoAbsentService();
      expect(service.isMonitoring, isFalse);
      expect(service.currentBranchIds, isEmpty);
      expect(service.lastProcessedCycleAt, isNull);
    });

    test('startMonitoring normalizes and stores branch IDs', () {
      final service = AttendanceAutoAbsentService();
      service.startMonitoring(
        branchIds: [' branch_b ', 'branch_a', 'branch_b', ''],
      );

      expect(service.isMonitoring, isTrue);
      expect(service.currentBranchIds, equals(['branch_a', 'branch_b']));

      service.stopMonitoring();
      expect(service.isMonitoring, isFalse);
    });

    test('re-calling startMonitoring updates active branch set', () {
      final service = AttendanceAutoAbsentService();
      service.startMonitoring(branchIds: ['branch_1']);
      expect(service.currentBranchIds, equals(['branch_1']));

      service.startMonitoring(branchIds: ['branch_2', 'branch_3']);
      expect(service.currentBranchIds, equals(['branch_2', 'branch_3']));

      service.stopMonitoring();
    });

    test('stopMonitoring safely handles multiple calls', () {
      final service = AttendanceAutoAbsentService();
      expect(() {
        service.stopMonitoring();
        service.stopMonitoring();
      }, returnsNormally);
    });
  });
}
