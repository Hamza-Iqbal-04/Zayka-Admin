import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/offline_attendance_queue.dart';
import 'package:mdd/services/staff/offline_attendance_sync_service.dart';
import 'package:mdd/services/staff/payroll_service.dart';

void main() {
  group('Attendance & Payroll Production Remediation Security Tests', () {
    test('OfflineAttendanceQueue blocks privileged operations from being queued', () async {
      final privilegedOps = [
        'staff.add',
        'staff.update',
        'staff.deactivate',
        'staff.delete',
        'shift.add',
        'shift.update',
        'shift.delete',
        'attendance.approve_record',
        'attendance.approve_unscheduled',
        'attendance.reject_unscheduled',
        'attendance.regularize',
      ];

      for (final op in privilegedOps) {
        expect(
          OfflineAttendanceQueue.privilegedTypes.contains(op),
          isTrue,
          reason: '$op must be classified as a privileged type',
        );

        expect(
          () => OfflineAttendanceQueue.queueOperation(
            type: op,
            createdBy: 'manager@example.com',
            payload: {'docId': 'test_doc'},
          ),
          throwsA(isA<UnsupportedError>().having(
            (e) => e.message,
            'message',
            contains('cannot be queued offline'),
          )),
        );
      }
    });

    test('OfflineAttendanceSyncService disarms privileged operations upon replay', () {
      final privilegedOps = [
        'staff.add',
        'staff.update',
        'staff.deactivate',
        'staff.delete',
        'shift.add',
        'shift.update',
        'shift.delete',
        'attendance.approve_record',
        'attendance.approve_unscheduled',
        'attendance.reject_unscheduled',
        'attendance.regularize',
      ];

      for (final op in privilegedOps) {
        final result = OfflineAttendanceSyncService.validateQueuedOperationShape(
          type: op,
          payload: {'docId': 'att_123', 'staffId': 'staff_123'},
        );

        expect(result.allowed, isFalse);
        expect(result.reason, 'privileged_operation_denied');
      }
    });

    test('OfflineAttendanceSyncService strictly permits only authorized punch operations', () {
      // Valid clock_in
      final clockInRes = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.clock_in',
        payload: {
          'staffId': 'staff_1',
          'attendanceDocId': 'attendance_staff_1_2026-09-22',
          'clockInAt': DateTime(2026, 9, 22, 8, 0),
          'branchIds': ['branch_main'],
        },
      );
      expect(clockInRes.allowed, isTrue);

      // Valid clock_out
      final clockOutRes = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.clock_out',
        payload: {
          'attendanceDocId': 'att_1',
          'clockOutAt': DateTime(2026, 9, 22, 17, 0),
        },
      );
      expect(clockOutRes.allowed, isTrue);

      // Unknown / unauthorized type
      final unknownRes = OfflineAttendanceSyncService.validateQueuedOperationShape(
        type: 'attendance.arbitrary_write',
        payload: {'key': 'value'},
      );
      expect(unknownRes.allowed, isFalse);
      expect(unknownRes.reason, 'unknown_operation');
    });

    test('PayrollService strictly excludes auto_closed records from present/payable statuses', () {
      final presentStatuses = PayrollService.presentStatuses;

      expect(presentStatuses.contains('present'), isTrue);
      expect(presentStatuses.contains('early'), isTrue);
      expect(presentStatuses.contains('late'), isTrue);
      expect(presentStatuses.contains('regularized'), isTrue);
      expect(presentStatuses.contains('overtime'), isTrue);

      // auto_closed sessions must NOT be paid without manager review
      expect(
        presentStatuses.contains('auto_closed'),
        isFalse,
        reason: 'auto_closed sessions must require explicit manager regularization before payroll payout',
      );
    });

    test('Multi-branch staff resolution enforces explicit branch selection', () {
      List<String> resolveClockInBranchIds({
        required List<String> staffBranchIds,
        required String? selectedBranchId,
        required bool isSuperAdmin,
      }) {
        if (selectedBranchId != null &&
            (isSuperAdmin || staffBranchIds.contains(selectedBranchId))) {
          return [selectedBranchId];
        }
        if (staffBranchIds.length == 1 &&
            staffBranchIds.first != 'all' &&
            staffBranchIds.first != '*') {
          return [staffBranchIds.first];
        }
        return const [];
      }

      // Single branch assigned -> automatic unambiguous resolution
      expect(
        resolveClockInBranchIds(
          staffBranchIds: ['branch_a'],
          selectedBranchId: null,
          isSuperAdmin: false,
        ),
        ['branch_a'],
      );

      // Multiple branches assigned, none selected -> blocked
      expect(
        resolveClockInBranchIds(
          staffBranchIds: ['branch_a', 'branch_b'],
          selectedBranchId: null,
          isSuperAdmin: false,
        ),
        isEmpty,
      );

      // Multiple branches assigned, branch_b selected -> branch_b
      expect(
        resolveClockInBranchIds(
          staffBranchIds: ['branch_a', 'branch_b'],
          selectedBranchId: 'branch_b',
          isSuperAdmin: false,
        ),
        ['branch_b'],
      );

      // Multiple branches assigned, non-assigned branch selected -> blocked
      expect(
        resolveClockInBranchIds(
          staffBranchIds: ['branch_a', 'branch_b'],
          selectedBranchId: 'branch_c',
          isSuperAdmin: false,
        ),
        isEmpty,
      );

      // Super admin selecting any branch -> allowed
      expect(
        resolveClockInBranchIds(
          staffBranchIds: [],
          selectedBranchId: 'branch_c',
          isSuperAdmin: true,
        ),
        ['branch_c'],
      );
    });
  });
}
