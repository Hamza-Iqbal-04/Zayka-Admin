import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mdd/Screens/pos/DeliveryOrdersPanel.dart';
import 'package:mdd/services/core/dashboard_theme_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('displayablePosTableLabel', () {
    test('returns null for takeaway, kiosk, pickup, and delivery orders', () {
      expect(
        displayablePosTableLabel({
          'Order_type': 'takeaway',
          'tableNumber': 'Takeaway',
        }),
        isNull,
      );
      expect(
        displayablePosTableLabel({
          'orderType': 'kiosk',
          'tableName': 'Kiosk',
        }),
        isNull,
      );
      expect(
        displayablePosTableLabel({
          'orderType': 'delivery',
          'tableId': 'T1',
        }),
        isNull,
      );
      expect(
        displayablePosTableLabel({
          'orderType': 'pickup',
          'tableName': 'Counter',
        }),
        isNull,
      );
    });

    test('returns null for placeholder non-table names even if type omitted', () {
      for (final placeholder in [
        'Takeaway',
        'Take Away',
        'Kiosk',
        'Delivery',
        'Pickup',
        'Counter',
        'Walk-in',
        'None',
        'N/A',
        'null',
        '',
      ]) {
        expect(
          displayablePosTableLabel({'tableNumber': placeholder}),
          isNull,
          reason: 'Placeholder "$placeholder" must not render as a table badge',
        );
      }
    });

    test('formats genuine dine-in table cleanly without T- prefix', () {
      expect(
        displayablePosTableLabel({
          'Order_type': 'dine_in',
          'tableNumber': '5',
        }),
        equals('Table 5'),
      );
      expect(
        displayablePosTableLabel({
          'orderType': 'dineIn',
          'tableName': 'Table 12',
        }),
        equals('Table 12'),
      );
    });
  });

  group('Main app red theme default and migration', () {
    test('defaultPrimary is Chowking brand red #C82313', () {
      expect(AppThemeColors.defaultPrimary, equals(const Color(0xFFC82313)));
    });

    test('migrates legacy saved default blue #8AB4F8 to brand red', () async {
      SharedPreferences.setMockInitialValues({
        'dashboard_primary_color': 0xFF8AB4F8,
      });
      final service = DashboardThemeService();
      await service.initialize();
      expect(service.primaryColor, equals(const Color(0xFFC82313)));
    });

    test('preserves deliberate non-default custom user theme color', () async {
      SharedPreferences.setMockInitialValues({
        'dashboard_primary_color': 0xFF16A34A,
      });
      final service = DashboardThemeService();
      await service.initialize();
      expect(service.primaryColor, equals(const Color(0xFF16A34A)));
    });
  });
}
