import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/offline_attendance_queue.dart';
import 'package:mdd/services/staff/offline_attendance_sync_service.dart';

void main() {
  group('OfflineAttendanceSyncService replay validation', () {
    test('allows complete attendance clock-in payloads', () {
      final result = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.clock_in',
        payload: {
          'attendanceDocId': 'attendance_staff_1_2026-06-11',
          'staffId': 'staff_1',
          'branchIds': ['b1'],
        },
      );

      expect(result.allowed, isTrue);
    });

    test('blocks missing operation type and unknown operation', () {
      final missing = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: '',
        payload: const {},
      );
      expect(missing.allowed, isFalse);
      expect(missing.reason, 'payload_invalid');

      final unknown = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.magic',
        payload: const {},
      );
      expect(unknown.allowed, isFalse);
      expect(unknown.reason, 'unknown_operation');
    });

    test('blocks attendance payloads missing authoritative ids', () {
      final result = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.clock_out',
        payload: const {'notes': 'done'},
      );

      expect(result.allowed, isFalse);
      expect(result.reason, 'payload_invalid');
    });

    test('exposes terminal skipped states for diagnostics', () {
      expect(
        OfflineAttendanceQueue.skippedStatuses,
        containsAll({
          OfflineAttendanceQueue.skippedFeatureDisabled,
          OfflineAttendanceQueue.skippedPayrollLocked,
          OfflineAttendanceQueue.skippedBranchDenied,
          OfflineAttendanceQueue.skippedStaffInactive,
          OfflineAttendanceQueue.skippedPayloadInvalid,
          OfflineAttendanceQueue.skippedDuplicateOperation,
        }),
      );
    });
  });
}
