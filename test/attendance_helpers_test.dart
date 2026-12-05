import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/attendance/helpers/attendance_helpers.dart';

void main() {
  group('attendance_helpers branch scoping', () {
    test('sameBranchScope handles equal lists in different orders and duplicates', () {
      expect(sameBranchScope(['b2', 'b1', 'b2'], ['b1', 'b2']), isTrue);
      expect(sameBranchScope(['branch_a'], ['branch_a', 'branch_b']), isFalse);
      expect(sameBranchScope(null, null), isTrue);
      expect(sameBranchScope(['branch_a'], null), isFalse);
      expect(sameBranchScope(null, ['branch_a']), isFalse);
    });

    test('normalizeBranchIds cleans whitespace, deduplicates, and sorts', () {
      final input = ['  branch2 ', '', 'branch1', 'branch2', '   '];
      final output = normalizeBranchIds(input);
      expect(output, equals(['branch1', 'branch2']));
    });

    test('normalizeSelectedBranchId trims and strips empty strings', () {
      expect(normalizeSelectedBranchId('   '), isNull);
      expect(normalizeSelectedBranchId(''), isNull);
      expect(normalizeSelectedBranchId(null), isNull);
      expect(normalizeSelectedBranchId(' branch1 '), equals('branch1'));
    });
  });

  group('attendance_helpers working days calculation', () {
    test('excludes default weekend days (Friday and Saturday)', () {
      // 2026-09-06 is Sunday, 2026-09-12 is Saturday (7 days: Sun, Mon, Tue, Wed, Thu, Fri, Sat)
      // Fri (11) and Sat (12) are weekends -> 5 working days
      final start = DateTime(2026, 9, 6);
      final end = DateTime(2026, 9, 12);
      final days = calculateWorkingDays(start, end);
      expect(days, equals(5));
    });

    test('handles custom weekend days', () {
      // Sunday only weekend
      final start = DateTime(2026, 9, 6); // Sunday
      final end = DateTime(2026, 9, 12); // Saturday
      final days = calculateWorkingDays(
        start,
        end,
        weekendDays: [DateTime.sunday],
      );
      expect(days, equals(6));
    });

    test('returns 0 when single day falls on weekend', () {
      final friday = DateTime(2026, 9, 11);
      final days = calculateWorkingDays(friday, friday);
      expect(days, equals(0));
    });

    test('returns 1 when single day falls on working day', () {
      final monday = DateTime(2026, 9, 7);
      final days = calculateWorkingDays(monday, monday);
      expect(days, equals(1));
    });
  });

  group('attendance_helpers duration and shift calculations', () {
    test('calculates normal day shift hours accurately', () {
      final inTime = DateTime(2026, 9, 6, 9, 0);
      final outTime = DateTime(2026, 9, 6, 17, 30);
      final hours = calculateAttendanceHours(
        storedHours: null,
        clockIn: inTime,
        clockOut: outTime,
      );
      expect(hours, equals(8.5));
    });

    test('calculates overnight shift hours across midnight', () {
      final inTime = DateTime(2026, 9, 6, 22, 0);
      final outTime = DateTime(2026, 9, 7, 6, 0);
      final hours = calculateAttendanceHours(
        storedHours: null,
        clockIn: inTime,
        clockOut: outTime,
      );
      expect(hours, equals(8.0));
    });

    test('prioritizes storedHours if present and positive', () {
      final inTime = DateTime(2026, 9, 6, 8, 0);
      final outTime = DateTime(2026, 9, 6, 18, 0);
      final hours = calculateAttendanceHours(
        storedHours: 7.5,
        clockIn: inTime,
        clockOut: outTime,
      );
      expect(hours, equals(7.5));
    });

    test('formatAttendanceHours formats hours and minutes nicely', () {
      expect(formatAttendanceHours(8.5), equals('8h 30m'));
      expect(formatAttendanceHours(0), equals('—'));
    });
  });

  group('attendance_helpers formatting', () {
    test('formats time in 12-hour AM/PM format', () {
      final dtAm = DateTime(2026, 9, 6, 9, 5);
      final dtPm = DateTime(2026, 9, 6, 17, 30);
      final dtNoon = DateTime(2026, 9, 6, 12, 0);
      final dtMidnight = DateTime(2026, 9, 6, 0, 15);

      expect(fmtAttendanceTime(dtAm), equals('9:05 AM'));
      expect(fmtAttendanceTime(dtPm), equals('5:30 PM'));
      expect(fmtAttendanceTime(dtNoon), equals('12:00 PM'));
      expect(fmtAttendanceTime(dtMidnight), equals('12:15 AM'));
    });

    test('formats date in DD/MM/YYYY format', () {
      final dt = DateTime(2026, 9, 6);
      expect(fmtAttendanceDate(dt), equals('06/09/2026'));
    });
  });

  group('attendance_helpers break analytics and helpers', () {
    test('extractAttendanceBreakMinutes reads totalBreakMinutes when present', () {
      final record = <String, dynamic>{
        'totalBreakMinutes': 45,
        'breaks': [
          {'durationMinutes': 30},
        ],
      };
      expect(extractAttendanceBreakMinutes(record), equals(45));
    });

    test('extractAttendanceBreakMinutes falls back to summing breaks array when totalBreakMinutes is null or 0', () {
      final record = <String, dynamic>{
        'breaks': [
          {'durationMinutes': 25, 'type': 'meal'},
          {'durationMinutes': 15, 'type': 'prayer'},
        ],
      };
      expect(extractAttendanceBreakMinutes(record), equals(40));
    });

    test('extractAttendanceBreakMinutes returns 0 on empty or legacy records without breaks', () {
      expect(extractAttendanceBreakMinutes({}), equals(0));
      expect(extractAttendanceBreakMinutes({'breaks': []}), equals(0));
      expect(extractAttendanceBreakMinutes({'totalBreakMinutes': 0}), equals(0));
    });

    test('formatBreakDuration formats minutes, hours, and zero nicely', () {
      expect(formatBreakDuration(0), equals('0m'));
      expect(formatBreakDuration(-5), equals('0m'));
      expect(formatBreakDuration(30), equals('30m'));
      expect(formatBreakDuration(60), equals('1h'));
      expect(formatBreakDuration(75), equals('1h 15m'));
      expect(formatBreakDuration(120), equals('2h'));
      expect(formatBreakDuration(150), equals('2h 30m'));
    });
  });
}
