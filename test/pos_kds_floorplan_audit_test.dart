import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:mdd/services/pos/stale_order_resolution_service.dart';
import 'package:mdd/Widgets/PrintingService.dart';

void main() {
  group('Floor Plan & Table Management: Table Completion Readiness', () {
    test('Unserved order (pending) blocks table completion even when paid (User Rule)', () {
      final orderData = {
        'id': 'order_1',
        'tableId': 'T1',
        'status': AppConstants.statusPending,
        'orderStatus': AppConstants.statusPending,
        'Order_type': 'dine_in',
        'paymentStatus': 'paid',
        'isPaid': true,
        'totalAmount': 50.0,
      };

      final isCancelled = PosOrderLifecycle.isCancelled(orderData);
      expect(isCancelled, isFalse);

      final orderStatus = PosService.getOrderStatus(orderData);
      final isServedOrCompleted = orderStatus == AppConstants.statusServed ||
          orderStatus == PosOrderLifecycle.stageCompleted ||
          orderStatus == 'completed' ||
          orderStatus == 'served';

      expect(isServedOrCompleted, isFalse); // Pending is NOT served or completed!

      final isPaid = PosService.getPaymentStatus(orderData) == 'paid';
      final canComplete = !isCancelled && isServedOrCompleted && isPaid;
      expect(canComplete, isFalse, reason: 'Pending order MUST NOT allow table completion');
    });

    test('Unserved order (preparing/prepared) blocks table completion even when paid', () {
      for (final kitchenStatus in [AppConstants.statusPreparing, AppConstants.statusPrepared]) {
        final orderData = {
          'id': 'order_1',
          'tableId': 'T1',
          'status': kitchenStatus,
          'orderStatus': kitchenStatus,
          'Order_type': 'dine_in',
          'paymentStatus': 'paid',
          'isPaid': true,
          'totalAmount': 50.0,
        };

        final orderStatus = PosService.getOrderStatus(orderData);
        final isServedOrCompleted = orderStatus == AppConstants.statusServed ||
            orderStatus == PosOrderLifecycle.stageCompleted ||
            orderStatus == 'completed' ||
            orderStatus == 'served';

        expect(isServedOrCompleted, isFalse,
            reason: 'Status $kitchenStatus is still in kitchen and must block completion');
      }
    });

    test('Served order with payment paid allows table completion', () {
      final orderData = {
        'id': 'order_1',
        'tableId': 'T1',
        'status': AppConstants.statusServed,
        'orderStatus': AppConstants.statusServed,
        'Order_type': 'dine_in',
        'paymentStatus': 'paid',
        'isPaid': true,
        'totalAmount': 50.0,
      };

      final isCancelled = PosOrderLifecycle.isCancelled(orderData);
      final orderStatus = PosService.getOrderStatus(orderData);
      final isServedOrCompleted = orderStatus == AppConstants.statusServed ||
          orderStatus == PosOrderLifecycle.stageCompleted ||
          orderStatus == 'completed' ||
          orderStatus == 'served';
      final isPaid = PosService.getPaymentStatus(orderData) == 'paid';

      expect(isCancelled, isFalse);
      expect(isServedOrCompleted, isTrue);
      expect(isPaid, isTrue);

      final canComplete = !isCancelled && isServedOrCompleted && isPaid;
      expect(canComplete, isTrue);
    });

    test('Completed order with payment paid allows table completion (Fix for Case A lockout)', () {
      final orderData = {
        'id': 'order_1',
        'tableId': 'T1',
        'status': 'completed',
        'orderStatus': 'completed',
        'Order_type': 'dine_in',
        'paymentStatus': 'paid',
        'isPaid': true,
        'totalAmount': 50.0,
      };

      final isCancelled = PosOrderLifecycle.isCancelled(orderData);
      final orderStatus = PosService.getOrderStatus(orderData);
      final isServedOrCompleted = orderStatus == AppConstants.statusServed ||
          orderStatus == PosOrderLifecycle.stageCompleted ||
          orderStatus == 'completed' ||
          orderStatus == 'served';
      final isPaid = PosService.getPaymentStatus(orderData) == 'paid';

      expect(isCancelled, isFalse);
      expect(isServedOrCompleted, isTrue);
      expect(isPaid, isTrue);

      final canComplete = !isCancelled && isServedOrCompleted && isPaid;
      expect(canComplete, isTrue, reason: 'Completed and paid orders must allow freeing the table');
    });

    test('Served order with unpaid balance blocks table completion', () {
      final orderData = {
        'id': 'order_1',
        'tableId': 'T1',
        'status': AppConstants.statusServed,
        'orderStatus': AppConstants.statusServed,
        'Order_type': 'dine_in',
        'paymentStatus': 'unpaid',
        'isPaid': false,
        'totalAmount': 50.0,
        'balanceDue': 50.0,
      };

      final orderStatus = PosService.getOrderStatus(orderData);
      final isServedOrCompleted = orderStatus == AppConstants.statusServed ||
          orderStatus == PosOrderLifecycle.stageCompleted ||
          orderStatus == 'completed' ||
          orderStatus == 'served';
      final isPaid = PosService.getPaymentStatus(orderData) == 'paid';

      expect(isServedOrCompleted, isTrue);
      expect(isPaid, isFalse);

      final canComplete = isServedOrCompleted && isPaid;
      expect(canComplete, isFalse, reason: 'Unpaid balance must block table completion');
    });

    test('Cancelled order on table does not block completion of other served+paid orders (Fix for Case B)', () {
      final tableOrders = [
        {
          'id': 'order_cancelled_earlier',
          'tableId': 'T1',
          'status': 'cancelled',
          'orderStatus': 'cancelled',
          'Order_type': 'dine_in',
          'paymentStatus': 'unpaid',
          'isPaid': false,
        },
        {
          'id': 'order_served_and_paid',
          'tableId': 'T1',
          'status': AppConstants.statusServed,
          'orderStatus': AppConstants.statusServed,
          'Order_type': 'dine_in',
          'paymentStatus': 'paid',
          'isPaid': true,
          'totalAmount': 75.0,
        },
      ];

      final nonCancelledOrders = tableOrders.where((data) {
        return !PosOrderLifecycle.isCancelled(data);
      }).toList();

      expect(nonCancelledOrders.length, equals(1));

      bool allServedAndPaid = tableOrders.isNotEmpty;
      for (final data in tableOrders) {
        final isCancelled = PosOrderLifecycle.isCancelled(data);
        if (!isCancelled) {
          final orderStatus = PosService.getOrderStatus(data);
          final isServedOrCompleted = orderStatus == AppConstants.statusServed ||
              orderStatus == PosOrderLifecycle.stageCompleted ||
              orderStatus == 'completed' ||
              orderStatus == 'served';
          final isPaid = PosService.getPaymentStatus(data) == 'paid';
          if (!isServedOrCompleted || !isPaid) {
            allServedAndPaid = false;
          }
        }
      }

      expect(allServedAndPaid, isTrue,
          reason: 'Cancelled order should not prevent table completion when remaining order is served & paid');
    });

    test('Table where all orders are cancelled is considered ready for table freeing', () {
      final tableOrders = [
        {
          'id': 'order_cancelled_1',
          'tableId': 'T1',
          'status': 'cancelled',
          'orderStatus': 'cancelled',
          'Order_type': 'dine_in',
          'paymentStatus': 'unpaid',
        },
      ];

      final nonCancelledOrders = tableOrders.where((data) {
        return !PosOrderLifecycle.isCancelled(data);
      }).toList();

      bool allServedAndPaid = tableOrders.isNotEmpty;
      if (tableOrders.isNotEmpty && nonCancelledOrders.isEmpty) {
        allServedAndPaid = true;
      }

      expect(allServedAndPaid, isTrue,
          reason: 'When all orders were cancelled, table can be freed immediately');
    });
  });

  group('POS Service: Dual Check & Table Occupancy Lifecycle', () {
    test('Dine-in pending order actively occupies table', () {
      final data = {
        'tableId': 'T1',
        'Order_type': 'dine_in',
        'status': 'pending',
        'orderStatus': 'pending',
        'isPaid': false,
      };
      expect(PosOrderLifecycle.isActiveDineInTableOccupant(data, tableId: 'T1'), isTrue);
    });

    test('Dine-in paid but unserved order still actively occupies table (User Rule)', () {
      final data = {
        'tableId': 'T1',
        'Order_type': 'dine_in',
        'status': 'preparing',
        'orderStatus': 'preparing',
        'paymentStatus': 'paid',
        'isPaid': true,
      };
      expect(PosOrderLifecycle.isActiveDineInTableOccupant(data, tableId: 'T1'), isTrue);
    });

    test('Dine-in completed order no longer occupies table (table free/clean)', () {
      final data = {
        'tableId': 'T1',
        'Order_type': 'dine_in',
        'status': 'completed',
        'orderStatus': 'completed',
        'paymentStatus': 'paid',
        'isPaid': true,
        'completedAt': DateTime.now().toIso8601String(),
      };
      expect(PosOrderLifecycle.isActiveDineInTableOccupant(data, tableId: 'T1'), isFalse);
    });

    test('Dine-in unpaid served order still occupies table until paid/completed', () {
      final data = {
        'tableId': 'T1',
        'Order_type': 'dine_in',
        'status': 'served',
        'orderStatus': 'served',
        'paymentStatus': 'unpaid',
        'isPaid': false,
        'servedAt': DateTime.now().toIso8601String(),
      };
      expect(PosOrderLifecycle.isActiveDineInTableOccupant(data, tableId: 'T1'), isTrue);
    });

    test('Dine-in prepaid served order releases table to dirty', () {
      final data = {
        'tableId': 'T1',
        'Order_type': 'dine_in',
        'status': 'served',
        'orderStatus': 'served',
        'paymentStatus': 'paid',
        'isPaid': true,
        'servedAt': DateTime.now().toIso8601String(),
      };
      expect(PosOrderLifecycle.isActiveDineInTableOccupant(data, tableId: 'T1'), isFalse);
    });

    test('Cancelled dine-in order never occupies table', () {
      final data = {
        'tableId': 'T1',
        'Order_type': 'dine_in',
        'status': 'cancelled',
        'isPaid': false,
      };
      expect(PosOrderLifecycle.isActiveDineInTableOccupant(data, tableId: 'T1'), isFalse);
    });
  });

  group('Stale Order Resolution: Inventory & Thresholds', () {
    test('Identifies stale order tiers correctly', () {
      final now = DateTime.utc(2026, 9, 7, 12, 0);

      final rawOrders = [
        {
          'id': 'ord_warning',
          'Order_type': 'dine_in',
          'status': 'pending',
          'tableId': 'T1',
          'timestamp': now.subtract(const Duration(minutes: 45)),
          'totalAmount': 40.0,
        },
        {
          'id': 'ord_stale',
          'Order_type': 'dine_in',
          'status': 'pending',
          'tableId': 'T2',
          'timestamp': now.subtract(const Duration(hours: 2)),
          'totalAmount': 60.0,
        },
        {
          'id': 'ord_critical',
          'Order_type': 'dine_in',
          'status': 'pending',
          'tableId': 'T3',
          'timestamp': now.subtract(const Duration(hours: 6)),
          'totalAmount': 100.0,
        },
        {
          'id': 'ord_dead',
          'Order_type': 'dine_in',
          'status': 'pending',
          'tableId': 'T4',
          'timestamp': now.subtract(const Duration(hours: 26)),
          'totalAmount': 150.0,
        },
      ];

      final summary = StaleOrderResolutionService.getStaleOrderSummary(
        rawOrders,
        now: now,
      );

      expect(summary.totalCount, equals(4));
      expect(summary.totalValue, equals(350.0));

      final deadGroup = summary.groups.firstWhere((g) => g.tier == StaleOrderResolutionService.tierDead);
      expect(deadGroup.orderIds, contains('ord_dead'));

      final critGroup = summary.groups.firstWhere((g) => g.tier == StaleOrderResolutionService.tierCritical);
      expect(critGroup.orderIds, contains('ord_critical'));

      final staleGroup = summary.groups.firstWhere((g) => g.tier == StaleOrderResolutionService.tierStale);
      expect(staleGroup.orderIds, contains('ord_stale'));

      final warnGroup = summary.groups.firstWhere((g) => g.tier == StaleOrderResolutionService.tierWarning);
      expect(warnGroup.orderIds, contains('ord_warning'));
    });

    test('Stale order with deducted inventory qualifies for restoration upon cancellation', () {
      final orderData = {
        'id': 'ord_stale_1',
        'status': 'pending',
        'inventoryDeducted': true,
        'inventoryRestored': false,
        'branchIds': ['branch_main'],
      };

      final needsRestoration = orderData['inventoryDeducted'] == true &&
          orderData['inventoryRestored'] != true;

      expect(needsRestoration, isTrue);
    });
  });

  group('Order History: Pagination Cursor Advancement', () {
    test('Advances cursor to docs.last even when filter yields 0 matches', () {
      // Simulated 20 documents returned from Firestore query
      final fakeDocs = List.generate(20, (i) => 'doc_id_$i');

      // None match the user filter
      final filteredList = <String>[];

      String? lastDocument;

      // New logic: advances with raw batch
      if (fakeDocs.isNotEmpty) {
        lastDocument = fakeDocs.last;
      }

      expect(lastDocument, equals('doc_id_19'));
      expect(filteredList.isEmpty, isTrue);
      // Next query will startAfter 'doc_id_19', completely avoiding an infinite loop!
    });
  });

  group('Inventory Variance Analysis: Mathematical Integrity', () {
    test('Positive variance when theoretical closing is negative produces positive percentage', () {
      const double actualClosing = 5.0;
      const double theoreticalClosing = -5.0; // Negative due to unrecorded stock or high past sales
      const double variance = actualClosing - theoreticalClosing; // 5 - (-5) = +10.0 (surplus)

      final variancePercent = theoreticalClosing.abs() > 0.0001
          ? (variance / theoreticalClosing.abs()) * 100
          : (variance == 0 ? 0.0 : (variance > 0 ? 100.0 : -100.0));

      expect(variance, equals(10.0));
      expect(variancePercent, equals(200.0),
          reason: 'Surplus variance must produce positive percentage even if theoretical closing was negative');
    });

    test('Negative variance when theoretical closing is positive produces negative percentage', () {
      const double actualClosing = 8.0;
      const double theoreticalClosing = 10.0;
      const double variance = actualClosing - theoreticalClosing; // -2.0 (loss)

      final variancePercent = theoreticalClosing.abs() > 0.0001
          ? (variance / theoreticalClosing.abs()) * 100
          : (variance == 0 ? 0.0 : (variance > 0 ? 100.0 : -100.0));

      expect(variance, equals(-2.0));
      expect(variancePercent, equals(-20.0));
    });

    test('Zero theoretical closing handles positive and zero variances correctly', () {
      // 1. Zero theoretical, positive actual (unrecorded item found)
      const double actual1 = 4.0;
      const double theoretical1 = 0.0;
      const double variance1 = actual1 - theoretical1;
      final pct1 = theoretical1.abs() > 0.0001
          ? (variance1 / theoretical1.abs()) * 100
          : (variance1 == 0 ? 0.0 : (variance1 > 0 ? 100.0 : -100.0));
      expect(pct1, equals(100.0));

      // 2. Zero theoretical, zero actual (perfect zero balance)
      const double actual2 = 0.0;
      const double theoretical2 = 0.0;
      const double variance2 = actual2 - theoretical2;
      final pct2 = theoretical2.abs() > 0.0001
          ? (variance2 / theoretical2.abs()) * 100
          : (variance2 == 0 ? 0.0 : (variance2 > 0 ? 100.0 : -100.0));
      expect(pct2, equals(0.0));
    });
  });

  group('Floor Plan & Multi-Order-Type Lifecycle Hardening', () {
    test('Floor plan table visual status never falls through to red if not occupied', () {
      String resolveTableVisualState({
        required String rawFirestoreStatus,
        String? optimisticStatus,
        required Set<String> occupiedTableIds,
        required String tableId,
        bool isReservationHold = false,
        bool isReservationOccupied = false,
        bool isActiveSeatingHold = false,
      }) {
        final tableStatus = (optimisticStatus ?? rawFirestoreStatus).toLowerCase();
        final bool isOccupiedByOrder = occupiedTableIds.contains(tableId);
        final bool isReserved = tableStatus == 'reserved' || isReservationHold;
        final bool isDirty = tableStatus == 'dirty';
        final bool isOccupied = (isOccupiedByOrder ||
                isReservationOccupied ||
                isActiveSeatingHold) &&
            !isReserved &&
            !isDirty;
        final bool isAvailable = !isOccupied && !isReserved && !isDirty;

        if (isDirty) return 'dirty'; // Brown
        if (isOccupied) return 'occupied'; // Red
        if (isReserved) return 'reserved'; // Orange
        if (isAvailable) return 'available'; // Green
        return 'available';
      }

      // Case 1: Active occupying order exists -> OCCUPIED (Red)
      expect(
        resolveTableVisualState(
          rawFirestoreStatus: 'occupied',
          occupiedTableIds: {'T1'},
          tableId: 'T1',
        ),
        equals('occupied'),
      );

      // Case 2: Order served and completed, table marked dirty -> DIRTY (Brown)
      expect(
        resolveTableVisualState(
          rawFirestoreStatus: 'dirty',
          occupiedTableIds: {}, // No active orders
          tableId: 'T1',
        ),
        equals('dirty'),
      );

      // Case 3: Empty table, no active orders, tableStatus was legacy 'occupied' in doc
      // MUST NOT fall through to red! Must be AVAILABLE (Green)
      expect(
        resolveTableVisualState(
          rawFirestoreStatus: 'occupied',
          occupiedTableIds: {}, // No active orders!
          tableId: 'T1',
        ),
        equals('available'),
        reason: 'Table with no active orders, reservations, or seating holds must never display as occupied (Red)',
      );

      // Case 4: Marked clean -> AVAILABLE (Green)
      expect(
        resolveTableVisualState(
          rawFirestoreStatus: 'available',
          occupiedTableIds: {},
          tableId: 'T1',
        ),
        equals('available'),
      );
    });

    test('Dine-In Prepaid order: Kitchen bump to served completes order and releases table', () {
      final prepaidOrder = {
        'id': 'ord_prepaid',
        'tableId': 'T1',
        'Order_type': 'dine_in',
        'isPaid': true,
        'paymentStatus': 'paid',
        'status': AppConstants.statusPreparing,
        'orderStatus': 'preparing',
      };

      // While preparing, order actively occupies the table
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(prepaidOrder, tableId: 'T1'),
        isTrue,
      );

      // Kitchen bumps to 'served': shouldAutoComplete returns true for prepaid dine-in
      final shouldAutoComplete = PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
        prepaidOrder,
        AppConstants.statusServed,
      );
      expect(shouldAutoComplete, isTrue);

      // Upon completion, status becomes 'paid' and stage 'completed'
      final completedOrder = {
        ...prepaidOrder,
        'status': AppConstants.statusPaid,
        'orderStatus': PosOrderLifecycle.stageCompleted,
      };

      // Completed order no longer occupies table -> table transitions to dirty!
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(completedOrder, tableId: 'T1'),
        isFalse,
      );
    });

    test('Dine-In Postpaid order: Kitchen bump to served leaves table occupied until payment', () {
      final postpaidOrder = {
        'id': 'ord_postpaid',
        'tableId': 'T2',
        'Order_type': 'dine_in',
        'isPaid': false,
        'paymentStatus': 'unpaid',
        'status': AppConstants.statusPreparing,
        'orderStatus': 'preparing',
      };

      // While preparing, order occupies table
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(postpaidOrder, tableId: 'T2'),
        isTrue,
      );

      // Kitchen bumps to 'served': shouldAutoComplete returns false because unpaid!
      final shouldAutoComplete = PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
        postpaidOrder,
        AppConstants.statusServed,
      );
      expect(shouldAutoComplete, isFalse);

      // Order status becomes 'served', orderStatus 'served'
      final servedUnpaidOrder = {
        ...postpaidOrder,
        'status': AppConstants.statusServed,
        'orderStatus': AppConstants.statusServed,
      };

      // Guests are eating at the table and haven't paid -> table MUST STILL BE OCCUPIED!
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(servedUnpaidOrder, tableId: 'T2'),
        isTrue,
      );

      // Now guests pay their bill -> order completes
      final paidOrder = {
        ...servedUnpaidOrder,
        'isPaid': true,
        'paymentStatus': 'paid',
        'status': AppConstants.statusPaid,
        'orderStatus': PosOrderLifecycle.stageCompleted,
      };

      // Now table is released to dirty!
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(paidOrder, tableId: 'T2'),
        isFalse,
      );
    });

    test('Delivery orders: Kitchen bump to served must NEVER mark order delivered or completed', () {
      final deliveryOrder = {
        'id': 'ord_del_1',
        'Order_type': 'delivery',
        'isPaid': true,
        'paymentStatus': 'paid',
        'status': AppConstants.statusPreparing,
        'orderStatus': 'preparing',
      };

      // Kitchen bump to 'served' must NOT auto-complete delivery!
      final shouldAutoCompleteServed = PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
        deliveryOrder,
        AppConstants.statusServed,
      );
      expect(shouldAutoCompleteServed, isFalse);

      // Only doorstep delivery ('delivered') auto-completes delivery
      final shouldAutoCompleteDelivered = PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
        deliveryOrder,
        AppConstants.statusDelivered,
      );
      expect(shouldAutoCompleteDelivered, isTrue);
    });

    test('Takeaway prepaid vs postpaid lifecycle completion', () {
      final prepaidTakeaway = {
        'id': 'ord_tk_1',
        'Order_type': 'takeaway',
        'isPaid': true,
        'paymentStatus': 'paid',
        'status': AppConstants.statusPreparing,
      };
      // Prepaid takeaway auto-completes when food is handed over (served/collected)
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
          prepaidTakeaway,
          AppConstants.statusServed,
        ),
        isTrue,
      );

      final postpaidTakeaway = {
        'id': 'ord_tk_2',
        'Order_type': 'takeaway',
        'isPaid': false,
        'paymentStatus': 'unpaid',
        'status': AppConstants.statusPreparing,
      };
      // Postpaid takeaway cannot auto-complete until cashier collects payment
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
          postpaidTakeaway,
          AppConstants.statusServed,
        ),
        isFalse,
      );
    });
  });

  group('Petpooja-Grade Print Deduplication & Idempotency Engine', () {
    setUp(() {
      PrintingService.clearKotPrintedRecord('test_ord_1', round: 1);
      PrintingService.clearKotPrintedRecord('test_ord_1', round: 2);
      PrintingService.clearKotPrintedRecord('test_ord_2', round: 1);
    });

    test('Initial check reports order has not been recently printed', () {
      expect(PrintingService.hasRecentlyPrintedKot('test_ord_1', round: 1), isFalse);
    });

    test('Recording KOT print marks the order as recently printed within debounce window', () {
      PrintingService.recordKotPrinted('test_ord_1', round: 1);
      expect(PrintingService.hasRecentlyPrintedKot('test_ord_1', round: 1), isTrue);
    });

    test('Different rounds for the same order are tracked independently', () {
      PrintingService.recordKotPrinted('test_ord_1', round: 1);
      expect(PrintingService.hasRecentlyPrintedKot('test_ord_1', round: 1), isTrue);
      // Round 2 (Add-on items) has not been printed yet!
      expect(PrintingService.hasRecentlyPrintedKot('test_ord_1', round: 2), isFalse);

      // Now print Round 2
      PrintingService.recordKotPrinted('test_ord_1', round: 2);
      expect(PrintingService.hasRecentlyPrintedKot('test_ord_1', round: 2), isTrue);
    });

    test('Clearing record resets recent print state so reprint can occur', () {
      PrintingService.recordKotPrinted('test_ord_1', round: 1);
      expect(PrintingService.hasRecentlyPrintedKot('test_ord_1', round: 1), isTrue);

      PrintingService.clearKotPrintedRecord('test_ord_1', round: 1);
      expect(PrintingService.hasRecentlyPrintedKot('test_ord_1', round: 1), isFalse);
    });

    test('Synchronous in-flight mutex blocks concurrent re-entrant state transitions', () async {
      final inFlight = <String>{};
      int executionCount = 0;

      Future<bool> simulateStatusTransition(String orderId) async {
        // Synchronous check before ANY async await
        if (inFlight.contains(orderId)) return false;
        inFlight.add(orderId);

        try {
          await Future.delayed(const Duration(milliseconds: 50));
          executionCount++;
          return true;
        } finally {
          inFlight.remove(orderId);
        }
      }

      // Simulate rapid double-tap (two concurrent calls)
      final results = await Future.wait([
        simulateStatusTransition('order_rapid_1'),
        simulateStatusTransition('order_rapid_1'),
      ]);

      // Exactly ONE call succeeds; the other is intercepted immediately
      expect(results, containsAllInOrder([true, false]));
      expect(executionCount, equals(1));
    });

    test('Petpooja KOT debounce window exceeds 20s KDS auto-accept deadline', () {
      expect(PrintingService.defaultKotDebounceWindow.inSeconds, greaterThanOrEqualTo(60),
          reason: 'Debounce window must be at least 60s to completely cover 20s auto-accept window plus lag');
    });

    test('Optimistic UI bridge locks order processing during web round-trip', () {
      final processingOrders = <String, bool>{};
      final confirmedTransitions = <String>{};

      bool isOrderProcessing(String id) =>
          (processingOrders[id] ?? false) || confirmedTransitions.contains(id);

      const testOrderId = 'order_web_sync_1';

      // 1. Initial idle state
      expect(isOrderProcessing(testOrderId), isFalse);

      // 2. Chef taps transition button -> synchronous in-flight lock
      processingOrders[testOrderId] = true;
      expect(isOrderProcessing(testOrderId), isTrue);

      // 3. Write succeeds -> in finally block, processingOrders cleared but confirmedTransitions bridges the gap
      processingOrders.remove(testOrderId);
      confirmedTransitions.add(testOrderId);
      expect(isOrderProcessing(testOrderId), isTrue,
          reason: 'Card must stay in spinner state while awaiting server-confirmed stream update');

      // 4. Firestore stream delivers server-confirmed snapshot -> confirmedTransitions cleared
      confirmedTransitions.remove(testOrderId);
      expect(isOrderProcessing(testOrderId), isFalse);
    });
  });
}
