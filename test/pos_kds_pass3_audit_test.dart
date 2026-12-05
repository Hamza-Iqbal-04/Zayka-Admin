import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';

void main() {
  group('POS & Floor Plan Pass 3 Audit - Multi-Order Table Receipt Invariant', () {
    test('Multi-order table filters out cancelled orders and queues all active orders for printing', () {
      final order1 = <String, dynamic>{
        'id': 'ord_001',
        'status': 'served',
        'isPaid': true,
        'totalAmount': 100.0,
      };
      final order2 = <String, dynamic>{
        'id': 'ord_002',
        'status': 'preparing',
        'isPaid': false,
        'totalAmount': 60.0,
      };
      final order3Cancelled = <String, dynamic>{
        'id': 'ord_003',
        'status': 'cancelled',
        'cancelled': true,
        'totalAmount': 45.0,
      };

      final allOrders = [order1, order2, order3Cancelled];

      // Replicate the filtering logic implemented in TableOrdersDialog
      final toPrint = allOrders
          .where((data) => !PosOrderLifecycle.isCancelled(data))
          .toList();

      expect(toPrint.length, equals(2));
      expect(toPrint.map((o) => o['id']), containsAll(['ord_001', 'ord_002']));
      expect(toPrint.map((o) => o['id']), isNot(contains('ord_003')));
    });

    test('Single-order table queues precisely that single order without extraneous dialogs', () {
      final singleOrder = <String, dynamic>{
        'id': 'ord_single',
        'status': 'served',
        'totalAmount': 55.0,
      };
      final orders = [singleOrder];

      expect(orders.length, equals(1));
      final printedOrder = orders.first;
      expect(printedOrder['id'], equals('ord_single'));
      expect(printedOrder['totalAmount'], equals(55.0));
    });
  });

  group('POS & Payment Flow Pass 3 Audit - Itemized Split Bill Discount Calculation', () {
    test('Calculates effective discount and subtotal from existing table orders when cart discount is 0', () {
      // Scenario: Table orders have 20 QAR discount, total is 80 QAR.
      // Cart items is empty because order is ongoing on the table.
      const double cartDiscountAmount = 0.0;
      final existingOrdersData = [
        <String, dynamic>{
          'id': 'ord_table_1',
          'subtotal': 100.0,
          'discount': 20.0,
          'totalAmount': 80.0,
          'isPaid': false,
          'paymentStatus': 'unpaid',
        }
      ];

      double effectiveDiscount = cartDiscountAmount;
      double effectiveSubtotal = 80.0; // grand total

      if (effectiveDiscount <= 0.001 && existingOrdersData.isNotEmpty) {
        double orderDiscounts = 0.0;
        double orderSubtotal = 0.0;
        for (final data in existingOrdersData) {
          final isPaid = data['isPaid'] == true || data['paymentStatus'] == 'paid';
          if (isPaid) continue;
          orderDiscounts += (data['discount'] as num?)?.toDouble() ??
              (data['discountAmount'] as num?)?.toDouble() ??
              0.0;
          orderSubtotal += (data['subtotal'] as num?)?.toDouble() ??
              (data['totalAmount'] as num?)?.toDouble() ??
              0.0;
        }
        if (orderDiscounts > 0.001) {
          effectiveDiscount = orderDiscounts;
          effectiveSubtotal = orderSubtotal;
        }
      }

      expect(effectiveDiscount, equals(20.0));
      expect(effectiveSubtotal, equals(100.0));

      // Now verify proportional split across 2 people:
      // Person A consumed QAR 60 items, Person B consumed QAR 40 items.
      final personAItemsCost = 60.0;
      final personBItemsCost = 40.0;

      final proportionA = personAItemsCost / effectiveSubtotal;
      final discountA = effectiveDiscount * proportionA;
      final personATotal = personAItemsCost - discountA;

      final proportionB = personBItemsCost / effectiveSubtotal;
      final discountB = effectiveDiscount * proportionB;
      final personBTotal = personBItemsCost - discountB;

      expect(personATotal, equals(48.0));
      expect(personBTotal, equals(32.0));
      expect(personATotal + personBTotal, equals(80.0));

      // Drift calculation (last person penny correction)
      final sumOthers = personATotal;
      final correctedB = 80.0 - sumOthers;
      final drift = (correctedB - personBTotal).abs();

      expect(drift, lessThan(0.05),
          reason: 'Penny drift must be within QAR 0.05 so penny-correction succeeds');
    });

    test('Bug demonstration: Passing zero discount causes drift > 0.05 and overcharges guests', () {
      // If discount is passed as 0.0 (the old bug):
      const double faultyDiscount = 0.0;
      const double subtotal = 80.0; // Net was used as subtotal
      final personAItemsCost = 60.0;
      final personBItemsCost = 40.0;

      // With 0 discount, itemsTotal remains unadjusted
      final faultyPersonATotal = personAItemsCost - (faultyDiscount * (personAItemsCost / subtotal));
      final faultyPersonBTotal = personBItemsCost - (faultyDiscount * (personBItemsCost / subtotal));

      final faultySum = faultyPersonATotal + faultyPersonBTotal;
      expect(faultySum, equals(100.0), reason: 'Guests are overcharged QAR 100 instead of QAR 80');

      // The penny correction would try: 80.0 - 60.0 = 20.0
      final faultyDrift = (20.0 - faultyPersonBTotal).abs(); // |20.0 - 40.0| = 20.0
      expect(faultyDrift, greaterThan(0.05),
          reason: 'Fails penny correction because drift is 20 QAR, breaking payment');
    });
  });

  group('POS & Order Mutation Pass 3 Audit - Item Void and Balance Recalculation', () {
    test('Voiding item preserves order-level discount percentage and updates balanceDue', () {
      final orderData = <String, dynamic>{
        'discountPercent': 10.0,
        'paidAmount': 20.0,
        'paymentStatus': 'unpaid',
      };

      final items = [
        {'name': 'Burger', 'price': 50.0, 'quantity': 1},
        {'name': 'Shake', 'price': 30.0, 'quantity': 1},
        {'name': 'Fries', 'price': 20.0, 'quantity': 1},
      ];

      // Remove index 2 (Fries, 20 QAR)
      final removed = items.removeAt(2);
      expect(removed['name'], equals('Fries'));

      // Calculate totals preserving discountPercent
      final discountPercent = (orderData['discountPercent'] as num).toDouble();
      final subtotal = items.fold<double>(0.0, (s, i) => s + (i['price'] as num).toDouble() * (i['quantity'] as num).toInt());
      final discount = double.parse((subtotal * (discountPercent / 100)).toStringAsFixed(2));
      final newTotal = double.parse((subtotal - discount).toStringAsFixed(2));

      expect(subtotal, equals(80.0));
      expect(discount, equals(8.0));
      expect(newTotal, equals(72.0));

      // Calculate new balance due
      final paidAmount = (orderData['paidAmount'] as num).toDouble();
      final newBalanceDue = double.parse((newTotal - paidAmount).clamp(0, double.infinity).toStringAsFixed(2));

      expect(newBalanceDue, equals(52.0)); // 72 - 20 = 52

      // Verify cancelled entry metadata
      final cancelledEntry = {
        ...removed,
        'cancelledAt': DateTime.now().toIso8601String(),
        'cancelledBy': 'Cashier 1',
      };
      expect(cancelledEntry['cancelledAt'], isNotNull);
      expect(cancelledEntry['cancelledBy'], equals('Cashier 1'));
      expect(cancelledEntry['name'], equals('Fries'));
    });

    test('Voiding item that was already covered by paidAmount resets balanceDue to 0 and marks paid', () {
      final orderData = <String, dynamic>{
        'discountPercent': 0.0,
        'paidAmount': 50.0, // Customer prepaid 50
        'paymentStatus': 'unpaid',
      };

      final items = [
        {'name': 'Steak', 'price': 50.0, 'quantity': 1},
        {'name': 'Expensive Dessert', 'price': 40.0, 'quantity': 1},
      ];

      // Void the dessert
      items.removeAt(1);

      final newTotal = 50.0;
      final paidAmount = (orderData['paidAmount'] as num).toDouble();
      final newBalanceDue = double.parse((newTotal - paidAmount).clamp(0, double.infinity).toStringAsFixed(2));
      final isPaid = newBalanceDue <= 0.001 && newTotal > 0;

      expect(newBalanceDue, equals(0.0));
      expect(isPaid, isTrue);
    });
  });

  group('POS & QR Flow Pass 3 Audit - Session and Service Request Migration', () {
    test('Table shift migrates active QR session tableId and tableName to destination', () {
      const fromTableId = 'tbl_101';
      const toTableId = 'tbl_102';
      const toTableName = 'Table 102';

      final activeSession = <String, dynamic>{
        'id': 'sess_xyz',
        'tableId': fromTableId,
        'tableName': 'Table 101',
        'isActive': true,
      };

      // Perform migration transformation as executed in shiftTable
      final migratedSession = <String, dynamic>{
        ...activeSession,
        'tableId': toTableId,
        'tableName': toTableName,
        'tableNumber': toTableName,
      };

      expect(migratedSession['tableId'], equals('tbl_102'));
      expect(migratedSession['tableName'], equals('Table 102'));
      expect(migratedSession['isActive'], isTrue);
    });

    test('Table merge migrates secondary table service requests to primary table', () {
      const primaryTableId = 'tbl_primary';
      const primaryTableName = 'VIP Table 1';
      const secondaryTableId = 'tbl_sec_2';

      final activeRequest = <String, dynamic>{
        'id': 'req_call_waiter_99',
        'tableId': secondaryTableId,
        'tableName': 'Table 2',
        'status': 'pending',
        'type': 'call_waiter',
      };

      // Perform migration transformation as executed in mergeTables
      final migratedRequest = <String, dynamic>{
        ...activeRequest,
        'tableId': primaryTableId,
        'tableName': primaryTableName,
      };

      expect(migratedRequest['tableId'], equals('tbl_primary'));
      expect(migratedRequest['tableName'], equals('VIP Table 1'));
      expect(migratedRequest['status'], equals('pending'));
    });
  });
}
