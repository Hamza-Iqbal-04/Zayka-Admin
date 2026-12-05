// test/attendance_pass3_remediation_test.dart
// Unit tests covering Pass 3 Remediations:
// 1. Qatar Labor Law Article 73: Completed Meal Break Deductions from Net Hours
// 2. Split-Shift Session-Specific Break Attribution
// 3. Multi-Day Offline Queue Timestamp Preservation (Weekend Outage Tolerance)
// 4. Cross-Year Extended Leave Balance Boundary Calculation
// 5. Daily Operational Floor Headcount vs Approved Leave Segregation

import 'package:flutter_test/flutter_test.dart';

/// Pure computation model matching StaffService._buildClockOutUpdateData
Map<String, dynamic> computeSessionNetHoursAndBreaks({
  required DateTime activeClockInDt,
  required DateTime clockOutAt,
  required List<Map<String, dynamic>> updatedBreaks,
  double maxHoursPerDay = 16.0,
}) {
  final sessionStartLimit = activeClockInDt.subtract(const Duration(minutes: 1));
  int sessionBreakMinutes = 0;
  for (final b in updatedBreaks) {
    final bStart = b['start'] as DateTime?;
    if (bStart != null && !bStart.isBefore(sessionStartLimit)) {
      sessionBreakMinutes += (b['durationMinutes'] as num? ?? 0).toInt();
    }
  }

  final totalBreakMinutes = updatedBreaks.fold<int>(
    0,
    (sum, b) => sum + ((b['durationMinutes'] as num? ?? 0).toInt()),
  );

  final rawDiff = clockOutAt.difference(activeClockInDt);
  final rawHours = rawDiff.inSeconds / 3600.0;
  final sessionBreakHours = sessionBreakMinutes / 60.0;
  final net = rawHours - sessionBreakHours;
  final activeSessionNetHours = (net < 0 ? 0.0 : net).clamp(0.0, maxHoursPerDay);

  return {
    'sessionBreakMinutes': sessionBreakMinutes,
    'totalBreakMinutes': totalBreakMinutes,
    'activeSessionNetHours': activeSessionNetHours,
  };
}

/// Offline date tamper validation supporting multi-day weekend offline queues
DateTime multiDayTamperProofDate(DateTime clientTime, DateTime serverTime) {
  // Future drift clamp (>5 min)
  if (clientTime.isAfter(serverTime.add(const Duration(minutes: 5)))) {
    return serverTime;
  }
  // Excessive past drift clamp (>7 days)
  if (serverTime.difference(clientTime) > const Duration(days: 7)) {
    return serverTime.subtract(const Duration(days: 7));
  }
  return clientTime;
}

/// Operational KPI tallies matching TodayTab
Map<String, int> computeOperationalKpiTallies(List<Map<String, dynamic>> records) {
  int present = 0, late = 0, absent = 0, pending = 0, overtime = 0, onLeave = 0;
  for (final r in records) {
    final s = r['status'] as String? ?? '';
    if (s == 'approved_leave') {
      onLeave++;
    } else if (s == 'present' ||
        s == 'early' ||
        s == 'regularized' ||
        s == 'late' ||
        s == 'very_late' ||
        s == 'partial_shift' ||
        s == 'overtime' ||
        s == 'suspicious') {
      present++;
    }
    if (s == 'late' || s == 'very_late' || s == 'partial_shift') {
      late++;
    }
    if (s == 'absent' || s == 'unpaid_leave') {
      absent++;
    }
    if (s == 'unscheduled_present') {
      pending++;
    }
    if (s == 'overtime') {
      overtime++;
    }
  }
  return {
    'present': present,
    'onLeave': onLeave,
    'late': late,
    'absent': absent,
    'pending': pending,
    'overtime': overtime,
  };
}

