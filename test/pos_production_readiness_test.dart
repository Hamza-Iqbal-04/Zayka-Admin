// test/pos_production_readiness_test.dart
// Comprehensive production-readiness audit for the Zayka POS system.
// Tests cover: financial correctness, guard validation, lifecycle edge-cases,
// error message routing, payment allocation, offline resilience, and RBAC.

import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/main.dart';
import 'package:mdd/services/pos/pos_direct_write_guard.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_money.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_register_service.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:mdd/services/pos/stale_order_resolution_service.dart';

void main() {
  // ─────────────────────────────────────────────────────────────
  // 1. FINANCIAL ENGINE HARDENING
  // ─────────────────────────────────────────────────────────────
  group('1. PosMoney – Currency Precision Edge Cases', () {
    test('Zero-value money is safe and does not throw', () {
      final zero = PosMoney.zero();
      expect(zero.minorUnits, 0);
      expect(zero.toDouble(), 0.0);
      expect(zero.isZero, isTrue);
      expect(zero.isPositive, isFalse);
      expect(zero.clampZero().minorUnits, 0);
    });

    test('Negative amounts clamp correctly with clampZero', () {
      final a = PosMoney.fromDouble(10.00);
      final b = PosMoney.fromDouble(15.00);
      final diff = (a - b).clampZero();
      expect(diff.minorUnits, 0);
    });

    test('Large order total does not overflow (10,000 QAR)', () {
      final large = PosMoney.fromDouble(10000.00);
      expect(large.minorUnits, 1000000);
      expect(large.toDouble(), 10000.00);
    });

    test('splitEqually conserves exact sum for prime count (7 ways)', () {
      final total = PosMoney.fromDouble(100.00);
      final splits = PosMoney.splitEqually(total, 7);
      final sumUnits = splits.fold<int>(0, (s, m) => s + m.minorUnits);
      expect(sumUnits, total.minorUnits,
          reason: 'No penny lost in 7-way equal split');
    });

    test('splitProRata conserves exact total with uneven shares', () {
      final fee = PosMoney.fromDouble(5.00);
      final shares = [
        PosMoney.fromDouble(13.00),
        PosMoney.fromDouble(27.00),
        PosMoney.fromDouble(60.00),
      ];
      final dist =
          PosMoney.splitProRata(feeToDistribute: fee, shareAmounts: shares);
      final sumUnits = dist.fold<int>(0, (s, m) => s + m.minorUnits);
      expect(sumUnits, fee.minorUnits,
          reason: 'Pro-rata must conserve exact total');
    });

    test('3-decimal KWD currency precision (5.750 KWD)', () {
      final kwd = PosMoney.fromDouble(5.750, decimalPlaces: 3);
      expect(kwd.minorUnits, 5750);
      expect(kwd.toFormattedString(), '5.750');
      expect(kwd.toDouble(), 5.750);
    });

    test('Decimal place mismatch throws ArgumentError on arithmetic', () {
      final qar = PosMoney.fromDouble(10.00, decimalPlaces: 2);
      final kwd = PosMoney.fromDouble(10.000, decimalPlaces: 3);
      expect(() => qar + kwd, throwsArgumentError);
    });

    test('Addons with count=0 fallback to count=1 for price calculation', () {
      final addon = PosAddon(name: 'Extra Sauce', price: 2.00, count: 0);
      expect(addon.totalPrice, 2.00);
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 2. CART ITEM FINANCIAL CORRECTNESS
  // ─────────────────────────────────────────────────────────────
  group('2. PosCartItem – Tax & Discount Correctness', () {
    test('Exclusive tax is added on top of base price', () {
      final item = PosCartItem(
        productId: 'p1',
        name: 'Pizza',
        price: 50.00,
        quantity: 2,
        taxPercent: 15.0,
        isTaxInclusive: false,
      );
      expect(item.unitTaxAmount, 7.50);
      expect(item.lineTaxAmount, 15.00);
      expect(item.subtotal, 100.00);
    });

    test('Inclusive tax is extracted from base price (not added)', () {
      final item = PosCartItem(
        productId: 'p2',
        name: 'Burger',
        price: 23.00,
        quantity: 1,
        taxPercent: 15.0,
        isTaxInclusive: true,
      );
      expect(item.unitTaxAmount, closeTo(3.00, 0.02));
      expect(item.subtotal, 23.00);
    });

    test('Discount percent 100 results in zero subtotal', () {
      final item = PosCartItem(
        productId: 'p3',
        name: 'Complimentary',
        price: 100.00,
        quantity: 1,
        discountPercent: 100.0,
      );
      expect(item.subtotal, 0.0);
    });

    test('Discount percent > 100 is clamped to 100', () {
      final item = PosCartItem(
        productId: 'p4',
        name: 'OverDiscount',
        price: 50.00,
        quantity: 1,
      );
      item.discountPercent = 150.0;
      expect(item.discountPercent, 100.0);
      expect(item.subtotal, 0.0);
    });

    test('Quantity clamps at 1 when set to 0 or negative', () {
      final item = PosCartItem(productId: 'p5', name: 'Item', price: 10.00);
      item.quantity = 0;
      expect(item.quantity, 1);
      item.quantity = -5;
      expect(item.quantity, 1);
    });

    test('toOrderItemMap includes lineId, menuItemId, itemId for inventory', () {
      final item = PosCartItem(
        productId: 'menu_xyz',
        name: 'Chicken',
        price: 20.00,
      );
      final map = item.toOrderItemMap();
      expect(map['productId'], 'menu_xyz');
      expect(map['menuItemId'], 'menu_xyz');
      expect(map['itemId'], 'menu_xyz');
      expect(map.containsKey('lineId'), isTrue);
    });

    test('fromOrderItemMap round-trips all fields correctly', () {
      final original = PosCartItem(
        productId: 'p6',
        name: 'Shawarma',
        nameAr: 'شاورما',
        price: 15.00,
        quantity: 3,
        discountPercent: 10.0,
        notes: 'Extra garlic',
        taxPercent: 5.0,
        taxLabel: 'VAT',
        isTaxInclusive: false,
        addons: [PosAddon(name: 'Sauce', price: 1.00, count: 2)],
      );
      final map = original.toOrderItemMap();
      final restored = PosCartItem.fromOrderItemMap(map);
      expect(restored.productId, original.productId);
      expect(restored.name, original.name);
      expect(restored.nameAr, original.nameAr);
      expect(restored.quantity, original.quantity);
      expect(restored.discountPercent, original.discountPercent);
      expect(restored.notes, original.notes);
      expect(restored.addons.length, 1);
      expect(restored.addons.first.name, 'Sauce');
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 3. DIRECT WRITE GUARD – SUBMISSION VALIDATION
  // ─────────────────────────────────────────────────────────────
  group('3. PosDirectWriteGuard – Input Validation', () {
    final validItems = [
      {
        'productId': 'p1',
        'name': 'Pizza',
        'quantity': 2,
        'price': 20.0,
        'total': 40.0
      },
    ];

    test('requireSubmit throws if branch is empty', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: '',
          operationId: 'op_001',
          actor: _FakeActor('user1'),
          orderData: {'items': validItems},
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requireSubmit throws if branchId is "all"', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'all',
          operationId: 'op_001',
          actor: _FakeActor('user1'),
          orderData: {'items': validItems},
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requireSubmit throws if operationId is empty', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'br_1',
          operationId: '',
          actor: _FakeActor('user1'),
          orderData: {'items': validItems},
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requireSubmit throws if operationId contains a slash', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'br_1',
          operationId: 'op/invalid',
          actor: _FakeActor('user1'),
          orderData: {'items': validItems},
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requireSubmit throws if cart items list is empty', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'br_1',
          operationId: 'op_001',
          actor: _FakeActor('user1'),
          orderData: {'items': <dynamic>[]},
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requireSubmit throws if dine-in has no table', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'br_1',
          operationId: 'op_001',
          actor: _FakeActor('user1'),
          orderData: {
            'Order_type': 'Dine-In',
            'items': validItems,
          },
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requireSubmit passes for valid dine-in payload with table', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'br_1',
          operationId: 'op_001',
          actor: _FakeActor('user1'),
          orderData: {
            'Order_type': 'Dine-In',
            'tableId': 'T1',
            'items': validItems,
          },
        ),
        returnsNormally,
      );
    });

    test('requirePayment throws for zero payment', () {
      final zeroPayment = PosPayment(method: 'cash', amount: 0.0, change: 0.0);
      expect(
        () => PosDirectWriteGuard.requirePayment(
          orderIds: ['order_1'],
          payment: zeroPayment,
          operationId: 'op_pay_001',
          actor: _FakeActor('cashier1'),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requirePayment throws for negative payment amount', () {
      final negativePayment =
          PosPayment(method: 'cash', amount: -10.0, change: 0.0);
      expect(
        () => PosDirectWriteGuard.requirePayment(
          orderIds: ['order_1'],
          payment: negativePayment,
          operationId: 'op_pay_002',
          actor: _FakeActor('cashier1'),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requirePayment throws when change exceeds tendered amount', () {
      final badPayment =
          PosPayment(method: 'cash', amount: 10.0, change: 15.0);
      expect(
        () => PosDirectWriteGuard.requirePayment(
          orderIds: ['order_1'],
          payment: badPayment,
          operationId: 'op_pay_003',
          actor: _FakeActor('cashier1'),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requirePayment throws for more than 20 order IDs', () {
      final tooManyIds = List.generate(21, (i) => 'order_$i');
      final payment = PosPayment(method: 'cash', amount: 100.0);
      expect(
        () => PosDirectWriteGuard.requirePayment(
          orderIds: tooManyIds,
          payment: payment,
          operationId: 'op_pay_004',
          actor: _FakeActor('cashier1'),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requirePayment throws for wallet_points with positive change', () {
      final walletPayment =
          PosPayment(method: 'wallet_points', amount: 50.0, change: 5.0);
      expect(
        () => PosDirectWriteGuard.requirePayment(
          orderIds: ['order_1'],
          payment: walletPayment,
          operationId: 'op_pay_005',
          actor: _FakeActor('cashier1'),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requireOrderItems throws for item with zero quantity', () {
      expect(
        () => PosDirectWriteGuard.requireOrderItems(
          [
            {
              'productId': 'p1',
              'name': 'Item',
              'quantity': 0,
              'price': 10.0,
              'total': 0.0
            }
          ],
          action: 'submit this order',
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requireOrderItems throws for item with quantity > 999', () {
      expect(
        () => PosDirectWriteGuard.requireOrderItems(
          [
            {
              'productId': 'p1',
              'name': 'Item',
              'quantity': 1000,
              'price': 10.0,
              'total': 10000.0
            }
          ],
          action: 'submit this order',
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('requireOrderItems throws for item with negative price', () {
      expect(
        () => PosDirectWriteGuard.requireOrderItems(
          [
            {
              'productId': 'p1',
              'name': 'Item',
              'quantity': 1,
              'price': -5.0,
              'total': -5.0
            }
          ],
          action: 'submit this order',
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 4. PAYMENT LIFECYCLE EDGE CASES
  // ─────────────────────────────────────────────────────────────
  group('4. PosPayment – Serialization & Split Bill', () {
    test('PosPayment.fromMap round-trips appliedAmount correctly', () {
      final original = PosPayment(method: 'card', amount: 100.0, change: 0.0);
      final map = original.toMap();
      final restored = PosPayment.fromMap(map);
      expect(restored.amount, 100.0);
      expect(restored.change, 0.0);
      expect(restored.appliedAmount, 100.0);
      expect(restored.method, 'card');
    });

    test('Split payment toPaymentPartMaps flattens splits correctly', () {
      final parts = [
        PosPayment(method: 'cash', amount: 30.0),
        PosPayment(method: 'card', amount: 70.0),
      ];
      final splitPayment = PosPayment(
        method: 'split',
        amount: 100.0,
        splits: parts,
      );
      final partMaps = splitPayment.toPaymentPartMaps();
      expect(partMaps.length, 2);
      expect(partMaps[0]['method'], 'cash');
      expect(partMaps[1]['method'], 'card');
    });

    test('walletHoldIds recursively collects from splits', () {
      final p1 = PosPayment(
          method: 'wallet_points', amount: 50.0, walletHoldId: 'hold_A');
      final p2 = PosPayment(method: 'cash', amount: 50.0);
      final split =
          PosPayment(method: 'split', amount: 100.0, splits: [p1, p2]);
      final holdIds = split.walletHoldIds;
      expect(holdIds, contains('hold_A'));
      expect(holdIds.length, 1);
    });

    test('PosPayment appliedAmount auto-computes from amount minus change', () {
      final p = PosPayment(method: 'cash', amount: 55.00, change: 5.00);
      expect(p.appliedAmount, 50.00);
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 5. ORDER LIFECYCLE – RBAC & PERMISSIONS
  // ─────────────────────────────────────────────────────────────
  group('5. PosService – RBAC Permission Helpers', () {
    test('canApproveCancellation allows manager role variants', () {
      for (final role in
          ['manager', 'Manager', 'branch_manager', 'Branch_Manager']) {
        final scope = _FakeUserScope(role: role);
        expect(
          PosService.canApproveCancellation(scope),
          isTrue,
          reason: 'Role "$role" must be allowed to approve cancellations',
        );
      }
    });

    test('canApproveCancellation denies cashier role', () {
      final scope = _FakeUserScope(role: 'cashier');
      expect(PosService.canApproveCancellation(scope), isFalse);
    });

    test('canApproveCancellation denies waiter role', () {
      final scope = _FakeUserScope(role: 'waiter');
      expect(PosService.canApproveCancellation(scope), isFalse);
    });

    test('canManageForceClearPin allows superadmin', () {
      final scope =
          _FakeUserScope(role: 'super_admin', isSuperAdmin: true);
      expect(PosService.canManageForceClearPin(scope), isTrue);
    });

    test('canManageForceClearPin allows dev_admin', () {
      final scope = _FakeUserScope(role: 'dev_admin', isDevAdmin: true);
      expect(PosService.canManageForceClearPin(scope), isTrue);
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 6. ORDER DATA NORMALIZATION
  // ─────────────────────────────────────────────────────────────
  group('6. PosService.normalizeOrderDataForPos – Data Normalization', () {
    test('Normalizes minimal order data with safe defaults', () {
      final raw = {
        'items': [
          {'productId': 'p1', 'name': 'Burger', 'price': 25.0, 'quantity': 2},
        ],
        'branchId': 'br_1',
      };
      final normalized = PosService.normalizeOrderDataForPos(raw);
      expect(normalized['subtotal'], greaterThan(0));
      expect(normalized['totalAmount'], greaterThan(0));
      expect(normalized['itemCount'], 2);
    });

    test('Accepts branchIds list in legacy format (branchId single field)', () {
      final raw = {'branchId': 'br_legacy', 'items': <dynamic>[]};
      final normalized = PosService.normalizeOrderDataForPos(raw);
      expect(normalized['branchIds'], contains('br_legacy'));
    });

    test('Accepts branchIds list (new format)', () {
      final raw = {
        'branchIds': ['br_1', 'br_2'],
        'items': <dynamic>[]
      };
      final normalized = PosService.normalizeOrderDataForPos(raw);
      expect((normalized['branchIds'] as List).length, 2);
    });

    test('Protects against NaN/Infinity in price fields (string "NaN")', () {
      final raw = {
        'items': [
          {'productId': 'p1', 'name': 'Item', 'price': 'NaN', 'quantity': 1},
        ],
      };
      expect(() => PosService.normalizeOrderDataForPos(raw), returnsNormally);
    });

    test('Addons price is added into item total via safeOrderItemsFromData', () {
      final raw = {
        'items': [
          {
            'productId': 'p1',
            'name': 'Pizza',
            'price': 20.0,
            'quantity': 1,
            'addons': [
              {'name': 'Extra Cheese', 'price': 5.0, 'count': 1},
            ],
          },
        ],
      };
      final items = PosService.safeOrderItemsFromData(raw);
      expect(items.length, 1);
      expect(items.first['total'], closeTo(25.0, 0.01));
    });

    test('totalAmount is never negative even if discount exceeds subtotal', () {
      final raw = {
        'items': [
          {
            'productId': 'p1',
            'name': 'Item',
            'price': 10.0,
            'quantity': 1,
            'total': 10.0
          },
        ],
        'discount': 999.0,
        'subtotal': 10.0,
      };
      final normalized = PosService.normalizeOrderDataForPos(raw);
      expect(normalized['totalAmount'], greaterThanOrEqualTo(0.0));
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 7. ORDER LIFECYCLE – TERMINAL STATES & CANCELLATION
  // ─────────────────────────────────────────────────────────────
  group('7. PosOrderLifecycle – Terminal State Guards', () {
    test('isCancelled is true for all cancellation status variants', () {
      for (final status in
          ['cancelled', 'canceled', 'void', 'voided', 'forcecleared']) {
        expect(
          PosOrderLifecycle.isCancelled({'status': status}),
          isTrue,
          reason: 'Status "$status" should be treated as cancelled',
        );
      }
    });

    test('isCompleted is true for paid, completed, collected, delivered', () {
      for (final status in ['paid', 'completed', 'collected', 'delivered']) {
        final order = {
          'status': status,
          'orderStatus': status,
          'Order_type': 'Takeaway',
        };
        expect(
          PosOrderLifecycle.isCompleted(order),
          isTrue,
          reason: 'Status "$status" should be treated as completed',
        );
      }
    });

    test('isTerminalOrderData returns true for completed and cancelled', () {
      expect(
          PosService.isTerminalOrderData(
              {'status': 'paid', 'Order_type': 'Takeaway'}),
          isTrue);
      expect(
          PosService.isTerminalOrderData(
              {'status': 'cancelled', 'Order_type': 'Takeaway'}),
          isTrue);
      expect(
          PosService.isTerminalOrderData(
              {'status': 'pending', 'Order_type': 'Takeaway'}),
          isFalse);
    });

    test('hasPendingCancellationRequest reads nested cancellationRequest', () {
      final order = {
        'cancellationRequest': {
          'status': 'pending',
          'reason': 'Customer changed mind'
        },
      };
      expect(PosService.hasPendingCancellationRequest(order), isTrue);
    });

    test('hasPendingCancellationRequest reads legacy field', () {
      expect(
        PosService.hasPendingCancellationRequest(
            {'cancellationApprovalStatus': 'pending'}),
        isTrue,
      );
    });

    test('cancellationRequestReason reads from nested and legacy fields', () {
      expect(
        PosService.cancellationRequestReason({
          'cancellationRequest': {
            'reason': 'Wrong order',
            'status': 'pending'
          },
        }),
        'Wrong order',
      );
      expect(
        PosService.cancellationRequestReason(
            {'cancellationRequestReason': 'Legacy reason'}),
        'Legacy reason',
      );
    });

    test('canCreateCancellationRequest returns false for terminal orders', () {
      final cancelled = {'status': 'cancelled'};
      final completed = {'status': 'paid', 'Order_type': 'Takeaway'};
      expect(PosService.canCreateCancellationRequest(cancelled), isFalse);
      expect(PosService.canCreateCancellationRequest(completed), isFalse);
    });

    test('canCreateCancellationRequest returns false for pending requests', () {
      final order = {
        'status': 'pending',
        'cancellationRequest': {'status': 'pending'},
      };
      expect(PosService.canCreateCancellationRequest(order), isFalse);
    });

    test('canCreateCancellationRequest returns true for active orders', () {
      final order = {'status': 'pending'};
      expect(PosService.canCreateCancellationRequest(order), isTrue);
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 8. POS REGISTER SESSION – CASH MANAGEMENT
  // ─────────────────────────────────────────────────────────────
  group('8. PosRegisterSession – Cash Variance & EOD', () {
    test('calculatedExpectedCash uses full enterprise balancing formula', () {
      final session = PosRegisterSession(
        id: 'sess_prod_1',
        branchIds: ['br_1'],
        openedBy: 'cashier_a',
        openingBalance: 500.00,
        openedAt: DateTime.now(),
        totalCashSales: 1800.00,
        totalPaidIns: 200.00,
        totalCashDrops: 1000.00,
        totalPaidOuts: 75.00,
        totalRefunds: 25.00,
      );
      // Expected = 500 + 1800 + 200 - 1000 - 75 - 25 = 1400.00
      expect(session.calculatedExpectedCash, 1400.00);
    });

    test('variance is correct when closing balance matches expected', () {
      final session = PosRegisterSession(
        id: 'sess_2',
        branchIds: ['br_1'],
        openedBy: 'cashier_b',
        openingBalance: 200.00,
        openedAt: DateTime.now(),
        totalCashSales: 500.00,
        closingBalance: 700.00,
      );
      expect(session.variance, 0.00);
      expect(session.varianceSeverity(), 'ok');
    });

    test('varianceSeverity is critical for large discrepancy', () {
      final session = PosRegisterSession(
        id: 'sess_3',
        branchIds: ['br_1'],
        openedBy: 'cashier_c',
        openingBalance: 100.00,
        openedAt: DateTime.now(),
        totalCashSales: 500.00,
        closingBalance: 400.00, // 200 less than expected 600
      );
      expect(session.varianceSeverity(), 'critical');
    });

    test('totalSales sums all payment channels', () {
      final session = PosRegisterSession(
        id: 'sess_4',
        branchIds: ['br_1'],
        openedBy: 'cashier_d',
        openingBalance: 0,
        openedAt: DateTime.now(),
        totalCashSales: 300.00,
        totalCardSales: 450.00,
        totalOnlineSales: 250.00,
      );
      expect(session.totalSales, 1000.00);
    });

    test('isOpen is true before closedAt is set', () {
      final session = PosRegisterSession(
        id: 'sess_5',
        branchIds: ['br_1'],
        openedBy: 'cashier_e',
        openingBalance: 0,
        openedAt: DateTime.now(),
      );
      expect(session.isOpen, isTrue);
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 9. PAYMENT ALLOCATION ACROSS SPLIT ORDERS
  // ─────────────────────────────────────────────────────────────
  group('9. PosService – Split Bill Payment Allocation Engine', () {
    test('Single order gets full payment as-is', () {
      final payment =
          PosPayment(method: 'cash', amount: 100.0, change: 0.0);
      final allocated =
          PosService.allocatePaymentAcrossAmountsForTesting(
        payment: payment,
        dueAmounts: [100.0],
      );
      expect(allocated.length, 1);
      expect(allocated.first.appliedAmount, 100.0);
      expect(allocated.first.method, 'cash');
    });

    test('Two orders with equal amounts allocate half each', () {
      final payment = PosPayment(method: 'card', amount: 200.0);
      final allocated =
          PosService.allocatePaymentAcrossAmountsForTesting(
        payment: payment,
        dueAmounts: [100.0, 100.0],
      );
      expect(allocated.length, 2);
      expect(allocated[0].appliedAmount, 100.0);
      expect(allocated[1].appliedAmount, 100.0);
    });

    test('Payment amount mismatch throws Exception', () {
      final payment = PosPayment(method: 'cash', amount: 90.0);
      expect(
        () => PosService.allocatePaymentAcrossAmountsForTesting(
          payment: payment,
          dueAmounts: [100.0],
        ),
        throwsException,
      );
    });

    test('Empty due amounts returns empty list without throwing', () {
      final payment = PosPayment(method: 'cash', amount: 50.0);
      final allocated =
          PosService.allocatePaymentAcrossAmountsForTesting(
        payment: payment,
        dueAmounts: [],
      );
      expect(allocated, isEmpty);
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 10. STALE ORDER RESOLUTION SERVICE
  // ─────────────────────────────────────────────────────────────
  group('10. StaleOrderResolutionService – Categorization', () {
    final now = DateTime(2026, 1, 1, 12, 0, 0);

    Map<String, dynamic> makeOrder(String id, Duration age,
        {String status = 'pending', String orderType = 'Dine-In'}) {
      return {
        'id': id,
        'timestamp': now.subtract(age).toIso8601String(),
        'createdAt': now.subtract(age).toIso8601String(),
        'status': status,
        'orderStatus': status,
        'Order_type': orderType,
        'totalAmount': 100.0,
      };
    }

    test('Orders 30m to 1h old are "warning" tier', () {
      final orders = [makeOrder('o1', const Duration(minutes: 45))];
      final summary = StaleOrderResolutionService.getStaleOrderSummary(
        orders,
        orderIds: ['o1'],
        now: now,
      );
      final warningGroup = summary.groups.firstWhere(
        (g) => g.tier == StaleOrderResolutionService.tierWarning,
        orElse: () => StaleOrderGroup(
            tier: 'none',
            displayName: 'none',
            orders: [],
            orderIds: [],
            totalValue: 0),
      );
      expect(warningGroup.orders, isNotEmpty);
    });

    test('Orders 1-4 hours old are "stale" tier', () {
      final orders = [makeOrder('o2', const Duration(hours: 2))];
      final summary = StaleOrderResolutionService.getStaleOrderSummary(
        orders,
        orderIds: ['o2'],
        now: now,
      );
      final staleGroup = summary.groups.firstWhere(
        (g) => g.tier == StaleOrderResolutionService.tierStale,
        orElse: () => StaleOrderGroup(
            tier: 'none',
            displayName: 'none',
            orders: [],
            orderIds: [],
            totalValue: 0),
      );
      expect(staleGroup.orders, isNotEmpty);
    });

    test('Orders > 24h old are "dead" tier', () {
      final orders = [makeOrder('o3', const Duration(hours: 25))];
      final summary = StaleOrderResolutionService.getStaleOrderSummary(
        orders,
        orderIds: ['o3'],
        now: now,
      );
      final deadGroup = summary.groups.firstWhere(
        (g) => g.tier == StaleOrderResolutionService.tierDead,
        orElse: () => StaleOrderGroup(
            tier: 'none',
            displayName: 'none',
            orders: [],
            orderIds: [],
            totalValue: 0),
      );
      expect(deadGroup.orders, isNotEmpty);
    });

    test('Cancelled orders are excluded from stale summaries', () {
      final orders = [
        makeOrder('o4', const Duration(hours: 48), status: 'cancelled'),
      ];
      final summary = StaleOrderResolutionService.getStaleOrderSummary(
        orders,
        orderIds: ['o4'],
        now: now,
      );
      expect(summary.totalCount, 0);
    });

    test('totalValue in summary matches order amounts', () {
      final orders = [makeOrder('o5', const Duration(hours: 2))];
      final summary = StaleOrderResolutionService.getStaleOrderSummary(
        orders,
        orderIds: ['o5'],
        now: now,
      );
      expect(summary.totalValue, closeTo(100.0, 0.01));
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 11. ERROR MESSAGE ROUTING
  // ─────────────────────────────────────────────────────────────
  group('11. PosService.displayError – User-Friendly Error Routing', () {
    test('Permission denied error surfaces actionable text (no raw Firebase)', () {
      final err = Exception(
          'Firebase permission-denied: missing or insufficient permissions');
      final msg = PosService.displayError(err);
      expect(msg.toLowerCase(), isNot(contains('firebase')));
      expect(msg.length, greaterThan(10));
    });

    test('Register not open routes to register message', () {
      final err = Exception('Open the POS register for this branch');
      final msg = PosService.displayError(err);
      expect(msg.toLowerCase(), contains('register'));
    });

    test('displayKdsError provides KDS-specific message', () {
      final err = Exception(
          'Firebase permission-denied: missing or insufficient permissions');
      final msg = PosService.displayKdsError(err);
      expect(msg.toLowerCase(), contains('kitchen'));
    });

    test('displayTableActionError provides floor plan message', () {
      final err = Exception(
          'Firebase permission-denied: missing or insufficient permissions');
      final msg = PosService.displayTableActionError(err);
      expect(msg.toLowerCase(), contains('floor plan'));
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 12. ORDER TYPE NORMALIZATION
  // ─────────────────────────────────────────────────────────────
  group('12. PosOrderType – Normalization & Serialization', () {
    test('fromString normalizes mixed-case order types correctly', () {
      expect(
          PosOrderTypeExtension.fromString('DINE-IN'), PosOrderType.dineIn);
      expect(PosOrderTypeExtension.fromString('Takeaway'),
          PosOrderType.takeaway);
      expect(PosOrderTypeExtension.fromString('DELIVERY'),
          PosOrderType.delivery);
      expect(
          PosOrderTypeExtension.fromString('Walk-In'), PosOrderType.walkIn);
      expect(PosOrderTypeExtension.fromString('Prescription'),
          PosOrderType.prescription);
    });

    test('firestoreValue provides human-readable titles for Firestore', () {
      expect(PosOrderType.dineIn.firestoreValue, 'Dine-In');
      expect(PosOrderType.takeaway.firestoreValue, 'Takeaway');
      expect(PosOrderType.delivery.firestoreValue, 'Delivery');
      expect(PosOrderType.walkIn.firestoreValue, 'Walk-In');
      expect(PosOrderType.prescription.firestoreValue, 'Prescription');
    });

    test('canonicalValue provides AppConstants-compatible lowercase ids', () {
      expect(PosOrderType.dineIn.canonicalValue, AppConstants.orderTypeDineIn);
      expect(
          PosOrderType.delivery.canonicalValue, AppConstants.orderTypeDelivery);
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 13. PosAddon – Serialization & ID Consistency
  // ─────────────────────────────────────────────────────────────
  group('13. PosAddon – fromMap & Ingredient Linkage', () {
    test('fromMap defaults count to 1 for missing count fields', () {
      final addon = PosAddon.fromMap({'name': 'Cheese', 'price': 1.5});
      expect(addon.count, 1);
    });

    test('effectiveIngredientQuantity multiplies by count', () {
      final addon = PosAddon(
        name: 'Extra Sauce',
        price: 1.0,
        count: 3,
        ingredientId: 'ing_sauce',
        ingredientQuantity: 10.0,
        ingredientUnit: 'ml',
      );
      expect(addon.effectiveIngredientQuantity, 30.0);
    });

    test('toMap includes ingredientId, ingredientQuantity, ingredientUnit', () {
      final addon = PosAddon(
        name: 'Sauce',
        price: 1.0,
        count: 2,
        ingredientId: 'ing_001',
        ingredientQuantity: 5.0,
        ingredientUnit: 'ml',
      );
      final map = addon.toMap();
      expect(map['ingredientId'], 'ing_001');
      expect(map['ingredientQuantity'], 5.0);
      expect(map['ingredientUnit'], 'ml');
      expect(map['count'], 2);
      expect(map['quantity'], 2);
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 14. MULTI-ITEM ORDER TOTAL CORRECTNESS
  // ─────────────────────────────────────────────────────────────
  group('14. PosService – Multi-Item Grand Total Computation', () {
    test('subtotal aggregates multiple items without floating-point drift', () {
      final service = PosService();
      service.addItem(
          PosCartItem(productId: 'p1', name: 'Biryani', price: 19.99, quantity: 3));
      service.addItem(
          PosCartItem(productId: 'p2', name: 'Naan', price: 3.33, quantity: 7));
      // 19.99*3 = 59.97; 3.33*7 = 23.31; total = 83.28
      expect(service.subtotal, closeTo(83.28, 0.01));
      service.dispose();
    });

    test('setOrderDiscount clamps at 0 and 100', () {
      final service = PosService();
      service.setOrderDiscount(-10);
      expect(service.orderDiscount, 0.0);
      service.setOrderDiscount(150);
      expect(service.orderDiscount, 100.0);
      service.dispose();
    });

    test('addItem merges same product+addons into one line', () {
      final service = PosService();
      service.addItem(PosCartItem(productId: 'p1', name: 'Pizza', price: 25.0));
      service.addItem(PosCartItem(productId: 'p1', name: 'Pizza', price: 25.0));
      expect(service.cartItems.length, 1);
      expect(service.cartItems.first.quantity, 2);
      service.dispose();
    });

    test('addItem does NOT merge same product with DIFFERENT addons', () {
      final service = PosService();
      service.addItem(PosCartItem(
        productId: 'p1',
        name: 'Pizza',
        price: 25.0,
        addons: [PosAddon(name: 'Mushroom', price: 3.0)],
      ));
      service.addItem(PosCartItem(
        productId: 'p1',
        name: 'Pizza',
        price: 25.0,
        addons: [PosAddon(name: 'Olives', price: 2.0)],
      ));
      expect(service.cartItems.length, 2);
      service.dispose();
    });

    test('addItem does NOT exceed maxCartItems limit', () {
      final service = PosService();
      for (int i = 0; i < PosService.maxCartItems + 10; i++) {
        service.addItem(
            PosCartItem(productId: 'p_$i', name: 'Item $i', price: 1.0));
      }
      expect(service.cartItems.length, PosService.maxCartItems);
      service.dispose();
    });

    test('clearCart resets all state to initial defaults', () {
      final service = PosService();
      service.addItem(PosCartItem(productId: 'p1', name: 'Burger', price: 15.0));
      service.setOrderDiscount(10.0);
      service.setOrderNotes('Extra spicy');
      service.clearCart();
      expect(service.isEmpty, isTrue);
      expect(service.orderDiscount, 0.0);
      expect(service.orderNotes, '');
      expect(service.selectedTableId, isNull);
      service.dispose();
    });

    test('applyNonChargeableOrder sets 100% discount and audit notes', () {
      final service = PosService();
      service.applyNonChargeableOrder(
          reason: 'Staff meal', authorizedBy: 'MGR-01');
      expect(service.orderDiscount, 100.0);
      expect(service.orderNotes, contains('[COMPLIMENTARY/NC]'));
      expect(service.orderNotes, contains('MGR-01'));
      service.dispose();
    });
  });

  // ─────────────────────────────────────────────────────────────
  // 15. VALIDATE CART – PRE-SUBMISSION SAFETY CHECKS
  // ─────────────────────────────────────────────────────────────
  group('15. PosService.validateCart – Input Safety', () {
    test('Empty cart returns validation error', () {
      final service = PosService();
      final error = service.validateCart();
      expect(error, isNotNull);
      expect(error!.toLowerCase(), contains('cart'));
      service.dispose();
    });

    test('Dine-In without table returns validation error', () {
      final service = PosService();
      service.setOrderType(PosOrderType.dineIn);
      service
          .addItem(PosCartItem(productId: 'p1', name: 'Pasta', price: 20.0));
      final error = service.validateCart();
      expect(error, isNotNull);
      expect(error!.toLowerCase(), contains('table'));
      service.dispose();
    });

    test('Delivery without phone returns validation error', () {
      final service = PosService();
      service.setOrderType(PosOrderType.delivery);
      service
          .addItem(PosCartItem(productId: 'p1', name: 'Pasta', price: 20.0));
      service.setDeliveryDetails(address: '123 Main St');
      final error = service.validateCart();
      expect(error, isNotNull);
      expect(error!.toLowerCase(), contains('phone'));
      service.dispose();
    });

    test('Delivery without address returns validation error', () {
      final service = PosService();
      service.setOrderType(PosOrderType.delivery);
      service
          .addItem(PosCartItem(productId: 'p1', name: 'Pasta', price: 20.0));
      service.setCustomer('Ali', phone: '+97433112233');
      final error = service.validateCart();
      expect(error, isNotNull);
      expect(error!.toLowerCase(), contains('address'));
      service.dispose();
    });

    test('Valid takeaway cart passes validation', () {
      final service = PosService();
      service.setOrderType(PosOrderType.takeaway);
      service
          .addItem(PosCartItem(productId: 'p1', name: 'Pasta', price: 20.0));
      final error = service.validateCart();
      expect(error, isNull);
      service.dispose();
    });

    test('Appointment order without phone returns validation error', () {
      final service = PosService();
      service.setOrderType(PosOrderType.appointment);
      service.addItem(
          PosCartItem(productId: 'p1', name: 'Service', price: 100.0));
      final error = service.validateCart();
      expect(error, isNotNull);
      expect(error!.toLowerCase(), contains('phone'));
      service.dispose();
    });
  });
}

// ─────────────────────────────────────────────────────────────
// HELPERS
// ─────────────────────────────────────────────────────────────

class _FakeActor {
  final String id;
  _FakeActor(this.id);
}

/// Lightweight UserScopeService stub for RBAC tests.
class _FakeUserScope implements UserScopeService {
  @override
  final String role;
  final bool _isSuperAdmin;
  final bool _isDevAdmin;

  _FakeUserScope({
    required this.role,
    bool isSuperAdmin = false,
    bool isDevAdmin = false,
  })  : _isSuperAdmin = isSuperAdmin,
        _isDevAdmin = isDevAdmin;

  @override
  bool get isSuperAdmin => _isSuperAdmin;
  @override
  bool get isDevAdmin => _isDevAdmin;
  @override
  List<String> get branchIds => [];
  @override
  String get userIdentifier => 'fake_user';
  @override
  String get userEmail => 'fake@example.com';
  @override
  String get staffDocumentId => 'staff_fake';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
