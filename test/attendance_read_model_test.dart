import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/attendance_read_model.dart';

void main() {
  group('AttendanceRowModel', () {
    test('parses attendance records tolerantly', () {
      final clockIn = DateTime(2026, 6, 11, 9, 15);
      final row = AttendanceRowModel.fromAttendanceRecord({
        'date': '2026-06-11',
        'staffId': 'staff@example.com',
        'staffName': 'Riya',
        'staffEmail': 'staff@example.com',
        'branchIds': ['branch-a', 25, ''],
        'clockIn': Timestamp.fromDate(clockIn),
        'clockOut': clockIn.add(const Duration(hours: 8)),
        'status': 'Very Late',
        'lateMinutes': '18',
        'earlyLeaveMinutes': 0.0,
        'overtimeMinutes': '12',
        'totalHoursWorked': '8.25',
        'payrollRunId': 'run-1',
        '_docId': 'attendance-1',
      });

      expect(row.date, '2026-06-11');
      expect(row.dayOfWeek, DateTime.thursday);
      expect(row.status, 'very_late');
      expect(row.lateMinutes, 18);
      expect(row.overtimeMinutes, 12);
      expect(row.totalHoursWorked, 8.25);
      expect(row.payrollLocked, isTrue);
      expect(row.branchIds, ['25', 'branch-a']);
      expect(row.malformed, isFalse);
    });

    test('normalizes unknown status to fallback', () {
      expect(
        AttendanceRowModel.normalizeStatus('strange status',
            fallback: 'present'),
        'present',
      );
    });

    test('matches branch scope safely', () {
      final record = {
        'branchIds': ['a', 'b'],
      };

      expect(AttendanceRowModel.matchesBranches(record, ['b']), isTrue);
      expect(AttendanceRowModel.matchesBranches(record, ['c']), isFalse);
      expect(AttendanceRowModel.matchesBranches(record, const []), isFalse);
      expect(AttendanceRowModel.matchesBranches(record, const [], isSuperAdmin: true), isTrue);
    });

    test('marks missing date or staff id as malformed', () {
      final row = AttendanceRowModel.fromAttendanceRecord({
        'staffName': 'No ID',
        'status': 'present',
      });

      expect(row.malformed, isTrue);
    });
  });
}
