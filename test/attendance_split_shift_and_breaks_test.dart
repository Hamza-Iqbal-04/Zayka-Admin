// test/attendance_split_shift_and_breaks_test.dart
// Unit tests for Split-Shift Multi-Sessions, Break Deductions (QLL Art. 73),
// Approved Leave Collision Guards, and Geofence Distance calculations.

import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';

double calculateDistanceMeters(
  double lat1,
  double lon1,
  double lat2,
  double lon2,
) {
  const earthRadius = 6371000.0; // meters
  final dLat = (lat2 - lat1) * (math.pi / 180.0);
  final dLon = (lon2 - lon1) * (math.pi / 180.0);
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1 * (math.pi / 180.0)) *
          math.cos(lat2 * (math.pi / 180.0)) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  return earthRadius * c;
}

double calculateNetWorkedHours({
  required double grossHours,
  required int totalBreakMinutes,
  double maxHoursPerDay = 16.0,
}) {
  final breakHours = totalBreakMinutes / 60.0;
  final net = (grossHours - breakHours).clamp(0.0, 72.0);
  return net > maxHoursPerDay ? maxHoursPerDay : net;
}

double aggregateSplitShiftHours(List<Map<String, dynamic>> sessions) {
  return sessions.fold<double>(
    0.0,
    (total, s) => total + ((s['totalHoursWorked'] as num?)?.toDouble() ?? 0.0),
  );
}

bool canClockInWithExistingStatus(String? status) {
  final s = status?.toLowerCase().trim() ?? '';
  if (s == 'approved_leave' || s == 'unpaid_leave') {
    return false;
  }
  return true;
}

DateTime tamperProofDate(DateTime clientTime, DateTime serverTime) {
  // Future drift clamp
  if (clientTime.isAfter(serverTime.add(const Duration(minutes: 5)))) {
    return serverTime;
  }
  // Excessive past drift clamp (>24h)
  if (serverTime.difference(clientTime) > const Duration(hours: 24)) {
    return serverTime.subtract(const Duration(hours: 24));
  }
  return clientTime;
}

void main() {
  group('Approved Leave Collision Guard', () {
    test('blocks clock-in when record is marked approved_leave', () {
      expect(canClockInWithExistingStatus('approved_leave'), isFalse);
    });

    test('blocks clock-in when record is marked unpaid_leave', () {
      expect(canClockInWithExistingStatus('unpaid_leave'), isFalse);
    });

    test('allows clock-in for normal unclocked or absent records', () {
      expect(canClockInWithExistingStatus('absent'), isTrue);
      expect(canClockInWithExistingStatus(''), isTrue);
      expect(canClockInWithExistingStatus(null), isTrue);
    });
  });

  group('Qatar Labor Law Article 73: Break Deductions', () {
    test('deducts 60 minute meal break from 8 hour shift', () {
      final net = calculateNetWorkedHours(
        grossHours: 8.0,
        totalBreakMinutes: 60,
      );
      expect(net, 7.0);
    });

    test('deducts multiple breaks (meal + prayer: 45m + 15m = 60m)', () {
      final net = calculateNetWorkedHours(
        grossHours: 9.0,
        totalBreakMinutes: 60,
      );
      expect(net, 8.0);
    });

    test('never produces negative hours even if break exceeds worked duration', () {
      final net = calculateNetWorkedHours(
        grossHours: 0.5,
        totalBreakMinutes: 60,
      );
      expect(net, 0.0);
    });

    test('caps at maxHoursPerDay if session is abnormally long', () {
      final net = calculateNetWorkedHours(
        grossHours: 20.0,
        totalBreakMinutes: 60,
        maxHoursPerDay: 16.0,
      );
      expect(net, 16.0);
    });
  });

  group('Split-Shift Multi-Session Reconciliation', () {
    test('accurately aggregates hours across Lunch and Dinner shifts', () {
      final sessions = [
        {
          'sessionIndex': 1,
          'totalHoursWorked': 3.5, // 11:30 - 15:00
          'status': 'present',
        },
        {
          'sessionIndex': 2,
          'totalHoursWorked': 4.5, // 18:30 - 23:00
          'status': 'present',
        },
      ];

      final totalDayHours = aggregateSplitShiftHours(sessions);
      expect(totalDayHours, 8.0);
    });

    test('supports three split sessions in a single hospitality day', () {
      final sessions = [
        {'sessionIndex': 1, 'totalHoursWorked': 2.0},
        {'sessionIndex': 2, 'totalHoursWorked': 3.0},
        {'sessionIndex': 3, 'totalHoursWorked': 3.5},
      ];

      final total = aggregateSplitShiftHours(sessions);
      expect(total, 8.5);
    });
  });

  group('Geofence Haversine Distance Calculation', () {
    test('calculates 0 meters for identical coordinates', () {
      final dist = calculateDistanceMeters(25.2854, 51.5310, 25.2854, 51.5310);
      expect(dist, 0.0);
    });

    test('detects staff member inside 100m geofence radius', () {
      // 25.2854, 51.5310 -> slightly shifted by ~30 meters
      final dist = calculateDistanceMeters(25.2854, 51.5310, 25.2856, 51.5312);
      expect(dist, lessThan(100.0));
    });

    test('detects staff member outside geofence (500m away)', () {
      // Shifted by ~0.005 degrees (~550m)
      final dist = calculateDistanceMeters(25.2854, 51.5310, 25.2900, 51.5310);
      expect(dist, greaterThan(400.0));
    });
  });

  group('Offline Anti-Tampering Timestamp Validation', () {
    final serverTime = DateTime(2026, 9, 21, 12, 0);

    test('allows legitimate offline timestamp within past 2 hours', () {
      final clientTime = DateTime(2026, 9, 21, 10, 30);
      final result = tamperProofDate(clientTime, serverTime);
      expect(result, clientTime);
    });

    test('clamps future tampered timestamp to serverTime', () {
      final futureClientTime = DateTime(2026, 9, 21, 13, 0);
      final result = tamperProofDate(futureClientTime, serverTime);
      expect(result, serverTime);
    });

    test('clamps excessive past drift (>24h) to 24h cutoff', () {
      final ancientClientTime = DateTime(2026, 9, 15, 12, 0);
      final result = tamperProofDate(ancientClientTime, serverTime);
      expect(result, serverTime.subtract(const Duration(hours: 24)));
    });
  });
}
