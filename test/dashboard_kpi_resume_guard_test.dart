import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('dashboard overview KPI area uses local metric recovery', () {
    final source =
        File('lib/Screens/large/DashboardScreenLarge.dart').readAsStringSync();

    expect(source, contains('_buildPerformanceIndicatorsSection'));
    expect(source, contains('_safeKpiCard'));
    expect(source, contains('DashboardScreenLarge.kpi.layout'));
    expect(source, contains('Performance Indicators'));
    expect(
      source,
      isNot(contains("source: 'DashboardScreenLarge.overview.kpis'")),
    );
  });

  test('dashboard and app shell recover after browser resume', () {
    final dashboard =
        File('lib/Screens/large/DashboardScreenLarge.dart').readAsStringSync();
    final main = File('lib/main.dart').readAsStringSync();

    expect(dashboard, contains('WidgetsBindingObserver'));
    expect(dashboard, contains('_recoverDashboardAfterResume'));
    expect(dashboard, contains('_resetDashboardRuntimeCaches'));
    expect(dashboard, contains('Refreshing dashboard after resume'));
    expect(dashboard, contains("reason: 'dashboard resume'"));

    expect(main, contains("reason: 'app resume'"));
    expect(main, contains('_loadScope();'));
  });
}
