import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/attendance_action_guard.dart';

void main() {
  group('AttendanceActionGuard Leave Data Validation', () {
    test('validateLeaveData allows valid leave request within branch scope', () {
      final data = {
        'staffId': 'staff_123',
        'startDate': '2026-09-10',
        'endDate': '2026-09-15',
        'branchIds': ['branch_1'],
        'status': 'pending',
      };

      final result = AttendanceActionGuard.validateLeaveData(
        data: data,
        actionLabel: 'approve leave',
        branchIds: ['branch_1'],
        allowedStatuses: {'pending'},
      );

      expect(result.allowed, isTrue);
      expect(result.message, isEmpty);
    });

    test('validateLeaveData blocks when endDate is before startDate', () {
      final data = {
        'staffId': 'staff_123',
        'startDate': '2026-09-15',
        'endDate': '2026-09-10', // inverted dates
        'branchIds': ['branch_1'],
        'status': 'pending',
      };

      final result = AttendanceActionGuard.validateLeaveData(
        data: data,
        actionLabel: 'approve leave',
        branchIds: ['branch_1'],
      );

      expect(result.allowed, isFalse);
      expect(result.reason, 'leave_request_malformed');
    });

    test('validateLeaveData blocks when staffId is missing', () {
      final data = {
        'staffId': '',
        'startDate': '2026-09-10',
        'endDate': '2026-09-15',
        'branchIds': ['branch_1'],
      };

      final result = AttendanceActionGuard.validateLeaveData(
        data: data,
        actionLabel: 'approve leave',
      );

      expect(result.allowed, isFalse);
      expect(result.reason, 'leave_request_malformed');
    });

    test('validateLeaveData blocks when request is from another branch', () {
      final data = {
        'staffId': 'staff_123',
        'startDate': '2026-09-10',
        'endDate': '2026-09-15',
        'branchIds': ['branch_foreign'],
        'status': 'pending',
      };

      final result = AttendanceActionGuard.validateLeaveData(
        data: data,
        actionLabel: 'approve leave',
        branchIds: ['branch_local'],
      );

      expect(result.allowed, isFalse);
      expect(result.reason, 'leave_branch_denied');
    });

    test('validateLeaveData blocks when status is not in allowedStatuses (stale action)', () {
      final data = {
        'staffId': 'staff_123',
        'startDate': '2026-09-10',
        'endDate': '2026-09-15',
        'branchIds': ['branch_1'],
        'status': 'approved',
      };

      final result = AttendanceActionGuard.validateLeaveData(
        data: data,
        actionLabel: 'approve leave',
        branchIds: ['branch_1'],
        allowedStatuses: {'pending'},
      );

      expect(result.allowed, isFalse);
      expect(result.reason, 'leave_stale_action');
    });

    test('validateLeaveData blocks empty payload', () {
      final result = AttendanceActionGuard.validateLeaveData(
        data: {},
        actionLabel: 'approve leave',
      );

      expect(result.allowed, isFalse);
      expect(result.reason, 'leave_request_malformed');
    });
  });

  group('AttendanceGuardResult throwIfBlocked', () {
    test('does not throw when allowed is true', () {
      const allowedResult = AttendanceGuardResult.allowed();
      expect(() => allowedResult.throwIfBlocked(), returnsNormally);
    });

    test('throws self when blocked', () {
      const blockedResult = AttendanceGuardResult.blocked(
        'Operation blocked by guard',
        reason: 'test_blocked',
      );
      expect(() => blockedResult.throwIfBlocked(), throwsA(blockedResult));
    });
  });
}
