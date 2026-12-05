import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Staff Management Large - KPI Progress Calculation', () {
    test('dynamic effectiveBase handles zero and positive totals cleanly', () {
      int calculateEffectiveBase(int total, int active, int shifts) {
        return total > 0
            ? total
            : (active > 0 ? active : (shifts > 0 ? shifts : 1));
      }

      expect(calculateEffectiveBase(100, 10, 5), equals(100));
      expect(calculateEffectiveBase(0, 15, 5), equals(15));
      expect(calculateEffectiveBase(0, 0, 8), equals(8));
      expect(calculateEffectiveBase(0, 0, 0), equals(1)); // Prevents division by zero
    });
  });

  group('Staff Management Large - Shift Duration Calculation', () {
    String formatShiftDuration(int startHour, int startMinute, int endHour, int endMinute) {
      final startMins = startHour * 60 + startMinute;
      final endMins = endHour * 60 + endMinute;
      var diff = endMins - startMins;
      if (diff < 0) diff += 24 * 60;
      final hrs = diff ~/ 60;
      final mins = diff % 60;
      return diff > 0 ? (mins > 0 ? '${hrs}h ${mins}m' : '${hrs}h') : '—';
    }

    test('calculates daytime shift duration accurately', () {
      expect(formatShiftDuration(8, 0, 16, 0), equals('8h'));
      expect(formatShiftDuration(9, 30, 17, 45), equals('8h 15m'));
    });

    test('calculates overnight shift duration wrapping midnight accurately', () {
      // 10:00 PM (22:00) to 6:00 AM (06:00)
      expect(formatShiftDuration(22, 0, 6, 0), equals('8h'));
      // 11:30 PM (23:30) to 7:45 AM (07:45)
      expect(formatShiftDuration(23, 30, 7, 45), equals('8h 15m'));
    });

    test('returns dash when start equals end', () {
      expect(formatShiftDuration(8, 0, 8, 0), equals('—'));
    });
  });

  group('Staff Management Large - Shift Grouping Consistency', () {
    test('groups shifts by email regardless of mismatched staffId', () {
      final shifts = [
        {
          'id': 'shift_1',
          'staffId': 'doc_abc123',
          'staffEmail': 'chef.omar@zayka.qa',
          'staffName': 'Omar Chef',
          'branchIds': ['branch_doha'],
          'dayOfWeek': 1,
        },
        {
          'id': 'shift_2',
          'staffId': 'chef.omar@zayka.qa', // legacy id
          'staffEmail': 'chef.omar@zayka.qa',
          'staffName': 'Omar Chef',
          'branchIds': ['branch_al_rayyan'],
          'dayOfWeek': 2,
        },
        {
          'id': 'shift_3',
          'staffId': 'doc_xyz789',
          'staffEmail': '', // No email, fallback to staffId
          'staffName': 'Rider Ahmed',
          'branchIds': ['branch_doha'],
          'dayOfWeek': 1,
        },
      ];

      final Map<String, Map<int, Map<String, dynamic>>> grouped = {};
      final Map<String, String> staffNames = {};
      final Map<String, String> staffEmails = {};
      final Map<String, String> staffIds = {};
      final Map<String, Set<String>> staffBranches = {};

      for (final data in shifts) {
        final email = (data['staffEmail'] as String? ?? '').trim().toLowerCase();
        final rawStaffId = (data['staffId'] as String? ?? '').trim();
        final groupKey = email.isNotEmpty ? email : (rawStaffId.isNotEmpty ? rawStaffId : 'unknown');

        final day = data['dayOfWeek'] as int? ?? 1;
        final name = (data['staffName'] as String? ?? '').trim();

        if (name.isNotEmpty &&
            (staffNames[groupKey] == null ||
                staffNames[groupKey] == email ||
                staffNames[groupKey] == rawStaffId)) {
          staffNames[groupKey] = name;
        }

        if (email.isNotEmpty) {
          staffEmails[groupKey] = email;
        }
        if (rawStaffId.isNotEmpty && staffIds[groupKey] == null) {
          staffIds[groupKey] = rawStaffId;
        }

        staffBranches.putIfAbsent(groupKey, () => <String>{});
        final branches = (data['branchIds'] as List?)?.map((e) => e.toString()) ?? [];
        staffBranches[groupKey]!.addAll(branches);

        grouped.putIfAbsent(groupKey, () => {});
        grouped[groupKey]![day] = {...data};
      }

      // Omar should NOT be split into two separate rows
      expect(grouped.keys.length, equals(2));
      expect(grouped.containsKey('chef.omar@zayka.qa'), isTrue);
      expect(grouped.containsKey('doc_xyz789'), isTrue);

      // Omar's days 1 and 2 are in the same row
      expect(grouped['chef.omar@zayka.qa']!.keys.toList(), containsAll([1, 2]));

      // Omar's branches are aggregated
      expect(staffBranches['chef.omar@zayka.qa']!.toList(), containsAll(['branch_doha', 'branch_al_rayyan']));
    });
  });

  group('Staff Management Large - Attendance Regularize Date and Overnight Logic', () {
    test('derives baseDate from date string when clockIn is null', () {
      final rec = {
        'date': '2026-09-15',
        'status': 'absent',
        'clockIn': null,
      };

      DateTime deriveBaseDate(Map<String, dynamic> r, DateTime nowFallback) {
        final dateStr = r['date'] as String?;
        if (dateStr != null && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dateStr)) {
          final parts = dateStr.split('-');
          return DateTime(int.parse(parts[0]), int.parse(parts[1]), int.parse(parts[2]));
        }
        return nowFallback;
      }

      final now = DateTime(2026, 10, 4);
      final derived = deriveBaseDate(rec, now);
      expect(derived.year, equals(2026));
      expect(derived.month, equals(9));
      expect(derived.day, equals(15));
    });

    test('adds 1 day to clockOut when shift ends after midnight', () {
      final baseDate = DateTime(2026, 9, 15);
      final newClockInHour = 22;
      final newClockInMinute = 0;
      final newClockOutHour = 6;
      final newClockOutMinute = 0;

      var newCi = DateTime(baseDate.year, baseDate.month, baseDate.day, newClockInHour, newClockInMinute);
      var newCo = DateTime(baseDate.year, baseDate.month, baseDate.day, newClockOutHour, newClockOutMinute);

      if (newCo.isBefore(newCi)) {
        newCo = newCo.add(const Duration(days: 1));
      }

      expect(newCo.isAfter(newCi), isTrue);
      expect(newCo.day, equals(16));
      expect(newCo.difference(newCi).inHours, equals(8));
    });
  });
}
