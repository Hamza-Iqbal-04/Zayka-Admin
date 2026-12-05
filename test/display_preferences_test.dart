import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/core/dashboard_theme_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('DashboardThemeService display preferences', () {
    test('loads display scale defaults', () async {
      SharedPreferences.setMockInitialValues({});
      final service = DashboardThemeService();

      await service.initialize();

      expect(service.displayScaleMode, DisplayScaleMode.manual);
      expect(service.uiScale, 1.0);
      expect(service.textScale, 1.0);
    });

    test('clamps display scale values to launch-safe bounds', () async {
      SharedPreferences.setMockInitialValues({});
      final service = DashboardThemeService();
      await service.initialize();

      await service.setUiScale(4.0);
      await service.setTextScale(0.1);

      expect(service.uiScale, 2.0);
      expect(service.textScale, 0.5);
    });

    test('persists auto mode and manual display preferences', () async {
      SharedPreferences.setMockInitialValues({});
      final service = DashboardThemeService();
      await service.initialize();

      await service.setDisplayScaleMode(DisplayScaleMode.auto);
      await service.setUiScale(1.55);
      await service.setTextScale(1.35);

      final reloaded = DashboardThemeService();
      await reloaded.initialize();

      expect(reloaded.displayScaleMode, DisplayScaleMode.auto);
      expect(reloaded.uiScale, 1.55);
      expect(reloaded.textScale, 1.35);

      await reloaded.resetDisplayPreferences();

      expect(reloaded.displayScaleMode, DisplayScaleMode.manual);
      expect(reloaded.uiScale, 1.0);
      expect(reloaded.textScale, 1.0);
    });

    test('ignores non-finite scale values', () async {
      SharedPreferences.setMockInitialValues({});
      final service = DashboardThemeService();
      await service.initialize();

      await service.setUiScale(double.infinity);
      await service.setTextScale(double.nan);

      expect(service.uiScale, 1.0);
      expect(service.textScale, 1.0);
    });
  });
}
