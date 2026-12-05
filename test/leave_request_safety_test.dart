import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/attendance_action_guard.dart';
import 'package:mdd/services/staff/leave_management_service.dart';

void main() {
  group('LeaveRequest safe parsing', () {
    test('parses valid leave request maps tolerantly', () {
      final request = LeaveRequest.tryFromMap(
        id: 'leave-1',
        data: {
          'staffId': 'staff_1',
          'staffName': 'Sara',
          'staffEmail': 'sara@example.com',
          'branchIds': ['b2', 'b1', 'b1', ''],
          'startDate': '2026-06-15',
          'endDate': DateTime(2026, 6, 17),
          'leaveType': 'sick',
          'status': 'Approved',
          'totalDays': '3',
          'isPaid': false,
        },
      );

      expect(request, isNotNull);
      expect(request!.staffId, 'staff_1');
      expect(request.branchIds, ['b1', 'b2']);
      expect(request.leaveType, LeaveType.sick);
      expect(request.status, LeaveStatus.approved);
      expect(request.totalDays, 3);
      expect(request.isPaid, isFalse);
    });

    test('skips malformed identity and date rows', () {
      expect(
        LeaveRequest.tryFromMap(
          id: 'bad',
          data: {
            'staffName': 'No ID',
            'startDate': 'not-a-date',
            'endDate': '2026-06-17',
          },
        ),
        isNull,
      );

      expect(
        LeaveRequest.tryFromMap(
          id: 'bad-range',
          data: {
            'staffId': 'staff_1',
            'startDate': '2026-06-20',
            'endDate': '2026-06-17',
          },
        ),
        isNull,
      );
    });
  });

  group('AttendanceActionGuard leave validation', () {
    test('allows pending leave in branch scope', () {
      final result = AttendanceActionGuard.validateLeaveData(
        data: {
          'staffId': 'staff_1',
          'branchIds': ['b1'],
          'startDate': '2026-06-15',
          'endDate': '2026-06-17',
          'status': 'pending',
        },
        actionLabel: 'approve leave',
        branchIds: const ['b1'],
        allowedStatuses: const {'pending'},
      );

      expect(result.allowed, isTrue);
    });

    test('blocks stale, malformed, and branch-denied leave actions', () {
      final stale = AttendanceActionGuard.validateLeaveData(
        data: {
          'staffId': 'staff_1',
          'branchIds': ['b1'],
          'startDate': '2026-06-15',
          'endDate': '2026-06-17',
          'status': 'approved',
        },
        actionLabel: 'approve leave',
        branchIds: const ['b1'],
        allowedStatuses: const {'pending'},
      );
      expect(stale.allowed, isFalse);
      expect(stale.reason, 'leave_stale_action');

      final denied = AttendanceActionGuard.validateLeaveData(
        data: {
          'staffId': 'staff_1',
          'branchIds': ['b2'],
          'startDate': '2026-06-15',
          'endDate': '2026-06-17',
          'status': 'pending',
        },
        actionLabel: 'approve leave',
        branchIds: const ['b1'],
        allowedStatuses: const {'pending'},
      );
      expect(denied.allowed, isFalse);
      expect(denied.reason, 'leave_branch_denied');

      final malformed = AttendanceActionGuard.validateLeaveData(
        data: {
          'staffId': '',
          'startDate': 'bad',
          'endDate': '2026-06-17',
        },
        actionLabel: 'approve leave',
      );
      expect(malformed.allowed, isFalse);
      expect(malformed.reason, 'leave_request_malformed');
    });
  });
}
