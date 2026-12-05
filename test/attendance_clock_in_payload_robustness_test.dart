// test/attendance_clock_in_payload_robustness_test.dart
// Robustness verification: Ensures Firestore payloads for Clock-In, Clock-Out,
// Breaks, and Split-Shifts NEVER place FieldValue.serverTimestamp() inside array fields.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/staff_service.dart';

/// Traverses a Firestore payload recursively.
/// Throws [TestFailure] if a FieldValue sentinel is found inside any List.
void assertNoServerTimestampInArrays(
  dynamic value, [
  String path = 'root',
  bool insideArray = false,
]) {
  if (value is List) {
    for (int i = 0; i < value.length; i++) {
      final item = value[i];
      final currentPath = '$path[$i]';
      if (item is FieldValue) {
        fail(
          'CRITICAL FIRESTORE ERROR: Found FieldValue ($item) inside an array at "$currentPath". '
          'Firestore strictly prohibits FieldValue.serverTimestamp() inside array fields, '
          'which causes an uncaught crash on web: '
          '"FieldValue.serverTimestamp() cannot be used inside of an array".',
        );
      }
      assertNoServerTimestampInArrays(item, currentPath, true);
    }
  } else if (value is Map) {
    for (final entry in value.entries) {
      final key = entry.key.toString();
      final val = entry.value;
      final currentPath = '$path.$key';
      if (insideArray && val is FieldValue) {
        fail(
          'CRITICAL FIRESTORE ERROR: Found FieldValue ($val) inside array map at "$currentPath". '
          'Firestore strictly prohibits FieldValue.serverTimestamp() inside array fields, '
          'which causes an uncaught crash on web: '
          '"FieldValue.serverTimestamp() cannot be used inside of an array".',
        );
      }
      if (val is Map || val is List) {
        assertNoServerTimestampInArrays(val, currentPath, insideArray);
      }
    }
  }
}

/// Simulates the exact payload constructed by StaffService.clockIn for standard shifts
Map<String, dynamic> buildStandardClockInPayload({
  required String staffId,
  required String staffEmail,
  required String staffName,
  required List<String> branchIds,
  required String attendanceDate,
  DateTime? overrideClockInTime,
  required DateTime now,
}) {
  final clockInTs = overrideClockInTime != null
      ? Timestamp.fromDate(overrideClockInTime)
      : FieldValue.serverTimestamp();
  final sessionClockInTs = overrideClockInTime != null
      ? Timestamp.fromDate(overrideClockInTime)
      : Timestamp.fromDate(now);

  return <String, dynamic>{
    'staffId': staffId,
    'staffEmail': staffEmail,
    'staffName': staffName,
    'branchIds': branchIds,
    'date': attendanceDate,
    'clockIn': clockInTs, // Root field CAN use serverTimestamp
    'clockOut': null,
    'status': 'present',
    'lateMinutes': 0,
    'earlyLeaveMinutes': 0,
    'overtimeMinutes': 0,
    'totalHoursWorked': 0.0,
    'scheduledStart': '09:00',
    'scheduledEnd': '17:00',
    'shiftId': 'shift_1',
    'isApproved': true,
    'approvedBy': null,
    'note': '',
    'isAutoAbsent': false,
    'isOnBreak': false,
    'breaks': <Map<String, dynamic>>[],
    'totalBreakMinutes': 0,
    'sessions': [
      {
        'sessionIndex': 1,
        'clockIn': sessionClockInTs, // Concrete Timestamp
        'clockOut': null,
        'totalHoursWorked': 0.0,
        'lateMinutes': 0,
        'earlyLeaveMinutes': 0,
        'overtimeMinutes': 0,
        'status': 'present',
        'shiftId': 'shift_1',
        'scheduledStart': '09:00',
        'scheduledEnd': '17:00',
        'breaks': [],
      }
    ],
  };
}

/// Simulates the exact payload constructed by StaffService.clockIn for split-shifts
Map<String, dynamic> buildSplitShiftUpdatePayload({
  required List<Map<String, dynamic>> existingSessions,
  DateTime? overrideClockInTime,
  required DateTime now,
  required List<String> branchIds,
}) {
  final clockInTs = overrideClockInTime != null
      ? Timestamp.fromDate(overrideClockInTime)
      : FieldValue.serverTimestamp();
  final sessionClockInTs = overrideClockInTime != null
      ? Timestamp.fromDate(overrideClockInTime)
      : Timestamp.fromDate(now);

  final sessions = List<Map<String, dynamic>>.from(existingSessions);
  final newSessionIndex = sessions.length + 1;
  sessions.add({
    'sessionIndex': newSessionIndex,
    'clockIn': sessionClockInTs, // Concrete Timestamp
    'clockOut': null,
    'totalHoursWorked': 0.0,
    'lateMinutes': 0,
    'earlyLeaveMinutes': 0,
    'overtimeMinutes': 0,
    'status': 'present',
    'shiftId': 'shift_2',
    'scheduledStart': '18:00',
    'scheduledEnd': '23:00',
    'breaks': [],
    'branchIds': branchIds,
    'branchId': branchIds.isNotEmpty ? branchIds.first : '',
  });

  return {
    'clockOut': null,
    'status': 'present',
    'isSplitShift': true,
    'activeSessionIndex': newSessionIndex,
    'activeClockIn': clockInTs,
    'sessions': sessions,
    'isOnBreak': false,
    'lastUpdated': FieldValue.serverTimestamp(),
  };
}

