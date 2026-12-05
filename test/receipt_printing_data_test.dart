import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/PrintingService.dart';

void main() {
  group('PrintingService receipt data extraction', () {
    test('standard single cash payment with metadata', () {
      final order = <String, dynamic>{
        'dailyOrderNumber': '12',
        'tableName': 'T-4',
        'Order_type': 'dine_in',
        'guestCount': 3,
        'registerSessionId': 'POS-01',
        'subtotal': 100.0,
        'taxAmount': 5.0,
        'taxPercent': 5.0,
        'totalAmount': 105.0,
        'amountPaid': 110.0,
        'paymentChange': 5.0,
        'paymentMethod': 'cash',
        'items': [
          {'name': 'Burger', 'quantity': 2, 'price': 50.0, 'total': 100.0}
        ],
        'payments': [
          {
            'method': 'cash',
            'amount': 110.0,
            'appliedAmount': 105.0,
            'change': 5.0,
            'label': 'Main Customer'
          }
        ],
      };

      final summary = PrintingService.buildReceiptSummaryForTesting(
        order: order,
        orderId: 'ORD_1001',
      );

      expect(summary['tokenNumber'], '12');
      expect(summary['guestCount'], '3');
      expect(summary['registerSessionId'], 'POS-01');
      expect(summary['taxAmount'], 5.0);
      expect(summary['taxPercent'], 5.0);
      expect(summary['isSplitBill'], isFalse);
      expect(summary['hasWalletPayment'], isFalse);
      expect(summary['payments'], hasLength(1));
      expect(summary['payments'][0]['amount'], 110.0);
      expect(summary['payments'][0]['appliedAmount'], 105.0);
      expect(summary['payments'][0]['change'], 5.0);
    });

    test('wallet payment extracts points and flags wallet usage', () {
      final order = <String, dynamic>{
        'subtotal': 80.0,
        'totalAmount': 80.0,
        'amountPaid': 80.0,
        'paymentMethod': 'wallet_points',
        'walletPoints': 160,
        'items': [
          {'name': 'Club Sandwich', 'quantity': 2, 'price': 40.0, 'total': 80.0}
        ],
        'payments': [
          {
            'method': 'wallet_points',
            'amount': 80.0,
            'appliedAmount': 80.0,
            'walletPoints': 160,
            'walletAccountId': 'WAL_999',
            'label': 'Loyalty Wallet'
          }
        ],
      };

      final summary = PrintingService.buildReceiptSummaryForTesting(
        order: order,
        orderId: 'ORD_1002',
      );

      expect(summary['hasWalletPayment'], isTrue);
      expect(summary['totalWalletPoints'], 160);
      expect(summary['payments'][0]['isWallet'], isTrue);
      expect(summary['payments'][0]['walletPoints'], 160);
      expect(summary['payments'][0]['method'], 'Wallet Points');
    });

    test('split bill by shares with multiple people and methods', () {
      final order = <String, dynamic>{
        'Order_type': 'dine_in',
        'subtotal': 150.0,
        'totalAmount': 150.0,
        'amountPaid': 160.0,
        'paymentChange': 10.0,
        'paymentMethod': 'split',
        'paymentMode': 'split_bill',
        'items': [
          {'name': 'Platter', 'quantity': 1, 'price': 150.0, 'total': 150.0}
        ],
        'payments': [
          {
            'method': 'cash',
            'label': 'Alice',
            'amount': 60.0,
            'appliedAmount': 50.0,
            'change': 10.0,
          },
          {
            'method': 'card',
            'label': 'Bob',
            'amount': 50.0,
            'appliedAmount': 50.0,
            'change': 0.0,
          },
          {
            'method': 'wallet_points',
            'label': 'Charlie Wallet',
            'amount': 50.0,
            'appliedAmount': 50.0,
            'change': 0.0,
            'walletPoints': 100,
          },
        ],
      };

      final summary = PrintingService.buildReceiptSummaryForTesting(
        order: order,
        orderId: 'ORD_1003',
      );

      expect(summary['isSplitBill'], isTrue);
      expect(summary['hasWalletPayment'], isTrue);
      expect(summary['totalWalletPoints'], 100);

      final payments = summary['payments'] as List<dynamic>;
      expect(payments, hasLength(3));

      expect(payments[0]['label'], 'Alice');
      expect(payments[0]['method'], 'Cash');
      expect(payments[0]['appliedAmount'], 50.0);
      expect(payments[0]['change'], 10.0);

      expect(payments[1]['label'], 'Bob');
      expect(payments[1]['method'], 'Card');
      expect(payments[1]['appliedAmount'], 50.0);

      expect(payments[2]['label'], 'Charlie Wallet');
      expect(payments[2]['isWallet'], isTrue);
      expect(payments[2]['walletPoints'], 100);
      expect(payments[2]['appliedAmount'], 50.0);
    });

    test('pay by dish (itemized split bill) links dishes to person and payment', () {
      final order = <String, dynamic>{
        'Order_type': 'dine_in',
        'subtotal': 110.0,
        'totalAmount': 110.0,
        'amountPaid': 110.0,
        'paymentMethod': 'split',
        'items': [
          {'name': 'Biryani', 'quantity': 1, 'price': 40.0, 'total': 40.0},
          {'name': 'Karahi', 'quantity': 1, 'price': 60.0, 'total': 60.0},
          {'name': 'Naan', 'quantity': 2, 'price': 5.0, 'total': 10.0},
        ],
        'itemAssignments': {
          'Alice': [
            {'name': 'Biryani', 'qty': 1, 'amount': 40.0},
            {'name': 'Naan', 'qty': 1, 'amount': 5.0, 'sharedBy': 2},
          ],
          'Bob': [
            {'name': 'Karahi', 'qty': 1, 'amount': 60.0},
            {'name': 'Naan', 'qty': 1, 'amount': 5.0, 'sharedBy': 2},
          ],
        },
        'payments': [
          {
            'method': 'cash',
            'label': 'Alice',
            'amount': 45.0,
            'appliedAmount': 45.0,
            'change': 0.0,
          },
          {
            'method': 'wallet_points',
            'label': 'Bob',
            'amount': 65.0,
            'appliedAmount': 65.0,
            'change': 0.0,
            'walletPoints': 130,
          },
        ],
      };

      final summary = PrintingService.buildReceiptSummaryForTesting(
        order: order,
        orderId: 'ORD_1004',
      );

      expect(summary['isSplitBill'], isTrue);
      final assignments = summary['itemAssignments'] as Map<String, dynamic>;
      expect(assignments.keys, containsAll(['Alice', 'Bob']));

      final alice = assignments['Alice'] as Map<String, dynamic>;
      expect(alice['personName'], 'Alice');
      expect(alice['total'], 45.0);
      expect(alice['paymentMethod'], 'Cash');
      expect(alice['paidAmount'], 45.0);
      expect(alice['lines'], hasLength(2));

      final bob = assignments['Bob'] as Map<String, dynamic>;
      expect(bob['personName'], 'Bob');
      expect(bob['total'], 65.0);
      expect(bob['isWallet'], isTrue);
      expect(bob['walletPoints'], 130);
      expect(bob['paidAmount'], 65.0);
      expect(bob['lines'], hasLength(2));
    });

    test('extracts itemAssignments nested inside payments list if root is omitted', () {
      final order = <String, dynamic>{
        'subtotal': 50.0,
        'totalAmount': 50.0,
        'amountPaid': 50.0,
        'paymentMethod': 'split',
        'payments': [
          {
            'method': 'cash',
            'label': 'Sarah',
            'amount': 50.0,
            'appliedAmount': 50.0,
            'itemAssignments': {
              'Sarah': [
                {'name': 'Pasta', 'qty': 1, 'amount': 50.0}
              ]
            }
          }
        ],
      };

      final summary = PrintingService.buildReceiptSummaryForTesting(
        order: order,
        orderId: 'ORD_1005',
      );

      final assignments = summary['itemAssignments'] as Map<String, dynamic>;
      expect(assignments, contains('Sarah'));
      expect(assignments['Sarah']['total'], 50.0);
      expect(assignments['Sarah']['paidAmount'], 50.0);
      expect(assignments['Sarah']['paymentMethod'], 'Cash');
    });
  });
}
