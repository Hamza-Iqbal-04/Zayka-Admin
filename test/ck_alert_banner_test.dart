// test/ck_alert_banner_test.dart
// Verification test for _CKAlertBanner in MainScreen:
// Verifies that the banner only contains a 'Dismiss' button and no 'View' or 'Open' button.

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CKAlertBanner Button Verification', () {
    test('MainScreen.dart contains only Dismiss button in _CKAlertBanner and no View button', () {
      final file = File('lib/Screens/core/MainScreen.dart');
      expect(file.existsSync(), isTrue);

      final content = file.readAsStringSync();

      // Find the _CKAlertBanner class definition
      final bannerIndex = content.indexOf('class _CKAlertBanner');
      expect(bannerIndex, isNonNegative);

      final nextClassIndex = content.indexOf('class _CKTransferPopupDialog', bannerIndex);
      expect(nextClassIndex, greaterThan(bannerIndex));

      final bannerCode = content.substring(bannerIndex, nextClassIndex);

      // Verify that 'Dismiss' button is present
      expect(bannerCode.contains("'Dismiss'"), isTrue);
      expect(bannerCode.contains("ckAlerts.dismissAlert(alert.id)"), isTrue);

      // Verify that 'View' and 'Open' buttons taking user to central kitchen are absent
      expect(bannerCode.contains("'View'"), isFalse);
      expect(bannerCode.contains("'Open'"), isFalse);
      expect(bannerCode.contains("onNavigateToCK"), isFalse);
    });
  });
}
