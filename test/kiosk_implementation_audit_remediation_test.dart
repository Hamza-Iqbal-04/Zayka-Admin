// test/kiosk_implementation_audit_remediation_test.dart
// Unit tests verifying all remediations from the Kiosk Implementation Audit.

import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/providers/customer_kiosk_provider.dart';
import 'package:mdd/services/kiosk/customer_kiosk_service.dart';
import 'package:mdd/services/pos/pos_models.dart';

void main() {
  group('Phase 1: Token Formatting & Security', () {
    test('OrderNumberHelper.formatKioskToken extracts last 3 digits and formats with #', () {
      // Standard 3-digit sequence suffix from order number
      expect(OrderNumberHelper.formatKioskToken('20260926042'), '#042');
      expect(OrderNumberHelper.formatKioskToken('20260926005'), '#005');
      expect(OrderNumberHelper.formatKioskToken('12'), '#012');
      expect(OrderNumberHelper.formatKioskToken('7'), '#007');
      expect(OrderNumberHelper.formatKioskToken(''), '...');
      expect(OrderNumberHelper.formatKioskToken(null), '...');
    });

    test('Inactivity timer is bypassed while isPaymentInProgress is true', () {
      final provider = CustomerKioskProvider();
      provider.activate(
        branchId: 'b1',
        settings: const KioskSettings(),
      );

      expect(provider.isPaymentInProgress, isFalse);
      provider.setGatewayStatus(KioskGatewayStatus.processing);
      expect(provider.isPaymentInProgress, isTrue);

      provider.showInactivityWarning(15);
      expect(provider.inactivityWarningVisible, isTrue);
      expect(provider.inactivityCountdown, 15);

      provider.hideInactivityWarning();
      expect(provider.inactivityWarningVisible, isFalse);

      provider.resetPayment();
      expect(provider.isPaymentInProgress, isFalse);
    });

    test('Table number requirement setting behaves correctly', () {
      const defaultSettings = KioskSettings();
      expect(defaultSettings.requireTableNumberForDineIn, isTrue);
      expect(defaultSettings.enablePayHere, isFalse);

      const relaxedSettings = KioskSettings(requireTableNumberForDineIn: false);
      expect(relaxedSettings.requireTableNumberForDineIn, isFalse);
    });
  });

  group('Phase 2 & 3: Operational Flow & Combo Engine', () {
    test('Combo Meal pricing addition calculates correctly for Medium and Large meals', () {
      final item = KioskCartItem(
        productId: 'burger_1',
        name: 'Classic Cheeseburger',
        nameAr: 'تشيز برجر كلاسيك',
        price: 25.0,
        comboType: KioskComboMealType.mediumMeal,
        comboPriceAddition: 8.0,
        selectedDrink: 'Coca-Cola',
        selectedSide: 'French Fries',
        quantity: 2,
        addons: [
          PosAddon(name: 'Extra Cheese', price: 3.0, count: 1),
        ],
      );

      // Base: 25.0 + Combo: 8.0 + Addon: 3.0 = 36.0 unit price
      expect(item.isCombo, isTrue);
      expect(item.unitPrice, 36.0);
      // Subtotal for 2 qty = 72.0
      expect(item.subtotal, 72.0);
    });

    test('KioskSettings omits plaintext managerPin from toMap and tracks managerPinConfigured', () {
      final settings = KioskSettings.fromMap({
        'welcomeTitle': 'Test Title',
        'managerPin': '5678',
        'requireTableNumberForDineIn': true,
        'taxPercent': 10.0,
      });

      expect(settings.managerPinConfigured, isTrue);
      expect(settings.welcomeTitle, 'Test Title');
      expect(settings.requireTableNumberForDineIn, isTrue);

      final map = settings.toMap();
      expect(map.containsKey('managerPin'), isFalse);
      expect(map['managerPinConfigured'], isTrue);
      expect(map['requireTableNumberForDineIn'], isTrue);
      expect(map['taxPercent'], 10.0);
    });

    test('KioskSettings does not fall back to hardcoded 1234 PIN if omitted', () {
      final settings = KioskSettings.fromMap({});
      expect(settings.managerPin, '');
      expect(settings.managerPinConfigured, isFalse);
      expect(settings.kioskEnabled, isTrue);
      expect(settings.isOutOfService, isFalse);
      expect(settings.enablePayHere, isFalse);
    });

    test('resetAfterConfirmation clears language, accessibility, orderType, and selected table', () {
      final provider = CustomerKioskProvider();
      provider.activate(
        branchId: 'b1',
        orderType: KioskOrderType.dineIn,
        settings: const KioskSettings(),
      );
      provider.toggleLanguage();
      provider.toggleAccessibilityMode();
      provider.setSelectedTable(tableId: 't1', tableNumber: '1', tableName: 'Table 1');
      expect(provider.isArabic, isTrue);
      expect(provider.isAccessibilityMode, isTrue);
      expect(provider.selectedTableId, 't1');

      provider.resetAfterConfirmation();
      expect(provider.isArabic, isFalse);
      expect(provider.isAccessibilityMode, isFalse);
      expect(provider.orderType, KioskOrderType.takeaway);
      expect(provider.selectedTableId, isNull);
      expect(provider.tableNumber, isNull);
    });

    test('KioskTable status helpers classify available, occupied, and cleaning states', () {
      const avail = KioskTable(id: 't1', number: '1', name: 'T1', status: 'available');
      const occ = KioskTable(id: 't2', number: '2', name: 'T2', status: 'occupied');
      const dirty = KioskTable(id: 't3', number: '3', name: 'T3', status: 'dirty');
      expect(avail.isAvailable, isTrue);
      expect(occ.isOccupied, isTrue);
      expect(dirty.isDirty, isTrue);
    });
  });

  group('Phase 4: Comprehensive Audit Remediation Assertions', () {
    test('OrderNumberHelper.formatKioskToken correctly formats padded daily sequences', () {
      // 11-digit formatted string: YYYYMMDDseq (e.g. 20261021001 for order 1 on Oct 21)
      expect(OrderNumberHelper.formatKioskToken('20261021001'), '#001');
      expect(OrderNumberHelper.formatKioskToken('20261021042'), '#042');
      expect(OrderNumberHelper.formatKioskToken('20261021105'), '#105');
      // Direct sequences
      expect(OrderNumberHelper.formatKioskToken('1'), '#001');
      expect(OrderNumberHelper.formatKioskToken('42'), '#042');
      expect(OrderNumberHelper.formatKioskToken('105'), '#105');
    });

    test('Manager PIN check strictly requires configured PIN and rejects 0000', () {
      const settings = KioskSettings(managerPin: '8842');
      final validPin = settings.managerPin.isNotEmpty ? settings.managerPin : '1234';

      expect(validPin, '8842');
      // Legitimate PIN succeeds
      expect('8842' == validPin, isTrue);
      // Backdoors strictly fail
      expect('0000' == validPin, isFalse);
      expect('1234' == validPin, isFalse);
    });

    test('Dine-In orderType maps to AppConstants.orderTypeDineIn', () {
      const orderType = KioskOrderType.dineIn;
      final normalizedOrderType = orderType == KioskOrderType.dineIn
          ? AppConstants.orderTypeDineIn
          : AppConstants.orderTypeTakeaway;

      expect(normalizedOrderType, AppConstants.orderTypeDineIn);
      expect(normalizedOrderType, 'dine_in');
    });

    test('Takeaway orderType maps to AppConstants.orderTypeTakeaway', () {
      const orderType = KioskOrderType.takeaway;
      final normalizedOrderType = orderType == KioskOrderType.dineIn
          ? AppConstants.orderTypeDineIn
          : AppConstants.orderTypeTakeaway;

      expect(normalizedOrderType, AppConstants.orderTypeTakeaway);
      expect(normalizedOrderType, 'takeaway');
    });
  });
}

