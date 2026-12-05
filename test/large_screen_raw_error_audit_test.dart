import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('large-screen launch surfaces do not render raw snapshot errors', () {
    final roots = <String>[
      'lib/Screens/large',
      'lib/Screens/dashboard',
      'lib/Screens/analytics',
      'lib/Screens/orders',
      'lib/Screens/inventory',
      'lib/Screens/purchases',
      'lib/Screens/payroll',
      'lib/Screens/pos',
      'lib/Screens/promotions',
      'lib/Screens/management',
      'lib/Screens/settings',
    ];

    final rawPatterns = <RegExp>[
      RegExp(r'\$\{snapshot\.error\}'),
      RegExp(r'\$\{snap\.error\}'),
      RegExp(r'snapshot\.error\.toString\(\)'),
      RegExp(r'Error:\s*\$\{snapshot\.error\}'),
      RegExp(r'Error:\s*\$\{snap\.error\}'),
    ];

    final offenders = <String>[];
    for (final root in roots) {
      final directory = Directory(root);
      if (!directory.existsSync()) continue;
      for (final file in directory
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'))) {
        final lines = const Utf8Decoder(allowMalformed: true)
            .convert(file.readAsBytesSync())
            .split(RegExp(r'\r?\n'));
        var inDebugPrint = false;
        for (var index = 0; index < lines.length; index++) {
          final line = lines[index];
          if (line.contains('debugPrint(')) {
            inDebugPrint = true;
          }
          if (inDebugPrint) {
            if (line.contains(');')) inDebugPrint = false;
            continue;
          }
          if (rawPatterns.any((pattern) => pattern.hasMatch(line))) {
            offenders.add('${file.path}:${index + 1}: ${line.trim()}');
          }
        }
      }
    }

    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('dashboard and stock overview keep local stability guardrails', () {
    final dashboard =
        File('lib/Screens/large/DashboardScreenLarge.dart').readAsStringSync();
    final inventory =
        File('lib/Screens/inventory/InventoryDashboardScreen.dart')
            .readAsStringSync();

    expect(dashboard, contains('LargeScreenSafeSection'));
    expect(dashboard, contains('_buildSafeDashboardSection'));
    expect(dashboard, contains('_safeDashboardValue'));
    expect(dashboard, contains('_safeKpiCard'));
    expect(dashboard, contains('_selectDashboardTabSafely'));
    expect(dashboard, contains('SafeFirestoreValue.timestamp'));
    expect(dashboard, contains('SafeFirestoreValue.number'));

    expect(inventory, contains('_safeStockSection'));
    expect(inventory, contains('LargeScreenSafeSection'));
    expect(inventory, contains('SafeFirestoreValue.timestamp'));
    expect(inventory, contains('malformedMovementCount'));
  });
}
