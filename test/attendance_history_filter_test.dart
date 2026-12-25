import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/attendance/helpers/attendance_helpers.dart';
import 'package:mdd/services/staff/attendance_read_model.dart';

void main() {
  group('Attendance History Filter & Single-Day Tests', () {
    test('sameCalendarDay correctly matches dates regardless of time components', () {
      final morning = DateTime(2026, 9, 19, 8, 30);
      final evening = DateTime(2026, 9, 19, 22, 15);
      final nextDay = DateTime(2026, 9, 20, 8, 30);

      expect(sameCalendarDay(morning, evening), isTrue);
      expect(sameCalendarDay(morning, nextDay), isFalse);
      expect(sameCalendarDay(null, evening), isFalse);
    });

    test('Single-day date string comparison matches for current day', () {
      final now = DateTime(2026, 9, 19, 14, 20);
      final start = DateTime(now.year, now.month, now.day);
      final end = DateTime(now.year, now.month, now.day);

      String dateString(DateTime dt) =>
          '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

      final startStr = dateString(start);
      final endStr = dateString(end);

      expect(startStr, equals('2026-09-19'));
      expect(endStr, equals('2026-09-19'));
      expect(startStr == endStr, isTrue);
    });

    test('Multi-day date string comparison detects range', () {
      final start = DateTime(2026, 9, 12);
      final end = DateTime(2026, 9, 19);

      String dateString(DateTime dt) =>
          '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

      final startStr = dateString(start);
      final endStr = dateString(end);

      expect(startStr == endStr, isFalse);
    });

    test('sameBranchScope correctly handles ordering, duplicates, and empty lists', () {
      expect(sameBranchScope(['b1', 'b2'], ['b2', 'b1']), isTrue);
      expect(sameBranchScope(['b1', 'b1', 'b2'], ['b2', 'b1']), isTrue);
      expect(sameBranchScope(['b1'], ['b1', 'b2']), isFalse);
      expect(sameBranchScope([], []), isTrue);
      expect(sameBranchScope(null, null), isTrue);
      expect(sameBranchScope(null, []), isFalse);
    });

    test('ValueKey for HistoryTab changes whenever date range or branches change', () {
      final key1 = ValueKey(
        '${DateTime(2026, 9, 12).toIso8601String()}_${DateTime(2026, 9, 19).toIso8601String()}_b1,b2',
      );
      final keyToday = ValueKey(
        '${DateTime(2026, 9, 19).toIso8601String()}_${DateTime(2026, 9, 19).toIso8601String()}_b1,b2',
      );
      final keyBranchChanged = ValueKey(
        '${DateTime(2026, 9, 19).toIso8601String()}_${DateTime(2026, 9, 19).toIso8601String()}_b1',
      );

      expect(key1, isNot(equals(keyToday)));
      expect(keyToday, isNot(equals(keyBranchChanged)));
    });

    test('AttendanceRowModel.matchesBranches filters correctly', () {
      final record1 = {
        'date': '2026-09-19',
        'staffName': 'Alice',
        'branchIds': ['branch_1', 'branch_2'],
      };
      final record2 = {
        'date': '2026-09-19',
        'staffName': 'Bob',
        'branchIds': ['branch_2'],
      };
      final record3 = {
        'date': '2026-09-19',
        'staffName': 'Charlie',
        'branchIds': ['branch_3'],
      };

      expect(AttendanceRowModel.matchesBranches(record1, ['branch_1']), isTrue);
      expect(AttendanceRowModel.matchesBranches(record2, ['branch_1']), isFalse);
      expect(AttendanceRowModel.matchesBranches(record3, ['branch_1', 'branch_2']), isFalse);
      expect(AttendanceRowModel.matchesBranches(record3, []), isFalse); // fail-closed when not super admin
      expect(AttendanceRowModel.matchesBranches(record3, [], isSuperAdmin: true), isTrue); // SuperAdmin / all
    });
  });
}
