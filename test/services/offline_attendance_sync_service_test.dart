import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/attendance_status.dart';
import 'package:mdd/services/staff/offline_attendance_queue.dart';
import 'package:mdd/services/staff/offline_attendance_sync_service.dart';

void main() {
  group('OfflineAttendanceSyncService & Queue unit tests', () {
    test('validateQueuedOperationShape accepts valid attendance actions', () {
      final clockInResult = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.clock_in',
        payload: {
          'attendanceDocId': 'attendance_staff1_2026-10-01',
          'staffId': 'staff1',
          'branchIds': ['branch1'],
        },
      );
      expect(clockInResult.allowed, isTrue);

      final clockOutResult = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.clock_out',
        payload: {
          'attendanceDocId': 'attendance_staff1_2026-10-01',
        },
      );
      expect(clockOutResult.allowed, isTrue);

      final startBreakResult = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.start_break',
        payload: {
          'attendanceDocId': 'attendance_staff1_2026-10-01',
        },
      );
      expect(startBreakResult.allowed, isTrue);

      final endBreakResult = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.end_break',
        payload: {
          'attendanceDocId': 'attendance_staff1_2026-10-01',
        },
      );
      expect(endBreakResult.allowed, isTrue);
    });

    test('validateQueuedOperationShape rejects privileged manager operations', () {
      for (final priv in OfflineAttendanceQueue.privilegedTypes) {
        final res = OfflineAttendanceSyncService.validateQueuedOperationShape(
          type: priv,
          payload: {
            'attendanceDocId': 'attendance_staff1_2026-10-01',
            'docId': 'attendance_staff1_2026-10-01',
          },
        );
        expect(res.allowed, isFalse, reason: 'Expected $priv to be blocked');
        expect(res.reason, equals('privileged_operation_denied'));
      }
    });

    test('validateQueuedOperationShape rejects payload missing docId', () {
      final res = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.clock_in',
        payload: {
          'staffId': 'staff1',
        },
      );
      expect(res.allowed, isFalse);
      expect(res.reason, equals('payload_invalid'));
      expect(res.message, contains('missing'));
    });

    test('normalizeBranchIds deduplicates, trims and sorts', () {
      final input = [' b3 ', 'b1', 'b2', 'b1', ''];
      final output = OfflineAttendanceQueue.normalizeBranchIds(input);
      expect(output, equals(['b1', 'b2', 'b3']));
    });

    test('AttendanceStatus enum covers all operational codes and bucket classification', () {
      expect(AttendanceStatus.fromCode('present').isPresentBucket, isTrue);
      expect(AttendanceStatus.fromCode('early').isPresentBucket, isTrue);
      expect(AttendanceStatus.fromCode('late').isLateArrival, isTrue);
      expect(AttendanceStatus.fromCode('very_late').isLateArrival, isTrue);
      expect(AttendanceStatus.fromCode('overtime').isOvertime, isTrue);
      expect(AttendanceStatus.fromCode('approved_leave').isLeave, isTrue);
      expect(AttendanceStatus.fromCode('unpaid_leave').isLeave, isTrue);
      expect(AttendanceStatus.fromCode('unscheduled_present').isPendingApproval, isTrue);
      expect(AttendanceStatus.fromCode('non_existent_code'), equals(AttendanceStatus.unknown));
      expect(AttendanceStatus.fromCode('cancelled_leave_review'), equals(AttendanceStatus.cancelledLeaveReview));
    });
  });
}
