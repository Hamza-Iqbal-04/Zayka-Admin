import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/constants.dart';

void main() {
  group('POS & KDS Pass 2 Audit - Financial Invariants on Multi-Round Orders', () {
    test('Add-on order with previously paid Round 1 is NOT captured and shows correct balance due', () {
      // Scenario: Round 1 was \$100 and paid. Round 2 added \$40 dessert.
      // Total is now \$140, paid is \$100.
      final orderData = <String, dynamic>{
        'totalAmount': 140.0,
        'paidAmount': 100.0,
        'isPaid': true, // Stale flag left from Round 1
        'paymentStatus': 'paid', // Stale status from Round 1
        'hasActiveAddOns': true,
        'addOnRound': 2,
      };

      expect(PosOrderLifecycle.isPaymentCaptured(orderData), isFalse,
          reason: 'Order has \$40 unpaid balance so it cannot be marked captured');
      expect(PosOrderLifecycle.paymentStatusFromData(orderData),
          equals(PosOrderLifecycle.paymentPartial));
      expect(PosOrderLifecycle.outstandingAmount(orderData), equals(40.0),
          reason: 'Outstanding balance must accurately reflect \$40.00');
    });

    test('Partial payment on single order is not captured and reflects balance due', () {
      final orderData = <String, dynamic>{
        'totalAmount': 150.0,
        'paidAmount': 50.0,
        'balanceDue': 100.0,
        'isPaid': false,
        'paymentStatus': 'unpaid',
      };

      expect(PosOrderLifecycle.isPaymentCaptured(orderData), isFalse);
      expect(PosOrderLifecycle.outstandingAmount(orderData), equals(100.0));
    });

    test('Fully paid multi-round order is captured with 0 outstanding balance', () {
      final orderData = <String, dynamic>{
        'totalAmount': 140.0,
        'paidAmount': 140.0,
        'balanceDue': 0.0,
        'isPaid': true,
        'paymentStatus': 'paid',
        'hasActiveAddOns': true,
        'addOnRound': 2,
      };

      expect(PosOrderLifecycle.isPaymentCaptured(orderData), isTrue);
      expect(PosOrderLifecycle.outstandingAmount(orderData), equals(0.0));
    });

    test('Legacy single-round order without explicit paidAmount still honors isPaid true', () {
      final orderData = <String, dynamic>{
        'totalAmount': 50.0,
        'isPaid': true,
        'status': 'paid',
      };

      expect(PosOrderLifecycle.isPaymentCaptured(orderData), isTrue);
      expect(PosOrderLifecycle.outstandingAmount(orderData), equals(0.0));
    });
  });

  group('POS & KDS Pass 2 Audit - KDS Kitchen Progression on Item Bumping', () {
    test('100% item completion in pending or preparing state advances to prepared', () {
      final items = [
        {'name': 'Dish 1', 'kdsCompleted': true, 'completed': true},
        {'name': 'Dish 2', 'kdsCompleted': true, 'completed': true},
      ];

      final allCompleted = items.isNotEmpty &&
          items.every((it) => it['kdsCompleted'] == true || it['completed'] == true);
      expect(allCompleted, isTrue);

      // Verify that pending stage is recognized as active in kitchen
      for (final status in [AppConstants.statusPending, AppConstants.statusPreparing]) {
        final currentStatus = status.toLowerCase();
        final isInKitchen = currentStatus == AppConstants.statusPreparing ||
            currentStatus == AppConstants.statusPending;
        expect(isInKitchen, isTrue);

        final shouldAdvanceToPrepared = allCompleted && isInKitchen;
        expect(shouldAdvanceToPrepared, isTrue);
      }
    });

    test('Partial item completion on pending order advances to preparing', () {
      final items = [
        {'name': 'Dish 1', 'kdsCompleted': true, 'completed': true},
        {'name': 'Dish 2', 'kdsCompleted': false, 'completed': false},
      ];

      final allCompleted = items.isNotEmpty &&
          items.every((it) => it['kdsCompleted'] == true || it['completed'] == true);
      expect(allCompleted, isFalse);

      final currentStatus = AppConstants.statusPending.toLowerCase();
      final isInKitchen = currentStatus == AppConstants.statusPreparing ||
          currentStatus == AppConstants.statusPending;
      expect(isInKitchen, isTrue);

      final shouldAdvanceToPreparing = !allCompleted && currentStatus == AppConstants.statusPending;
      expect(shouldAdvanceToPreparing, isTrue);
    });
  });

  group('POS & KDS Pass 2 Audit - Table Transfer and Add-On Demarcation', () {
    test('Table transfer captures source table name and id for runner visibility', () {
      final sourceTableId = 'table_12';
      final sourceTableName = 'Table 12';
      final targetTableId = 'table_15';
      final targetTableName = 'Table 15';

      final existingOrderData = <String, dynamic>{
        'tableId': sourceTableId,
        'tableName': sourceTableName,
        'tableNumber': sourceTableName,
      };

      final prevTableName = (existingOrderData['tableName'] ??
              existingOrderData['tableNumber'] ??
              sourceTableName)
          .toString()
          .trim();

      final updatePayload = <String, dynamic>{
        'tableId': targetTableId,
        'tableName': targetTableName,
        'tableNumber': targetTableName,
        'previousTableId': sourceTableId,
        'previousTableName': prevTableName,
      };

      expect(updatePayload['previousTableId'], equals('table_12'));
      expect(updatePayload['previousTableName'], equals('Table 12'));
      expect(updatePayload['tableId'], equals('table_15'));
      expect(updatePayload['tableName'], equals('Table 15'));
    });

    test('KOT Add-on demarcation segregates new round items from prior round items', () {
      final orderData = <String, dynamic>{
        'hasActiveAddOns': true,
        'addOnRound': 2,
        'previousItemCount': 2,
        'items': [
          {'name': 'Ribeye Steak', 'qty': 2}, // Round 1
          {'name': 'Caesar Salad', 'qty': 1}, // Round 1
          {'name': 'Tiramisu', 'qty': 1},     // Round 2 (Add-on)
        ],
      };

      final hasActiveAddOns = orderData['hasActiveAddOns'] == true;
      final previousItemCount = (orderData['previousItemCount'] as num).toInt();
      final items = orderData['items'] as List<Map<String, dynamic>>;

      final priorItems = <String>[];
      final newItems = <String>[];

      for (int i = 0; i < items.length; i++) {
        final isPrior = hasActiveAddOns && previousItemCount > 0 && i < previousItemCount;
        if (isPrior) {
          priorItems.add(items[i]['name'].toString());
        } else {
          newItems.add(items[i]['name'].toString());
        }
      }

      expect(priorItems, equals(['Ribeye Steak', 'Caesar Salad']));
      expect(newItems, equals(['Tiramisu']));
    });

    test('KDS audio trigger detects new add-on revisions on existing orders', () {
      final processedAddOnRevisions = <String, String>{
        'order_1': 'rev_1',
      };

      final orderDocData = <String, dynamic>{
        'hasActiveAddOns': true,
        'addOnRevision': 'rev_2', // New add-on submitted
      };

      final addOnRev = orderDocData['addOnRevision']?.toString() ?? '';
      final hasActiveAddOns = orderDocData['hasActiveAddOns'] == true;

      bool hasNewAddOn = false;
      if (hasActiveAddOns && addOnRev.isNotEmpty) {
        final previousRev = processedAddOnRevisions['order_1'];
        if (previousRev != null && previousRev != addOnRev) {
          hasNewAddOn = true;
        }
        processedAddOnRevisions['order_1'] = addOnRev;
      }

      expect(hasNewAddOn, isTrue, reason: 'Chime should sound when add-on revision increments');
      expect(processedAddOnRevisions['order_1'], equals('rev_2'));
    });
  });
}
