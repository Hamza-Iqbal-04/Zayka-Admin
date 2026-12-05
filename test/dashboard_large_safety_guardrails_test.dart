import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Dashboard Large keeps KPI and tab failure guardrails', () {
    final dashboard =
        File('lib/Screens/large/DashboardScreenLarge.dart').readAsStringSync();

    expect(dashboard, contains('_selectDashboardTabSafely'));
    expect(dashboard, contains('_selectVisibleDashboardTab'));
    expect(dashboard, contains('_safeDashboardValue'));
    expect(dashboard, contains('_safeKpiCard'));
    expect(dashboard, contains('fallbackBuilder'));
    expect(dashboard, contains('[DashboardKpiCard]'));
    expect(dashboard, contains('[DashboardAggregatorSummary]'));
  });
}
