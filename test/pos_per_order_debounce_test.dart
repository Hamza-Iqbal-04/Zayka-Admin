import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:mdd/services/print/printer_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PosService Per-Order Debounce and Concurrency Tests', () {
    late PosService pos;

    setUp(() {
      pos = PosService();
    });

    tearDown(() {
      pos.dispose();
    });

    test('Initial POS state has isBusy == false and empty background tracking sets', () {
      expect(pos.isBusy, isFalse);
      expect(pos.activeBackgroundOrderIdsForTesting, isEmpty);
      expect(pos.activeBackgroundTableIdsForTesting, isEmpty);
    });

    test('Subsequent new order is NOT locked while previous order synchronizes in background', () {
      // Simulate Order 2 background submission starting
      const order2Id = 'order_2_syncing_in_background';
      pos.simulateBackgroundOrderSyncStart(order2Id);

      expect(pos.activeBackgroundOrderIdsForTesting.contains(order2Id), isTrue);

      // Cashier starts Order 3 (a new walk-in / takeaway order)
      pos.addItem(
        PosCartItem(
          productId: 'item_cold_coffee',
          name: 'Cold Coffee',
          price: 15.0,
          quantity: 2,
        ),
      );

      // Verify that the new order's POS interface is NOT busy!
      // The payment dialog can open and the cashier is completely unblocked.
      expect(pos.isBusy, isFalse);
      expect(pos.itemCount, 2);
      expect(pos.total, 30.0);

      // Order 2 finishes background write
      pos.simulateBackgroundOrderSyncEnd(order2Id);
      expect(pos.activeBackgroundOrderIdsForTesting.contains(order2Id), isFalse);
      expect(pos.isBusy, isFalse);
    });

    test('Appending to the SAME order is safely debounced while it is synchronizing', () {
      const order2Id = 'order_2_syncing_in_background';
      pos.simulateBackgroundOrderSyncStart(order2Id);

      // Attempting to append to or check out the exact same order that is already synchronizing
      pos.setExistingOrderIdForTesting(order2Id);

      // For this specific order, isBusy evaluates to true, preventing double-processing
      expect(pos.isBusy, isTrue);

      // Once that order's synchronization completes, it unlocks
      pos.simulateBackgroundOrderSyncEnd(order2Id);
      expect(pos.isBusy, isFalse);
    });

    test('Dine-in table is safely debounced while that specific table is synchronizing', () {
      const table4Id = 'table_4_ground_floor';
      pos.simulateBackgroundTableSyncStart(table4Id);

      // A different table (Table 7) is NOT blocked
      pos.selectTable('table_7_ground_floor', 'Table 7');
      expect(pos.isBusy, isFalse);

      // Selecting the table currently synchronizing is safely guarded
      pos.selectTable(table4Id, 'Table 4');
      expect(pos.isBusy, isTrue);

      // Once table 4 sync finishes, it unlocks
      pos.simulateBackgroundTableSyncEnd(table4Id);
      expect(pos.isBusy, isFalse);
    });

    test('reset() clears active background sets and unlocks POS', () {
      pos.simulateBackgroundOrderSyncStart('order_stuck_id');
      pos.simulateBackgroundTableSyncStart('table_stuck_id');
      pos.setExistingOrderIdForTesting('order_stuck_id');
      expect(pos.isBusy, isTrue);

      pos.reset();

      expect(pos.isBusy, isFalse);
      expect(pos.activeBackgroundOrderIdsForTesting, isEmpty);
      expect(pos.activeBackgroundTableIdsForTesting, isEmpty);
      expect(pos.existingOrderId, isNull);
    });
  });

  group('PrinterConfigService Auto-Print & Silent Configuration', () {
    test('PrinterConfigService default triggers reflect auto-print settings', () {
      final config = PrinterConfigService.instance;
      // Default autoPrintReceiptOnPayment is true
      expect(config.autoPrintReceiptOnPayment, isTrue);
    });
  });
}
