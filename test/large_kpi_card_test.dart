import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/large_kpi_card.dart';
import 'package:mdd/Screens/attendance/tabs/today_tab.dart';
import 'package:mdd/Screens/attendance/tabs/history_tab.dart';

void main() {
  group('LargeKpiGrid Responsive & Selection Tests', () {
    testWidgets('LargeKpiGrid renders metrics and triggers onTap callback', (tester) async {
      bool tapped = false;

      final metrics = [
        LargeKpiMetric(
          label: 'Present',
          value: '12',
          trend: 'On duty',
          icon: Icons.check_circle,
          color: const Color(0xFF22C55E),
          progress: 0.8,
          isSelected: true,
          onTap: () {
            tapped = true;
          },
        ),
        const LargeKpiMetric(
          label: 'Late',
          value: '3',
          trend: 'Tardy',
          icon: Icons.timer_off,
          color: Color(0xFFF59E0B),
          progress: 0.2,
          isSelected: false,
        ),
      ];

      await tester.binding.setSurfaceSize(const Size(1200, 800));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LargeKpiGrid(
              metrics: metrics,
              cardBg: Colors.white,
              glassBorder: Colors.grey.shade300,
              premiumShadow: const [],
              appTextVariant: Colors.grey,
              appText: Colors.black,
            ),
          ),
        ),
      );

      expect(find.text('PRESENT'), findsOneWidget);
      expect(find.text('12'), findsOneWidget);
      expect(find.text('LATE'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);

      await tester.tap(find.text('PRESENT'));
      expect(tapped, isTrue);
    });

    testWidgets('TodayKpiRow renders unified LargeKpiGrid and dispatches filter selection', (tester) async {
      String? selectedFilter;

      await tester.binding.setSurfaceSize(const Size(1400, 900));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TodayKpiRow(
              present: 10,
              late: 2,
              absent: 1,
              pending: 3,
              overtime: 4,
              onLeave: 2,
              onBreak: 1,
              staleCount: 1,
              primaryColor: const Color(0xFFE23744),
              activeFilter: 'present',
              onFilterSelected: (filter) {
                selectedFilter = filter;
              },
            ),
          ),
        ),
      );

      expect(find.text('PRESENT'), findsOneWidget);
      expect(find.text('10'), findsOneWidget);
      expect(find.text('STALE OPEN'), findsOneWidget);
      expect(find.text('1'), findsNWidgets(3)); // absent 1, onBreak 1, staleCount 1
      expect(find.text('PENDING'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);

      // Tapping on Late card dispatches 'late'
      await tester.tap(find.text('LATE'));
      expect(selectedFilter, equals('late'));
    });

    testWidgets('HistoryKpiRow renders unified LargeKpiGrid and calculates totals', (tester) async {
      final mockRecords = [
        {
          'status': 'present',
          'totalHoursWorked': 8.0,
          'overtimeMinutes': 60,
          'breaks': [
            {'durationMinutes': 30}
          ],
        },
        {
          'status': 'late',
          'totalHoursWorked': 7.5,
          'overtimeMinutes': 0,
          'breaks': [
            {'durationMinutes': 15}
          ],
        },
      ];

      await tester.binding.setSurfaceSize(const Size(1400, 900));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HistoryKpiRow(
              records: mockRecords,
              primaryColor: const Color(0xFFE23744),
            ),
          ),
        ),
      );

      expect(find.text('RECORDS IN SCOPE'), findsOneWidget);
      expect(find.text('2'), findsNWidgets(1)); // 2 records
      expect(find.text('TOTAL HOURS WORKED'), findsOneWidget);
      expect(find.text('15.5 hrs'), findsOneWidget);
      expect(find.text('LATE OCCURRENCES'), findsOneWidget);
      expect(find.text('1'), findsNWidgets(1));
    });
  });
}
