import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/attendance/tabs/config_tab.dart';
import 'package:mdd/services/staff/attendance_config_service.dart';

void main() {
  group('AttendanceConfigService Defaults & State', () {
    test('initializes with production default thresholds', () {
      final service = AttendanceConfigService();

      expect(service.gracePeriodMinutes, equals(10));
      expect(service.earlyArrivalMinutes, equals(15));
      expect(service.overtimeTriggerMinutes, equals(10));
      expect(service.autoAbsentAfterMinutes, equals(30));
      expect(service.veryLateThresholdMinutes, equals(60));
      expect(service.maxHoursPerDay, equals(16));
      expect(service.allowUnscheduled, isTrue);
      expect(service.isLoaded, isFalse);
    });

    test('updateConfig validates sane values and rejects inverted thresholds', () async {
      final service = AttendanceConfigService();

      // Grace period (35 min) > Auto absent (30 min) is invalid
      expect(
        () => service.updateConfig(
          gracePeriodMinutes: 35,
          autoAbsentAfterMinutes: 30,
        ),
        throwsA(anything),
      );

      // Very late threshold (200 min) > Max 180 is invalid
      expect(
        () => service.updateConfig(
          veryLateThresholdMinutes: 200,
        ),
        throwsA(anything),
      );
    });

    testWidgets('SliderRow renders without throwing when value is below min', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SliderRow(
              label: 'Auto-Absent After',
              value: 0,
              min: 15,
              max: 120,
              unit: 'min',
              icon: Icons.person_off_rounded,
              color: Colors.red,
              hint: 'Hint text',
              onChanged: (_) {},
            ),
          ),
        ),
      );

      expect(find.text('Auto-Absent After'), findsOneWidget);
      expect(find.text('0 min'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
    });

    testWidgets('SliderRow renders without throwing when value exceeds max', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SliderRow(
              label: 'Auto-Absent After',
              value: 360,
              min: 15,
              max: 120,
              unit: 'min',
              icon: Icons.person_off_rounded,
              color: Colors.red,
              hint: 'Hint text',
              onChanged: (_) {},
            ),
          ),
        ),
      );

      expect(find.text('Auto-Absent After'), findsOneWidget);
      expect(find.text('360 min'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
    });
  });
}