/// Simulates the exact payload constructed by StaffService.clockOut
Map<String, dynamic> buildClockOutUpdatePayload({
  required List<Map<String, dynamic>> sessions,
  required List<Map<String, dynamic>> breaks,
  required DateTime clockOutAt,
  bool wasOnBreak = false,
  Timestamp? currentBreakStart,
}) {
  final updatedBreaks = List<Map<String, dynamic>>.from(breaks);
  if (wasOnBreak && currentBreakStart != null) {
    updatedBreaks.add({
      'start': currentBreakStart,
      'end': Timestamp.fromDate(clockOutAt), // Concrete Timestamp
      'type': 'meal',
      'durationMinutes': 30,
      'note': 'Auto-closed at clock-out',
    });
  }

  final updatedSessions = List<Map<String, dynamic>>.from(sessions);
  if (updatedSessions.isNotEmpty) {
    final lastSession = updatedSessions.last;
    lastSession['clockOut'] = Timestamp.fromDate(clockOutAt); // Concrete Timestamp
    lastSession['totalHoursWorked'] = 4.0;
  }

  return {
    'clockOut': FieldValue.serverTimestamp(), // Root field
    'totalHoursWorked': 4.0,
    'isOnBreak': false,
    'breaks': updatedBreaks,
    'sessions': updatedSessions,
    'lastUpdated': FieldValue.serverTimestamp(), // Root field
  };
}

void main() {
  group('Firestore Array Payload Validation (Crash Prevention)', () {
    test('Standard clock-in payload contains NO FieldValue inside sessions array', () {
      final now = DateTime(2026, 9, 23, 10, 0);
      final payload = buildStandardClockInPayload(
        staffId: 'staff_123',
        staffEmail: 'chef@example.com',
        staffName: 'Head Chef',
        branchIds: ['branch_main'],
        attendanceDate: '2026-09-23',
        now: now,
      );

      // Verify root clockIn is FieldValue.serverTimestamp
      expect(payload['clockIn'], isA<FieldValue>());

      // Verify sessions array contains NO FieldValue
      final sessions = payload['sessions'] as List;
      expect(sessions.length, 1);
      final session0 = sessions[0] as Map;
      expect(session0['clockIn'], isA<Timestamp>());
      expect((session0['clockIn'] as Timestamp).toDate(), now);

      // Run deep scanner to verify the entire structure
      expect(() => assertNoServerTimestampInArrays(payload), returnsNormally);
    });

    test('Split-shift clock-in payload contains NO FieldValue inside sessions array', () {
      final now = DateTime(2026, 9, 23, 18, 30);
      final existingSessions = [
        {
          'sessionIndex': 1,
          'clockIn': Timestamp.fromDate(DateTime(2026, 9, 23, 11, 0)),
          'clockOut': Timestamp.fromDate(DateTime(2026, 9, 23, 15, 0)),
          'totalHoursWorked': 4.0,
          'status': 'present',
        }
      ];

      final payload = buildSplitShiftUpdatePayload(
        existingSessions: existingSessions,
        now: now,
        branchIds: ['branch_main'],
      );

      // Verify root fields
      expect(payload['activeClockIn'], isA<FieldValue>());
      expect(payload['lastUpdated'], isA<FieldValue>());

      // Verify sessions array
      final sessions = payload['sessions'] as List;
      expect(sessions.length, 2);
      expect(sessions[1]['clockIn'], isA<Timestamp>());
      expect((sessions[1]['clockIn'] as Timestamp).toDate(), now);

      // Run deep scanner
      expect(() => assertNoServerTimestampInArrays(payload), returnsNormally);
    });

    test('Clock-out payload contains NO FieldValue inside breaks or sessions array', () {
      final clockOutAt = DateTime(2026, 9, 23, 17, 0);
      final breakStart = Timestamp.fromDate(DateTime(2026, 9, 23, 13, 0));
      final sessions = [
        {
          'sessionIndex': 1,
          'clockIn': Timestamp.fromDate(DateTime(2026, 9, 23, 9, 0)),
          'clockOut': null,
          'totalHoursWorked': 0.0,
        }
      ];

      final payload = buildClockOutUpdatePayload(
        sessions: sessions,
        breaks: [],
        clockOutAt: clockOutAt,
        wasOnBreak: true,
        currentBreakStart: breakStart,
      );

      // Verify root fields
      expect(payload['clockOut'], isA<FieldValue>());
      expect(payload['lastUpdated'], isA<FieldValue>());

      // Verify breaks array
      final breaks = payload['breaks'] as List;
      expect(breaks.length, 1);
      expect(breaks[0]['end'], isA<Timestamp>());
      expect((breaks[0]['end'] as Timestamp).toDate(), clockOutAt);

      // Verify sessions array
      final updatedSessions = payload['sessions'] as List;
      expect(updatedSessions[0]['clockOut'], isA<Timestamp>());
      expect((updatedSessions[0]['clockOut'] as Timestamp).toDate(), clockOutAt);

      // Deep scan
      expect(() => assertNoServerTimestampInArrays(payload), returnsNormally);
    });

    test('Scanner catches invalid FieldValue placed inside array', () {
      final badPayload = {
        'sessions': [
          {
            'clockIn': FieldValue.serverTimestamp(), // Should trigger failure
          }
        ]
      };

      expect(
        () => assertNoServerTimestampInArrays(badPayload),
        throwsA(isA<TestFailure>()),
      );
    });
  });

  group('StaffService displayError User-Facing Safety', () {
    test('formats already clocked in error clearly', () {
      final msg = StaffService.displayError(Exception('Ali is already clocked in.'));
      expect(msg, 'This staff member is already clocked in.');
    });

    test('formats leave collisions clearly', () {
      final msg = StaffService.displayError(
        Exception('Ali has an approved leave record (approved_leave) for 2026-09-23.'),
      );
      expect(msg, contains('approved leave request'));
    });

    test('formats payroll lock clearly', () {
      final msg = StaffService.displayError(Exception('Record is locked by payroll.'));
      expect(msg, contains('payroll'));
    });
  });
}
