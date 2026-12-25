import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';

void main() {
  group('Cash Drawer Tender Detection', () {
    test('full positive cash payment triggers drawer', () {
      final p = PosPayment(method: 'cash', amount: 50, appliedAmount: 50);
      expect(p.includesCash, isTrue);
      expect(p.totalCashAmount, 50.0);
    });

    test('zero-amount cash payment does NOT trigger drawer', () {
      final p = PosPayment(method: 'cash', amount: 0, appliedAmount: 0);
      expect(p.includesCash, isFalse);
      expect(p.totalCashAmount, 0.0);
    });

    test('split payment containing positive cash triggers drawer with cash leg total only', () {
      final p = PosPayment(
        method: 'split',
        amount: 100,
        appliedAmount: 100,
        splits: [
          PosPayment(method: 'card', amount: 60, appliedAmount: 60),
          PosPayment(method: 'cash', amount: 40, appliedAmount: 40),
        ],
      );
      expect(p.includesCash, isTrue);
      expect(p.totalCashAmount, 40.0);
    });

    test('split payment with zero cash leg does NOT trigger drawer', () {
      final p = PosPayment(
        method: 'split',
        amount: 100,
        appliedAmount: 100,
        splits: [
          PosPayment(method: 'card', amount: 100, appliedAmount: 100),
          PosPayment(method: 'cash', amount: 0, appliedAmount: 0),
        ],
      );
      expect(p.includesCash, isFalse);
      expect(p.totalCashAmount, 0.0);
    });

    test('card, online, and wallet-only payments do NOT trigger drawer', () {
      expect(
        PosPayment(method: 'card', amount: 25, appliedAmount: 25).includesCash,
        isFalse,
      );
      expect(
        PosPayment(method: 'online', amount: 25, appliedAmount: 25).includesCash,
        isFalse,
      );
      expect(
        PosPayment(method: 'wallet_points', amount: 25, appliedAmount: 25)
            .includesCash,
        isFalse,
      );
    });
  });

  group('Kiosk Partial Payment Guard', () {
    test('outstandingAmount does not under-collect when balanceDue is stale below total - paid', () {
      final kioskOrder = <String, dynamic>{
        'source': 'kiosk',
        'orderType': 'takeaway',
        'status': 'pending',
        'isPaid': false,
        'paymentStatus': 'unpaid',
        'totalAmount': 52.50,
        'paidAmount': 0.0,
        'balanceDue': 50.00, // stale/lower balanceDue would cause "partial payment" after paying 50!
      };

      expect(PosOrderLifecycle.outstandingAmount(kioskOrder), 52.50);
    });

    test('outstandingAmount returns exact remaining after legitimate partial payment', () {
      final kioskOrder = <String, dynamic>{
        'source': 'kiosk',
        'orderType': 'takeaway',
        'status': 'pending',
        'isPaid': false,
        'paymentStatus': 'partial',
        'totalAmount': 52.50,
        'paidAmount': 20.00,
        'balanceDue': 32.50,
      };

      expect(PosOrderLifecycle.outstandingAmount(kioskOrder), 32.50);
    });

    test('paymentStatusFromData returns paid when rounding leaves <= 0.01', () {
      final kioskOrder = <String, dynamic>{
        'source': 'kiosk',
        'orderType': 'takeaway',
        'status': 'preparing',
        'isPaid': true,
        'paymentStatus': 'paid',
        'totalAmount': 52.50,
        'paidAmount': 52.49,
        'balanceDue': 0.0,
      };

      expect(PosOrderLifecycle.isPaymentCaptured(kioskOrder), isTrue);
      expect(PosOrderLifecycle.isPartiallyPaid(kioskOrder), isFalse);
    });
  });
}