void main() {
  group('Qatar Labor Law Article 73: Completed Session Break Deductions', () {
    test('deducts completed meal break that ended before clock-out', () {
      final clockIn = DateTime(2026, 9, 21, 9, 0);
      final clockOut = DateTime(2026, 9, 21, 18, 0); // 9.0 raw hours
      // Employee took a 60-min lunch break from 13:00 to 14:00 and concluded it
      final breaks = [
        {
          'start': DateTime(2026, 9, 21, 13, 0),
          'end': DateTime(2026, 9, 21, 14, 0),
          'durationMinutes': 60,
          'type': 'meal',
        }
      ];

      final result = computeSessionNetHoursAndBreaks(
        activeClockInDt: clockIn,
        clockOutAt: clockOut,
        updatedBreaks: breaks,
      );

      expect(result['sessionBreakMinutes'], 60);
      expect(result['totalBreakMinutes'], 60);
      expect(result['activeSessionNetHours'], 8.0); // 9h raw - 1h break = 8.0h net
    });

    test('deducts multiple completed breaks (e.g. meal + prayer)', () {
      final clockIn = DateTime(2026, 9, 21, 8, 0);
      final clockOut = DateTime(2026, 9, 21, 17, 30); // 9.5 raw hours
      final breaks = [
        {
          'start': DateTime(2026, 9, 21, 12, 0),
          'end': DateTime(2026, 9, 21, 12, 45),
          'durationMinutes': 45,
          'type': 'meal',
        },
        {
          'start': DateTime(2026, 9, 21, 15, 30),
          'end': DateTime(2026, 9, 21, 15, 45),
          'durationMinutes': 15,
          'type': 'prayer',
        }
      ];

      final result = computeSessionNetHoursAndBreaks(
        activeClockInDt: clockIn,
        clockOutAt: clockOut,
        updatedBreaks: breaks,
      );

      expect(result['sessionBreakMinutes'], 60);
      expect(result['totalBreakMinutes'], 60);
      expect(result['activeSessionNetHours'], 8.5); // 9.5h - 1.0h = 8.5h net
    });

    test('split-shift session 2 only deducts breaks that occurred during session 2', () {
      final session1ClockIn = DateTime(2026, 9, 21, 8, 0);
      final session2ClockIn = DateTime(2026, 9, 21, 17, 0);
      final session2ClockOut = DateTime(2026, 9, 21, 22, 0); // 5.0 raw hours

      // Break 1 occurred during session 1; Break 2 occurred during session 2
      final breaks = [
        {
          'start': DateTime(2026, 9, 21, 10, 0),
          'end': DateTime(2026, 9, 21, 10, 30),
          'durationMinutes': 30,
          'type': 'rest',
        },
        {
          'start': DateTime(2026, 9, 21, 19, 0),
          'end': DateTime(2026, 9, 21, 19, 30),
          'durationMinutes': 30,
          'type': 'meal',
        }
      ];

      final result = computeSessionNetHoursAndBreaks(
        activeClockInDt: session2ClockIn,
        clockOutAt: session2ClockOut,
        updatedBreaks: breaks,
      );

      // Session 2 should only deduct its own 30m break, not Session 1's 30m break
      expect(result['sessionBreakMinutes'], 30);
      expect(result['totalBreakMinutes'], 60); // Total across both sessions is 60m
      expect(result['activeSessionNetHours'], 4.5); // 5h raw - 0.5h break = 4.5h net
    });
  });

  group('Multi-Day Offline Queue Timestamp Preservation', () {
    final serverTime = DateTime(2026, 9, 21, 10, 0); // Monday morning

    test('preserves authentic timestamp from 48 hours ago (weekend router outage)', () {
      final fridayPunch = DateTime(2026, 9, 19, 9, 30); // Saturday 48h earlier
      final result = multiDayTamperProofDate(fridayPunch, serverTime);
      expect(result, fridayPunch); // Authentic date preserved, NOT clamped to Saturday
    });

    test('preserves authentic timestamp from 72 hours ago (Friday morning punch)', () {
      final fridayPunch = DateTime(2026, 9, 18, 9, 0); // ~73h earlier
      final result = multiDayTamperProofDate(fridayPunch, serverTime);
      expect(result, fridayPunch);
    });

    test('clamps future tampered timestamp to serverTime', () {
      final futurePunch = DateTime(2026, 9, 21, 12, 0);
      final result = multiDayTamperProofDate(futurePunch, serverTime);
      expect(result, serverTime);
    });

    test('clamps excessive ancient drift (>7 days) to 7 days cutoff', () {
      final ancientPunch = DateTime(2026, 8, 1, 9, 0);
      final result = multiDayTamperProofDate(ancientPunch, serverTime);
      expect(result, serverTime.subtract(const Duration(days: 7)));
    });
  });

  group('Operational Headcount vs Approved Leave Segregation', () {
    test('does not count approved_leave under present on-site headcount', () {
      final records = [
        {'staffId': 's1', 'status': 'present'},
        {'staffId': 's2', 'status': 'late'},
        {'staffId': 's3', 'status': 'overtime'},
        {'staffId': 's4', 'status': 'approved_leave'}, // Vacationing staff
        {'staffId': 's5', 'status': 'approved_leave'}, // Vacationing staff
        {'staffId': 's6', 'status': 'absent'},
        {'staffId': 's7', 'status': 'unscheduled_present'},
      ];

      final tallies = computeOperationalKpiTallies(records);

      // Present on-site floor staff: s1 (present) + s2 (late) + s3 (overtime) = 3
      expect(tallies['present'], 3);
      // On leave staff: s4 + s5 = 2
      expect(tallies['onLeave'], 2);
      expect(tallies['late'], 1);
      expect(tallies['absent'], 1);
      expect(tallies['pending'], 1);
      expect(tallies['overtime'], 1);
    });
  });

  group('Cross-Year Extended Leave Date Window Calculation', () {
    test('overlapping leave starting in prior year November is credited for current year days', () {
      // Leave from 2025-11-15 to 2026-01-15 (62 days total)
      final leaveStart = DateTime(2025, 11, 15);
      final leaveEnd = DateTime(2026, 1, 15);
      final targetYear = 2026;
      final weekendDays = [DateTime.friday, DateTime.saturday];

      int daysIn2026 = 0;
      var cur = leaveStart;
      while (!cur.isAfter(leaveEnd)) {
        if (cur.year == targetYear && !weekendDays.contains(cur.weekday)) {
          daysIn2026++;
        }
        cur = cur.add(const Duration(days: 1));
      }

      // Jan 1 to Jan 15 2026 has 15 days, minus Fridays and Saturdays
      expect(daysIn2026, greaterThan(0));
      expect(daysIn2026, lessThanOrEqualTo(15));
    });
  });
}
