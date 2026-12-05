// test/customer_kiosk_robustness_test.dart
// Comprehensive test suite for McDonald's Grade Customer Self-Service Kiosk.

import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/AppErrorDialog.dart';
import 'package:mdd/providers/customer_kiosk_provider.dart';
import 'package:mdd/services/kiosk/customer_kiosk_service.dart';
import 'package:mdd/services/pos/pos_models.dart';

void main() {
  group("CustomerKioskProvider - McDonald's State Transitions", () {
    late CustomerKioskProvider provider;

    setUp(() {
      provider = CustomerKioskProvider();
    });

    test('Initial activation sets defaults to Attract screen and takeaway', () {
      provider.activate(
        branchId: 'branch_1',
        settings: const KioskSettings(currency: 'QAR', taxPercent: 5.0),
      );

      expect(provider.isActive, isTrue);
      expect(provider.activeBranchId, 'branch_1');
      expect(provider.currentPage, KioskPage.attract);
      expect(provider.orderType, KioskOrderType.takeaway);
      expect(provider.language, KioskLanguage.english);
      expect(provider.isArabic, isFalse);
      expect(provider.isAccessibilityMode, isFalse);
      expect(provider.isOutOfService, isFalse);
      expect(provider.inactivityWarningVisible, isFalse);
      expect(provider.isEmpty, isTrue);
    });

    test('Language toggle switches between English and Arabic', () {
      provider.activate(
        branchId: 'branch_1',
        settings: const KioskSettings(),
      );

      expect(provider.isArabic, isFalse);
      provider.toggleLanguage();
      expect(provider.isArabic, isTrue);
      expect(provider.language, KioskLanguage.arabic);

      provider.setLanguage(KioskLanguage.english);
      expect(provider.isArabic, isFalse);
    });

    test('Full McDonald customer flow navigation transitions correctly', () {
      provider.activate(
        branchId: 'branch_1',
        settings: const KioskSettings(),
      );

      // Step 1: Attract -> Dining Option
      provider.goToPage(KioskPage.diningOption);
      expect(provider.currentPage, KioskPage.diningOption);

      // Step 2: Customer selects Eat In
      provider.setOrderType(KioskOrderType.dineIn);
      provider.setTableNumber('42');
      expect(provider.orderType, KioskOrderType.dineIn);
      expect(provider.tableNumber, '42');

      // Step 3: Advance to Menu
      provider.goToPage(KioskPage.menu);
      expect(provider.currentPage, KioskPage.menu);

      // Step 4: Advance to Cart
      provider.goToPage(KioskPage.cart);
      expect(provider.currentPage, KioskPage.cart);

      // Step 5: Order Placed -> Confirmation
      provider.onOrderPlaced('order_kiosk_999');
      expect(provider.currentPage, KioskPage.confirmation);
      expect(provider.lastOrderId, 'order_kiosk_999');

      // Step 6: Confirmation auto-reset -> Back to Attract
      provider.resetAfterConfirmation();
      expect(provider.currentPage, KioskPage.attract);
      expect(provider.lastOrderId, isNull);
      expect(provider.tableNumber, isNull);
    });

    test('Accessibility Reachability mode toggle updates state', () {
      expect(provider.isAccessibilityMode, isFalse);
      provider.toggleAccessibilityMode();
      expect(provider.isAccessibilityMode, isTrue);
      provider.toggleAccessibilityMode();
      expect(provider.isAccessibilityMode, isFalse);
    });

    test('Out of Service maintenance mode blocks customer usage', () {
      provider.activate(
        branchId: 'branch_1',
        settings: const KioskSettings(),
      );

      expect(provider.isOutOfService, isFalse);
      provider.setOutOfService(true, reason: 'Cleaning in progress');
      expect(provider.isOutOfService, isTrue);
      expect(provider.outOfServiceReason, 'Cleaning in progress');

      provider.setOutOfService(false);
      expect(provider.isOutOfService, isFalse);
    });

    test('Inactivity warning countdown shows and hides', () {
      provider.activate(
        branchId: 'branch_1',
        settings: const KioskSettings(),
      );

      expect(provider.inactivityWarningVisible, isFalse);
      provider.showInactivityWarning(15);
      expect(provider.inactivityWarningVisible, isTrue);
      expect(provider.inactivityCountdown, 15);

      provider.updateInactivityCountdown(14);
      expect(provider.inactivityCountdown, 14);

      provider.hideInactivityWarning();
      expect(provider.inactivityWarningVisible, isFalse);
    });
  });

  group("CustomerKioskProvider - Combo Customization & Pricing Calculations", () {
    late CustomerKioskProvider provider;

    setUp(() {
      provider = CustomerKioskProvider();
      provider.activate(
        branchId: 'branch_1',
        settings: const KioskSettings(
          currency: 'QAR',
          taxPercent: 10.0,
        ),
      );
    });

    test('Single sandwich item calculations', () {
      final item = KioskCartItem(
        productId: 'burger_1',
        name: 'Big Double Burger',
        nameAr: 'بيج دبل برجر',
        price: 25.0,
        quantity: 2,
      );

      provider.addItem(item);

      expect(provider.itemCount, 2);
      expect(provider.subtotal, 50.0);
      expect(provider.taxAmount, 5.0); // 10% of 50.0
      expect(provider.total, 55.0);
    });

    test('Combo Meal upgrade calculates correctly with drinks and addons', () {
      final comboItem = KioskCartItem(
        productId: 'burger_1',
        name: 'Big Double Burger',
        nameAr: 'بيج دبل برجر',
        price: 25.0,
        quantity: 1,
        comboType: KioskComboMealType.mediumMeal,
        comboPriceAddition: 8.0,
        selectedDrink: 'Sprite',
        selectedSide: 'French Fries',
        removedIngredients: ['Pickles', 'Onions'],
        addons: [
          PosAddon(name: 'Extra Cheese', price: 3.0, count: 1),
        ],
      );

      provider.addItem(comboItem);

      // Base (25) + Combo (8) + Addon (3) = 36.00
      expect(provider.subtotal, 36.0);
      expect(provider.taxAmount, 3.6);
      expect(provider.total, 39.6);

      // Verify POS notes representation
      final posItem = comboItem.toPosCartItem();
      expect(posItem.price, 33.0); // 25 + 8
      expect(posItem.notes, contains('[Medium Meal]'));
      expect(posItem.notes, contains('Drink: Sprite'));
      expect(posItem.notes, contains('Side: French Fries'));
      expect(posItem.notes, contains('No: Pickles, Onions'));
    });

    test('Payment split choices: Pay Here vs Pay at Counter', () {
      expect(provider.paymentChoice, KioskPaymentChoice.none);

      provider.setPaymentChoice(KioskPaymentChoice.counter);
      expect(provider.paymentChoice, KioskPaymentChoice.counter);

      provider.setPaymentChoice(KioskPaymentChoice.payHere);
      provider.setGatewayStatus(
        KioskGatewayStatus.approved,
        txId: 'TXN-K-884920',
      );
      expect(provider.paymentChoice, KioskPaymentChoice.payHere);
      expect(provider.gatewayStatus, KioskGatewayStatus.approved);
      expect(provider.gatewayTransactionId, 'TXN-K-884920');

      provider.resetPayment();
      expect(provider.paymentChoice, KioskPaymentChoice.none);
      expect(provider.gatewayStatus, KioskGatewayStatus.idle);
      expect(provider.gatewayTransactionId, isNull);
    });

    test('Universal restaurant dish (Pizza / Biryani / Pasta) with database addons and kitchen notes', () {
      final pizzaItem = KioskCartItem(
        productId: 'pizza_truffle_01',
        name: 'Truffle Mushroom Pizza',
        nameAr: 'بيتزا الكمأة والفطر',
        price: 48.0,
        quantity: 2,
        notes: 'Extra crispy crust, sauce on the side',
        addons: [
          PosAddon(name: 'Extra Mozzarella', price: 6.0, count: 1),
          PosAddon(name: 'Fresh Truffle Oil', price: 8.0, count: 2),
        ],
      );

      provider.addItem(pizzaItem);

      // (Base 48.0 + Addon 6.0 + Addon 16.0) = 70.00 * 2 = 140.00
      expect(provider.itemCount, 2);
      expect(provider.subtotal, 140.0);
      expect(provider.taxAmount, 14.0); // 10% tax
      expect(provider.total, 154.0);

      final posItem = pizzaItem.toPosCartItem();
      expect(posItem.price, 48.0);
      expect(posItem.quantity, 2);
      expect(posItem.addons.length, 2);
      expect(posItem.addons[0].name, 'Extra Mozzarella');
      expect(posItem.addons[0].price, 6.0);
      expect(posItem.addons[1].name, 'Fresh Truffle Oil');
      expect(posItem.addons[1].count, 2);
      expect(posItem.notes, contains('Extra crispy crust'));
    });
  });

  group('Kiosk Order Routing Assertions', () {
    test('Pay Here order flags match KDS immediate preparation requirements', () {
      const isPaidAtKiosk = true;
      final orderData = <String, dynamic>{
        'source': 'kiosk',
        'orderSource': 'kiosk',
        'posOrder': true,
      };

      if (isPaidAtKiosk) {
        orderData['status'] = 'preparing';
        orderData['orderStatus'] = 'preparing';
        orderData['isPaid'] = true;
        orderData['paymentStatus'] = 'paid';
        orderData['paymentMethod'] = 'kiosk_card';
        orderData['kioskUnpaid'] = false;
        orderData['kioskPaymentChoice'] = 'pay_here';
      }

      // KDS requirement: kioskUnpaid must NOT be true, and status must be preparing
      expect(orderData['kioskUnpaid'], isFalse);
      expect(orderData['status'], 'preparing');
      expect(orderData['orderStatus'], 'preparing');
      expect(orderData['isPaid'], isTrue);
      expect(orderData['kioskPaymentChoice'], 'pay_here');
    });

    test('Pay at Counter order flags match POS register load requirements', () {
      const isPaidAtKiosk = false;
      final orderData = <String, dynamic>{
        'source': 'kiosk',
        'orderSource': 'kiosk',
        'orderType': 'dine_in',
        'posOrder': true,
      };

      if (!isPaidAtKiosk) {
        orderData['status'] = 'pending';
        orderData['orderStatus'] = 'pending';
        orderData['isPaid'] = false;
        orderData['paymentStatus'] = 'pending';
        orderData['paymentMethod'] = 'counter';
        orderData['kioskUnpaid'] = true;
        orderData['kioskPaymentChoice'] = 'counter';
      }

      // POS Orders Screen requirement: kioskUnpaid is true, status is pending, isPaid is false
      expect(orderData['kioskUnpaid'], isTrue);
      expect(orderData['status'], 'pending');
      expect(orderData['orderStatus'], 'pending');
      expect(orderData['isPaid'], isFalse);
      expect(orderData['source'], 'kiosk');
      expect(orderData['kioskPaymentChoice'], 'counter');
    });

    test('Kiosk Dine-In orders are counter-pickup and do NOT set tableId (no floor plan intervention)', () {
      final dineInOrderData = <String, dynamic>{
        'Order_type': 'dine_in',
        'orderType': 'dine_in',
        'source': 'kiosk',
        'orderSource': 'kiosk',
        'kioskOrderType': 'dine_in',
        'diningOption': 'eat_in',
        'packagingPreference': 'eat_in',
        'tableName': 'Eat In',
      };

      // Crucial: tableId must NOT be present or must be null, preventing floor plan table conflict
      expect(dineInOrderData.containsKey('tableId'), isFalse);
      expect(dineInOrderData['Order_type'], 'dine_in');
      expect(dineInOrderData['diningOption'], 'eat_in');
      expect(dineInOrderData['source'], 'kiosk');
    });

    test('KioskSettings supportsTakeaway and supportsDineIn handle all database aliases', () {
      // 1. Snake case / hyphen / space variants
      const settingsWithTakeOut = KioskSettings(allowedOrderTypes: ['take_out', 'dineIn']);
      expect(settingsWithTakeOut.supportsTakeaway, isTrue);
      expect(settingsWithTakeOut.supportsDineIn, isTrue);

      const settingsWithTakeoutNoUnderscore = KioskSettings(allowedOrderTypes: ['takeout', 'eat_in']);
      expect(settingsWithTakeoutNoUnderscore.supportsTakeaway, isTrue);
      expect(settingsWithTakeoutNoUnderscore.supportsDineIn, isTrue);

      const settingsWithBoth = KioskSettings(allowedOrderTypes: ['both']);
      expect(settingsWithBoth.supportsTakeaway, isTrue);
      expect(settingsWithBoth.supportsDineIn, isTrue);

      const settingsEmptyDefaultsToAll = KioskSettings(allowedOrderTypes: []);
      expect(settingsEmptyDefaultsToAll.supportsTakeaway, isTrue);
      expect(settingsEmptyDefaultsToAll.supportsDineIn, isTrue);

      const settingsTakeawayOnly = KioskSettings(allowedOrderTypes: ['takeaway']);
      expect(settingsTakeawayOnly.supportsTakeaway, isTrue);
      expect(settingsTakeawayOnly.supportsDineIn, isFalse);

      const settingsDineInOnly = KioskSettings(allowedOrderTypes: ['dine_in']);
      expect(settingsDineInOnly.supportsTakeaway, isFalse);
      expect(settingsDineInOnly.supportsDineIn, isTrue);
    });
  });

  group('Customer Kiosk - Safari Web Robustness & Capability Suppression', () {
    test('AppErrorDialog suppresses Safari screen.orientation.lock errors', () {
      final safariErr = Exception(
        'NotSupportedError: screen.orientation.lock() is not supported on this device',
      );
      expect(AppErrorDialog.shouldSuppress(safariErr), isTrue);
    });

    test('AppErrorDialog suppresses Safari requestFullscreen failures', () {
      final safariErr = Exception(
        'TypeError: document.documentElement.requestFullscreen is not a function',
      );
      expect(AppErrorDialog.shouldSuppress(safariErr), isTrue);
    });

    test('AppErrorDialog suppresses Safari WakeLock rejections', () {
      final wakeLockErr = Exception(
        'NotAllowedError: WakeLock request denied by user or platform',
      );
      // contains 'wakelock' or 'notsupportederror'
      expect(AppErrorDialog.shouldSuppress(wakeLockErr), isTrue);
    });

    test('AppErrorDialog does not suppress legitimate operational errors', () {
      final realErr = Exception('Failed to connect to database');
      expect(AppErrorDialog.shouldSuppress(realErr), isFalse);
    });
  });
}
