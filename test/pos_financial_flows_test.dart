import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/pos_money.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_register_service.dart';

void main() {
  group('PosMoney Math & Precision', () {
    test('split equally with remainder distributes pennies correctly with zero loss', () {
      final total = PosMoney.fromDouble(10.00);
      final shares = PosMoney.splitEqually(total, 3);
      expect(shares.length, 3);
      final sum = shares.fold<int>(0, (s, m) => s + m.minorUnits);
      expect(sum, 1000); // 10.00 exact total preserved
      expect(shares[0].minorUnits, 334);
      expect(shares[1].minorUnits, 333);
      expect(shares[2].minorUnits, 333);
    });

    test('3-decimal currency (KWD) preserves all digits and scale', () {
      final price = PosMoney.fromDouble(1.250, decimalPlaces: 3);
      expect(price.toDouble(), 1.250);
      expect(price.toFormattedString(), '1.250');
      expect(price.minorUnits, 1250);
    });

    test('global decimal places switch dynamically', () {
      PosMoney.setGlobalDecimalPlaces(3);
      expect(PosMoney.globalDecimalPlaces, 3);
      final kwd = PosMoney.fromDouble(2.555);
      expect(kwd.decimalPlaces, 3);
      expect(kwd.toDouble(), 2.555);

      // Restore to standard 2 decimals
      PosMoney.setGlobalDecimalPlaces(2);
      expect(PosMoney.globalDecimalPlaces, 2);
      final qar = PosMoney.fromDouble(2.55);
      expect(qar.decimalPlaces, 2);
      expect(qar.toDouble(), 2.55);
    });

    test('pro-rata split preserves total exactly without penny loss', () {
      final fee = PosMoney.fromDouble(7.00);
      final shares = [
        PosMoney.fromDouble(30.00),
        PosMoney.fromDouble(20.00),
        PosMoney.fromDouble(50.00),
      ];
      final distributed = PosMoney.splitProRata(
        feeToDistribute: fee,
        shareAmounts: shares,
      );
      final sum = distributed.fold<int>(0, (s, m) => s + m.minorUnits);
      expect(sum, 700);
    });
  });

  group('AppConstants Currency Detection', () {
    test('resolves decimal places for Middle Eastern and global currencies', () {
      expect(AppConstants.decimalPlacesForCurrency('KWD'), 3);
      expect(AppConstants.decimalPlacesForCurrency('BHD'), 3);
      expect(AppConstants.decimalPlacesForCurrency('OMR'), 3);
      expect(AppConstants.decimalPlacesForCurrency('QAR'), 2);
      expect(AppConstants.decimalPlacesForCurrency('SAR'), 2);
      expect(AppConstants.decimalPlacesForCurrency('AED'), 2);
      expect(AppConstants.decimalPlacesForCurrency('USD'), 2);
      expect(AppConstants.decimalPlacesForCurrency('JPY'), 0);
      expect(AppConstants.decimalPlacesForCurrency(null), 2);
      expect(AppConstants.decimalPlacesForCurrency(''), 2);
    });
  });

  group('PosCartItem Clamping & Validation', () {
    test('quantity is clamped to 1..9999', () {
      final itemZero = PosCartItem(
        productId: 'burger',
        name: 'Burger',
        price: 25.0,
        quantity: 0,
      );
      expect(itemZero.quantity, 1);

      final itemNegative = PosCartItem(
        productId: 'burger',
        name: 'Burger',
        price: 25.0,
        quantity: -10,
      );
      expect(itemNegative.quantity, 1);

      itemZero.quantity = 0;
      expect(itemZero.quantity, 1);

      itemZero.quantity = 100000;
      expect(itemZero.quantity, 9999);
    });

    test('discount percent is clamped to 0.0..100.0', () {
      final itemExcess = PosCartItem(
        productId: 'fries',
        name: 'Fries',
        price: 15.0,
        discountPercent: 120.0,
      );
      expect(itemExcess.discountPercent, 100.0);

      final itemNeg = PosCartItem(
        productId: 'fries',
        name: 'Fries',
        price: 15.0,
        discountPercent: -5.0,
      );
      expect(itemNeg.discountPercent, 0.0);

      itemNeg.discountPercent = 150.0;
      expect(itemNeg.discountPercent, 100.0);
    });

    test('lineId is unique across rapid invocations', () {
      final ids = <String>{};
      for (var i = 0; i < 50; i++) {
        final item = PosCartItem(
          productId: 'item_1',
          name: 'Item 1',
          price: 10.0,
        );
        ids.add(item.lineId);
      }
      expect(ids.length, 50);
    });
  });

  group('PosCartItem Tax Math', () {
    test('5% VAT inclusive extraction', () {
      // 105 total inclusive of 5% tax -> preTax = 100, tax = 5
      final item = PosCartItem(
        productId: 'meal',
        name: 'Meal',
        price: 105.0,
        quantity: 1,
        taxPercent: 5.0,
        taxLabel: 'VAT',
        isTaxInclusive: true,
      );
      expect(item.unitTaxAmount, closeTo(5.0, 0.01));
      expect(item.lineTaxAmount, closeTo(5.0, 0.01));
      expect(item.subtotal, closeTo(105.0, 0.01));
    });

    test('5% VAT exclusive addition', () {
      // 100 base + 5% exclusive tax -> lineTax = 5
      final item = PosCartItem(
        productId: 'meal',
        name: 'Meal',
        price: 100.0,
        quantity: 2,
        taxPercent: 5.0,
        taxLabel: 'VAT',
        isTaxInclusive: false,
      );
      expect(item.unitTaxAmount, closeTo(5.0, 0.01));
      expect(item.lineTaxAmount, closeTo(10.0, 0.01));
      expect(item.subtotal, closeTo(200.0, 0.01));
    });
  });

  group('PosRegisterSession Variance Severity', () {
    test('evaluates variance severity according to thresholds', () {
      final session = PosRegisterSession(
        id: 'session_1',
        branchIds: ['branch_1'],
        openedBy: 'cashier_1',
        openingBalance: 500.0,
        openedAt: DateTime.now(),
        closingBalance: 502.0,
        expectedBalance: 500.0,
      );
      expect(session.variance, 2.0);
      expect(session.varianceSeverity(acceptableThreshold: 5.0), 'ok');

      final sessionWarn = PosRegisterSession(
        id: 'session_2',
        branchIds: ['branch_1'],
        openedBy: 'cashier_1',
        openingBalance: 500.0,
        openedAt: DateTime.now(),
        closingBalance: 485.0,
        expectedBalance: 500.0,
      );
      expect(sessionWarn.variance, -15.0);
      expect(sessionWarn.varianceSeverity(acceptableThreshold: 5.0), 'warning');

      final sessionCrit = PosRegisterSession(
        id: 'session_3',
        branchIds: ['branch_1'],
        openedBy: 'cashier_1',
        openingBalance: 500.0,
        openedAt: DateTime.now(),
        closingBalance: 400.0,
        expectedBalance: 500.0,
      );
      expect(sessionCrit.variance, -100.0);
      expect(sessionCrit.varianceSeverity(acceptableThreshold: 5.0), 'critical');
    });
  });
}
