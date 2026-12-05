import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_money.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_register_service.dart';

void main() {
  group('PosMoney Exact Decimal & Banker\'s Rounding Engine', () {
    test('Half-Even (Banker\'s Rounding) on 2-decimal currencies (QAR/USD)', () {
      // 2.5 rounded to even integer is 2, 3.5 rounded to even integer is 4
      final m1 = PosMoney.fromDouble(2.005, decimalPlaces: 2); // 200.5 -> 200 (even)
      expect(m1.minorUnits, 200);
      expect(m1.toDouble(), 2.00);

      final m2 = PosMoney.fromDouble(2.015, decimalPlaces: 2); // 201.5 -> 202 (even)
      expect(m2.minorUnits, 202);
      expect(m2.toDouble(), 2.02);
    });

    test('3-decimal currency support (KWD/BHD/OMR)', () {
      final kwd = PosMoney.fromDouble(15.255, decimalPlaces: 3);
      expect(kwd.minorUnits, 15255);
      expect(kwd.toFormattedString(), '15.255');
    });

    test('Eliminates IEEE 754 floating point errors (0.1 + 0.2 == 0.3)', () {
      final a = PosMoney.fromDouble(0.10);
      final b = PosMoney.fromDouble(0.20);
      final sum = a + b;
      expect(sum.toDouble(), 0.30);
      expect(sum.minorUnits, 30);
    });

    test('splitEqually distributes without losing minor units (Largest Remainder)', () {
      // $100.00 split 3 ways: 33.34, 33.33, 33.33 -> sum = 100.00
      final total = PosMoney.fromDouble(100.00);
      final splits = PosMoney.splitEqually(total, 3);
      expect(splits.length, 3);
      expect(splits[0].toDouble(), 33.34);
      expect(splits[1].toDouble(), 33.33);
      expect(splits[2].toDouble(), 33.33);

      final sumUnits = splits.fold<int>(0, (acc, s) => acc + s.minorUnits);
      expect(sumUnits, total.minorUnits);
    });

    test('splitProRata distributes fees and taxes with exact sum conservation', () {
      final fee = PosMoney.fromDouble(10.00);
      final shares = [
        PosMoney.fromDouble(20.00),
        PosMoney.fromDouble(30.00),
        PosMoney.fromDouble(50.00),
      ];
      final splitFees = PosMoney.splitProRata(feeToDistribute: fee, shareAmounts: shares);
      expect(splitFees.length, 3);
      expect(splitFees[0].toDouble(), 2.00);
      expect(splitFees[1].toDouble(), 3.00);
      expect(splitFees[2].toDouble(), 5.00);

      final sumFee = splitFees.fold<int>(0, (acc, s) => acc + s.minorUnits);
      expect(sumFee, fee.minorUnits);
    });
  });

  group('PosOrderLifecycle Multi-Tender & Partial Payment', () {
    test('identifies partially paid orders correctly', () {
      final partialOrder = {
        'totalAmount': 100.00,
        'paidAmount': 40.00,
        'status': 'preparing',
      };
      expect(PosOrderLifecycle.paymentStatusFromData(partialOrder), PosOrderLifecycle.paymentPartial);
      expect(PosOrderLifecycle.isPartiallyPaid(partialOrder), isTrue);
      expect(PosOrderLifecycle.isPaymentCaptured(partialOrder), isFalse);
      expect(PosOrderLifecycle.outstandingAmount(partialOrder), 60.00);
    });

    test('tenderBreakdownFromData calculates method sums accurately', () {
      final order = {
        'tenders': [
          {'method': 'card', 'appliedAmount': 50.00},
          {'method': 'cash', 'appliedAmount': 30.00},
          {'method': 'cash', 'appliedAmount': 20.00},
        ],
      };
      final breakdown = PosOrderLifecycle.tenderBreakdownFromData(order);
      expect(breakdown['card'], 50.00);
      expect(breakdown['cash'], 50.00);
      expect(breakdown['online'], 0.00);
    });

    test('createVoidAuditLog generates structured immutable audit entry', () {
      final item = {
        'lineId': 'item_line_101',
        'name': 'Crispy Chicken',
        'price': 25.00,
        'quantity': 2,
        'total': 50.00,
      };
      final audit = PosOrderLifecycle.createVoidAuditLog(
        orderId: 'ord_123',
        branchId: 'br_doha',
        item: item,
        reasonCode: 'customer_change_mind',
        managerPinAuthorizedBy: 'MGR-9901',
        cashierId: 'CSH-102',
        wasteTracked: true,
      );
      expect(audit['orderId'], 'ord_123');
      expect(audit['authorizedByManager'], 'MGR-9901');
      expect(audit['reasonCode'], 'customer_change_mind');
      expect(audit['itemTotal'], 50.00);
      expect(audit['type'], 'post_kot_item_void');
    });
  });

  group('PosRegisterSession & Cash Movements', () {
    test('calculatedExpectedCash uses full Petpooja cash balancing formula', () {
      // Float(500) + CashSales(1200) + PaidIns(100) - Drops(800) - PaidOuts(50) - Refunds(30) = 920
      final session = PosRegisterSession(
        id: 'sess_1',
        branchIds: ['branch_1'],
        openedBy: 'cashier_1',
        openingBalance: 500.00,
        openedAt: DateTime.now(),
        totalCashSales: 1200.00,
        totalPaidIns: 100.00,
        totalCashDrops: 800.00,
        totalPaidOuts: 50.00,
        totalRefunds: 30.00,
      );
      expect(session.calculatedExpectedCash, 920.00);
    });

    test('PosCashMovement serializes and deserializes correctly', () {
      final now = DateTime.now();
      final movement = PosCashMovement(
        id: 'mov_1',
        registerSessionId: 'sess_1',
        branchId: 'br_1',
        type: 'cash_drop',
        amount: 350.00,
        reason: 'Midday Safe Drop',
        category: 'bank_drop',
        performedBy: 'cashier_1',
        approvedByManager: 'MGR-01',
        timestamp: now,
      );
      final map = movement.toMap();
      expect(map['type'], 'cash_drop');
      expect(map['amount'], 350.00);
      expect(map['approvedByManager'], 'MGR-01');
    });
  });

  group('PosCartItem & PosModels Fixed-Point Calculations', () {
    test('PosCartItem calculates unit gross price and subtotal without floating-point drift', () {
      final item = PosCartItem(
        productId: 'item_1',
        name: 'Special Biryani',
        price: 19.99,
        quantity: 3,
        discountPercent: 15.0,
        addons: [
          PosAddon(name: 'Extra Raita', price: 1.50, count: 2), // 3.00
          PosAddon(name: 'Salad', price: 2.25, count: 1),       // 2.25
        ],
      );

      // unitAddonsPrice = 1.50*2 + 2.25 = 5.25
      expect(item.unitAddonsPrice, 5.25);
      // unitGrossPrice = 19.99 + 5.25 = 25.24
      expect(item.unitGrossPrice, 25.24);
      // grossTotal = 25.24 * 3 = 75.72
      // discount = 75.72 * 0.15 = 11.358 -> Banker's rounded to 11.36
      // subtotal = 75.72 - 11.36 = 64.36
      expect(item.subtotal, 64.36);
    });

    test('PosAddon totalPrice computes without floating precision drift', () {
      final addon = PosAddon(name: 'Cheese', price: 0.70, count: 3);
      // 0.70 * 3 in raw IEEE-754 is 2.0999999999999996
      // PosMoney ensures exactly 2.10
      expect(addon.totalPrice, 2.10);
    });

    test('PosPayment appliedAmount handles exact clamped difference', () {
      final payment = PosPayment(
        method: 'cash',
        amount: 50.00,
        change: 12.35,
      );
      // 50.00 - 12.35 = 37.65
      expect(payment.appliedAmount, 37.65);
    });
  });
}
