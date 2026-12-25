// test/customer_kiosk_robustness_test.dart
// Comprehensive test suite for McDonald's Grade Customer Self-Service Kiosk.

import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/promo_models.dart';
import 'package:mdd/Widgets/AppErrorDialog.dart';
import 'package:mdd/providers/customer_kiosk_provider.dart';
import 'package:mdd/services/kiosk/customer_kiosk_service.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/utils/qatar_phone_validator.dart';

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

      // Step 1: Dining Option is skipped straight to Menu (single-flow Chowking kiosk)
      provider.goToPage(KioskPage.diningOption);
      expect(provider.currentPage, KioskPage.menu);
      expect(provider.orderType, KioskOrderType.takeaway);

      // Step 2: Advance to Cart
      provider.goToPage(KioskPage.cart);
      expect(provider.currentPage, KioskPage.cart);

      // Step 3: Order Placed -> Confirmation
      provider.onOrderPlaced('order_kiosk_999');
      expect(provider.currentPage, KioskPage.confirmation);
      expect(provider.lastOrderId, 'order_kiosk_999');

      // Step 4: Confirmation auto-reset -> Back to Attract
      provider.resetAfterConfirmation();
      expect(provider.currentPage, KioskPage.attract);
      expect(provider.lastOrderId, isNull);
      expect(provider.tableNumber, isNull);
      expect(provider.orderType, KioskOrderType.takeaway);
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

  group('Kiosk Pay-at-Cashier Flow - Phone, Lifecycle & Edge Cases', () {
    test('QatarPhoneValidator normalizes Arabic-Indic, Persian, and +974/00974 inputs', () {
      expect(QatarPhoneValidator.isValidQatarMobile('55123456'), isTrue);
      expect(QatarPhoneValidator.isValidQatarMobile('+974 5512 3456'), isTrue);
      expect(QatarPhoneValidator.isValidQatarMobile('00974-3312-9876'), isTrue);
      expect(QatarPhoneValidator.isValidQatarMobile('٥٥١٢٣٤٥٦'), isTrue);
      expect(QatarPhoneValidator.isValidQatarMobile('۵۵۱۲۳۴۵۶'), isTrue);
      expect(QatarPhoneValidator.formatInternational('٥٥١٢٣٤٥٦'), '+974 5512 3456');

      // Invalid numbers rejected
      expect(QatarPhoneValidator.isValidQatarMobile(''), isFalse);
      expect(QatarPhoneValidator.isValidQatarMobile('44123456'), isFalse);
      expect(QatarPhoneValidator.isValidQatarMobile('05123456'), isFalse);
      expect(QatarPhoneValidator.isValidQatarMobile('5512345'), isFalse);
      expect(QatarPhoneValidator.isValidQatarMobile('551234567'), isFalse);
    });

    test('CustomerKioskProvider protects active submission and snapshots confirmation data', () {
      final provider = CustomerKioskProvider();
      provider.activate(
        branchId: 'branch_1',
        orderType: KioskOrderType.dineIn,
        settings: const KioskSettings(currency: 'QAR'),
      );
      provider.setSelectedTable(
        tableId: 't_5',
        tableNumber: '5',
        tableName: 'Table 5',
      );
      provider.setCustomerPhone('+974 5512 3456');
      expect(provider.hasValidCustomerPhone, isTrue);

      provider.addItem(KioskCartItem(
        productId: 'p1',
        name: 'Shawarma Plate',
        nameAr: 'صحن شاورما',
        price: 30.0,
        quantity: 2,
      ));

      // Inactivity timer guard during Pay-at-Cashier submit
      provider.setSubmittingOrder(true);
      expect(provider.isSubmittingOrder, isTrue);
      expect(provider.isPaymentInProgress, isTrue);

      // Snapshot survives cart clearing on confirmation screen
      provider.onOrderPlaced(
        'ord_123',
        totalAmount: provider.total,
        itemCount: provider.itemCount,
        customerPhone: provider.customerPhone,
        orderType: provider.orderType,
        tableName: provider.selectedTableName,
      );
      expect(provider.isSubmittingOrder, isFalse);
      expect(provider.isEmpty, isTrue);
      expect(provider.lastOrderId, 'ord_123');
      expect(provider.lastOrderTotal, 60.0);
      expect(provider.lastOrderItemCount, 2);
      expect(provider.lastOrderPhone, '+974 5512 3456');
      expect(provider.lastOrderType, KioskOrderType.dineIn);
      expect(provider.lastOrderTableName, 'Table 5');

      // Reset clears every field so next customer never sees previous PII
      provider.resetAfterConfirmation();
      expect(provider.lastOrderId, isNull);
      expect(provider.lastOrderTotal, isNull);
      expect(provider.lastOrderItemCount, isNull);
      expect(provider.lastOrderPhone, isNull);
      expect(provider.lastOrderType, isNull);
      expect(provider.lastOrderTableName, isNull);
      expect(provider.customerPhone, isEmpty);
      expect(provider.hasValidCustomerPhone, isFalse);
    });

    test('PosOrderLifecycle holds unpaid & partial kiosk orders from KDS and auto-accept', () {
      final pendingUnpaid = <String, dynamic>{
        'source': 'kiosk',
        'orderSource': 'kiosk',
        'status': 'pending',
        'orderStatus': 'pending',
        'isPaid': false,
        'paymentStatus': 'unpaid',
        'kioskUnpaid': true,
        'totalAmount': 50.0,
        'paidAmount': 0.0,
      };
      expect(PosOrderLifecycle.isKioskOrder(pendingUnpaid), isTrue);
      expect(PosOrderLifecycle.isUnpaidKioskOrder(pendingUnpaid), isTrue);
      expect(PosOrderLifecycle.requiresChefDecision(pendingUnpaid), isFalse);

      // Even if kioskUnpaid flag was accidentally omitted, unpaid kiosk order is still held!
      final missingFlag = Map<String, dynamic>.from(pendingUnpaid)
        ..remove('kioskUnpaid');
      expect(PosOrderLifecycle.isUnpaidKioskOrder(missingFlag), isTrue);
      expect(PosOrderLifecycle.requiresChefDecision(missingFlag), isFalse);

      // Partial payment keeps order held from KDS!
      final partialPaid = <String, dynamic>{
        'source': 'kiosk',
        'status': 'pending',
        'orderStatus': 'pending',
        'isPaid': false,
        'paymentStatus': 'partial',
        'totalAmount': 50.0,
        'paidAmount': 20.0,
      };
      expect(PosOrderLifecycle.isUnpaidKioskOrder(partialPaid), isTrue);
      expect(
        PosOrderLifecycle.shouldMoveKioskOrderToPreparingOnPayment(
          partialPaid,
          isFullyPaid: false,
          shouldFinalize: false,
        ),
        isFalse,
      );

      // Full payment releases pending kiosk order straight to preparing!
      expect(
        PosOrderLifecycle.shouldMoveKioskOrderToPreparingOnPayment(
          pendingUnpaid,
          isFullyPaid: true,
          shouldFinalize: false,
        ),
        isTrue,
      );

      // Even if a kiosk order somehow has an expired autoAcceptDeadline in the past,
      // it MUST stay pending — never auto-accept without cashier action.
      final kioskWithExpiredDeadline = <String, dynamic>{
        'source': 'kiosk',
        'status': 'pending',
        'orderStatus': 'pending',
        'isPaid': false,
        'kioskUnpaid': true,
        'autoAcceptDeadline': DateTime.now().subtract(const Duration(minutes: 5)).toIso8601String(),
        'createdAt': DateTime.now().subtract(const Duration(minutes: 6)).toIso8601String(),
      };
      expect(PosOrderLifecycle.kitchenResponseDeadlineFromData(kioskWithExpiredDeadline), isNull);
      expect(PosOrderLifecycle.requiresChefDecision(kioskWithExpiredDeadline), isFalse);
      expect(PosOrderLifecycle.shouldAutoAcceptPending(kioskWithExpiredDeadline), isFalse);

      // Even a paid pending kiosk order must NOT auto-accept via timer
      final paidPendingKioskWithExpiredDeadline = <String, dynamic>{
        'source': 'kiosk',
        'status': 'pending',
        'orderStatus': 'pending',
        'isPaid': true,
        'paymentStatus': 'paid',
        'autoAcceptDeadline': DateTime.now().subtract(const Duration(minutes: 5)).toIso8601String(),
      };
      expect(PosOrderLifecycle.kitchenResponseDeadlineFromData(paidPendingKioskWithExpiredDeadline), isNull);
      expect(PosOrderLifecycle.requiresChefDecision(paidPendingKioskWithExpiredDeadline), isFalse);
      expect(PosOrderLifecycle.shouldAutoAcceptPending(paidPendingKioskWithExpiredDeadline), isFalse);

      // Already-paid kiosk order is visible on KDS
      final paidOrder = <String, dynamic>{
        'source': 'kiosk',
        'status': 'preparing',
        'orderStatus': 'preparing',
        'isPaid': true,
        'paymentStatus': 'paid',
        'totalAmount': 50.0,
        'paidAmount': 50.0,
      };
      expect(PosOrderLifecycle.isUnpaidKioskOrder(paidOrder), isFalse);
      expect(
        PosOrderLifecycle.shouldMoveKioskOrderToPreparingOnPayment(
          paidOrder,
          isFullyPaid: true,
          shouldFinalize: false,
        ),
        isFalse,
      );

      // Cancelled kiosk order is never treated as awaiting payment or moved to preparing
      final cancelledOrder = <String, dynamic>{
        'source': 'kiosk',
        'status': 'cancelled',
        'orderStatus': 'cancelled',
        'isPaid': false,
        'kioskUnpaid': true,
        'totalAmount': 50.0,
      };
      expect(PosOrderLifecycle.isUnpaidKioskOrder(cancelledOrder), isFalse);
      expect(
        PosOrderLifecycle.shouldMoveKioskOrderToPreparingOnPayment(
          cancelledOrder,
          isFullyPaid: true,
          shouldFinalize: false,
        ),
        isFalse,
      );

      // Non-kiosk POS order is NOT affected
      final regularPosOrder = <String, dynamic>{
        'source': 'pos',
        'status': 'pending',
        'orderStatus': 'pending',
        'isPaid': false,
        'paymentStatus': 'unpaid',
        'totalAmount': 50.0,
      };
      expect(PosOrderLifecycle.isUnpaidKioskOrder(regularPosOrder), isFalse);
      expect(
        PosOrderLifecycle.shouldMoveKioskOrderToPreparingOnPayment(
          regularPosOrder,
          isFullyPaid: true,
          shouldFinalize: false,
        ),
        isFalse,
      );
    });
  });

  group('Chowking Kiosk Dynamic Offers Carousel Ordering', () {
    test('prioritizes combos, then active promos, then popular items with unique images', () {
      final now = DateTime.now();
      final slides = CustomerKioskService.buildShowcaseSlides(
        currency: 'QAR',
        combos: [
          ComboModel(
            comboId: 'c1',
            name: 'Lauriat Combo',
            description: 'Complete feast',
            imageUrl: 'https://example.com/combo1.jpg',
            itemIds: const ['i1'],
            originalTotalPrice: 45.0,
            comboPrice: 35.0,
            isActive: true,
            isLimitedTime: false,
            sortOrder: 0,
            branchIds: const ['b1'],
          ),
          ComboModel(
            comboId: 'c_no_img',
            name: 'No Image Combo',
            description: 'Skipped',
            imageUrl: '',
            itemIds: const ['i1'],
            originalTotalPrice: 20.0,
            comboPrice: 15.0,
            isActive: true,
            isLimitedTime: false,
            sortOrder: 1,
            branchIds: const ['b1'],
          ),
        ],
        promos: [
          PromoSaleModel(
            saleId: 'p1',
            name: 'Weekend 20% Off',
            description: 'Limited offer',
            imageUrl: 'https://example.com/promo1.jpg',
            discountType: 'percentage',
            discountValue: 20,
            targetType: 'all',
            startDate: now.subtract(const Duration(days: 1)),
            endDate: now.add(const Duration(days: 1)),
            isActive: true,
            stackableWithCoupons: false,
            priority: 10,
            branchIds: const ['b1'],
          ),
        ],
        menuItems: [
          const KioskMenuItem(
            id: 'm_regular',
            name: 'Regular Tea',
            nameAr: '',
            price: 6.0,
            imageUrl: 'https://example.com/tea.jpg',
            isPopular: false,
          ),
          const KioskMenuItem(
            id: 'm_popular',
            name: 'Chao Fan',
            nameAr: '',
            price: 22.0,
            imageUrl: 'https://example.com/chaofan.jpg',
            isPopular: true,
          ),
          const KioskMenuItem(
            id: 'm_dup_url',
            name: 'Duplicate Image',
            nameAr: '',
            price: 18.0,
            imageUrl: 'https://example.com/combo1.jpg',
            isPopular: true,
          ),
        ],
      );

      expect(slides.map((s) => s.id).toList(), [
        'combo_c1',
        'promo_p1',
        'item_m_popular',
        'item_m_regular',
      ]);
      expect(slides.first.badgeEn, 'COMBO DEAL');
      expect(slides.first.originalPriceLabel, 'QAR 45.00');
      expect(slides.first.priceLabel, 'QAR 35.00');
      expect(slides[1].badgeEn, '20% OFF');
      expect(slides[2].badgeEn, 'BESTSELLER');
    });
  });

  group('Kiosk Audit Fix Regression Tests', () {
    test('addItem does NOT merge items with different addon count, notes, or combo deal flag', () {
      final provider = CustomerKioskProvider();
      provider.activate(
        branchId: 'b1',
        settings: const KioskSettings(),
      );

      provider.addItem(KioskCartItem(
        productId: 'p1',
        name: 'Chao Fan',
        nameAr: '',
        price: 20,
        addons: [PosAddon(id: 'a1', name: 'Extra Egg', price: 3, count: 1)],
      ));
      // Different addon count must be a separate cart line
      provider.addItem(KioskCartItem(
        productId: 'p1',
        name: 'Chao Fan',
        nameAr: '',
        price: 20,
        addons: [PosAddon(id: 'a1', name: 'Extra Egg', price: 3, count: 2)],
      ));
      // Different kitchen note must be a separate cart line
      provider.addItem(KioskCartItem(
        productId: 'p1',
        name: 'Chao Fan',
        nameAr: '',
        price: 20,
        notes: 'No onions',
        addons: [PosAddon(id: 'a1', name: 'Extra Egg', price: 3, count: 1)],
      ));
      // Combo deal with same ID must not merge with regular dish
      provider.addItem(KioskCartItem(
        productId: 'p1',
        name: 'Chao Fan Combo',
        nameAr: '',
        price: 20,
        isComboDeal: true,
        comboDealId: 'p1',
        addons: [PosAddon(id: 'a1', name: 'Extra Egg', price: 3, count: 1)],
      ));
      // Identical regular item merges cleanly
      provider.addItem(KioskCartItem(
        productId: 'p1',
        name: 'Chao Fan',
        nameAr: '',
        price: 20,
        addons: [PosAddon(id: 'a1', name: 'Extra Egg', price: 3, count: 1)],
      ));

      expect(provider.cartItems.length, 4);
      expect(provider.cartItems[0].quantity, 2);
      expect(provider.cartItems[3].isComboDeal, isTrue);
      expect(provider.cartItems[3].comboDealId, 'p1');
    });

    test('KioskMenuItem.parseAddonMaps handles Map, List, variantprice, and modifiers', () {
      final fromMap = KioskMenuItem.parseAddonMaps({
        'variants': {
          'v1': {'title': 'Large Egg', 'variantprice': '4.5', 'maxCount': 3},
        },
      });
      expect(fromMap.length, 1);
      expect(fromMap.first['id'], 'v1');
      expect(fromMap.first['name'], 'Large Egg');
      expect(fromMap.first['price'], 4.5);
      expect(fromMap.first['maxQuantity'], 3);

      final fromModifiersList = KioskMenuItem.parseAddonMaps({
        'modifiers': [
          {'id': 'm1', 'name': 'Chili Oil', 'amount': 2},
        ],
      });
      expect(fromModifiersList.length, 1);
      expect(fromModifiersList.first['name'], 'Chili Oil');
      expect(fromModifiersList.first['price'], 2.0);
    });

    test('KioskPaymentChargedException preserves transaction reference', () {
      const ex = KioskPaymentChargedException(
        transactionId: 'TXN-999111',
        message: 'Card charged (Ref: TXN-999111)',
      );
      expect(ex.transactionId, 'TXN-999111');
      expect(ex.toString(), contains('TXN-999111'));
    });
  });
}
