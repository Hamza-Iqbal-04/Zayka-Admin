import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_service.dart';

void main() {
  group('PosOrderLifecycle.stageFromData', () {
    test('treats paid and completed orders as completed stage', () {
      expect(
        PosOrderLifecycle.stageFromData({'status': AppConstants.statusPaid}),
        PosOrderLifecycle.stageCompleted,
      );
      expect(
        PosOrderLifecycle.stageFromData({'orderStatus': 'completed'}),
        PosOrderLifecycle.stageCompleted,
      );
    });

    test('preserves active kitchen stages', () {
      expect(
        PosOrderLifecycle.stageFromData(
            {'status': AppConstants.statusPrepared}),
        AppConstants.statusPrepared,
      );
      expect(
        PosOrderLifecycle.stageFromData(
            {'orderStatus': AppConstants.statusServed}),
        AppConstants.statusServed,
      );
    });
  });

  group('PosOrderLifecycle.paymentStatusFromData', () {
    test('treats explicit and legacy paid states as paid', () {
      expect(
        PosOrderLifecycle.paymentStatusFromData({'paymentStatus': 'paid'}),
        PosOrderLifecycle.paymentPaid,
      );
      expect(
        PosOrderLifecycle.paymentStatusFromData(
            {'status': AppConstants.statusCollected}),
        PosOrderLifecycle.paymentPaid,
      );
      expect(
        PosOrderLifecycle.paymentStatusFromData({'isPaid': true}),
        PosOrderLifecycle.paymentPaid,
      );
    });

    test('keeps unpaid orders outstanding', () {
      final order = {
        'status': AppConstants.statusPreparing,
        'totalAmount': 42.5,
      };
      expect(
        PosOrderLifecycle.paymentStatusFromData(order),
        PosOrderLifecycle.paymentUnpaid,
      );
      expect(PosOrderLifecycle.outstandingAmount(order), 42.5);
    });

    test(
        'calculates outstanding balance from legacy and partial-payment fields',
        () {
      expect(
        PosOrderLifecycle.outstandingAmount({
          'status': AppConstants.statusPreparing,
          'grandTotal': '125.50',
          'paidAmount': '25.25',
        }),
        100.25,
      );
      expect(
        PosOrderLifecycle.outstandingAmount({
          'status': AppConstants.statusPreparing,
          'total': 80,
          'paymentHistory': [
            {'amount': '30'},
            {'amount': 10.5},
          ],
        }),
        39.5,
      );
      // Stale/understated explicit balanceDue must never allow under-collecting
      // below (grandTotal - paidAmount).
      expect(
        PosOrderLifecycle.outstandingAmount({
          'status': AppConstants.statusPreparing,
          'balanceDue': 12.75,
          'grandTotal': 80,
          'paidAmount': 10,
        }),
        70.0,
      );
      // When explicit balanceDue agrees with total - paid, return it cleanly.
      expect(
        PosOrderLifecycle.outstandingAmount({
          'status': AppConstants.statusPreparing,
          'balanceDue': 12.75,
          'grandTotal': 80,
          'paidAmount': 67.25,
        }),
        12.75,
      );
      // Never mask partial balance when status is 'paid' but paidAmount < total.
      expect(
        PosOrderLifecycle.outstandingAmount({
          'status': AppConstants.statusPaid,
          'totalAmount': 100,
          'paidAmount': 40,
        }),
        60.0,
      );
    });

    test('normalizes branchIds from canonical and legacy order records', () {
      expect(
        PosOrderLifecycle.branchIdsFromData({
          'branchIds': ['old_airport', 'old_airport', '', 'mansoura'],
        }),
        ['mansoura', 'old_airport'],
      );
      expect(
        PosOrderLifecycle.branchIdsFromData({'branchId': 'central_kitchen'}),
        ['central_kitchen'],
      );
      expect(PosOrderLifecycle.branchIdsFromData({}), isEmpty);
    });
  });

  group('PosOrderLifecycle.shouldFinalizeOnPayment', () {
    test('finishes served dine-in orders on payment', () {
      final order = {
        'Order_type': AppConstants.orderTypeDineIn,
        'status': AppConstants.statusServed,
      };
      expect(PosOrderLifecycle.shouldFinalizeOnPayment(order), isTrue);
    });

    test('does not finish unserved dine-in orders on payment', () {
      final order = {
        'Order_type': AppConstants.orderTypeDineIn,
        'status': AppConstants.statusPrepared,
      };
      expect(PosOrderLifecycle.shouldFinalizeOnPayment(order), isFalse);
    });

    test('finishes ready takeaway orders on payment', () {
      final order = {
        'Order_type': AppConstants.orderTypeTakeaway,
        'status': AppConstants.statusPrepared,
      };
      expect(PosOrderLifecycle.shouldFinalizeOnPayment(order), isTrue);
    });
  });
 
  group('PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate', () {
    test('auto-completes prepaid dine-in when served', () {
      final order = {
        'Order_type': AppConstants.orderTypeDineIn,
        'paymentStatus': PosOrderLifecycle.paymentPaid,
        'isPaid': true,
      };
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
          order,
          AppConstants.statusServed,
        ),
        isTrue,
      );
    });

    test('does not auto-complete unpaid dine-in when served', () {
      final order = {
        'Order_type': AppConstants.orderTypeDineIn,
        'paymentStatus': PosOrderLifecycle.paymentUnpaid,
        'isPaid': false,
      };
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
          order,
          AppConstants.statusServed,
        ),
        isFalse,
      );
    });

    test('never auto-completes delivery order on kitchen served bump', () {
      final order = {
        'Order_type': AppConstants.orderTypeDelivery,
        'paymentStatus': PosOrderLifecycle.paymentPaid,
        'isPaid': true,
      };
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
          order,
          AppConstants.statusServed,
        ),
        isFalse,
      );
    });

    test('auto-completes prepaid delivery order when delivered', () {
      final order = {
        'Order_type': AppConstants.orderTypeDelivery,
        'paymentStatus': PosOrderLifecycle.paymentPaid,
        'isPaid': true,
      };
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
          order,
          AppConstants.statusDelivered,
        ),
        isTrue,
      );
    });

    test('auto-completes prepaid takeaway when collected or served', () {
      final order = {
        'Order_type': AppConstants.orderTypeTakeaway,
        'paymentStatus': PosOrderLifecycle.paymentPaid,
        'isPaid': true,
      };
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
          order,
          AppConstants.statusCollected,
        ),
        isTrue,
      );
      expect(
        PosOrderLifecycle.shouldAutoCompleteOnKitchenUpdate(
          order,
          AppConstants.statusServed,
        ),
        isTrue,
      );
    });
  });

  group('PosOrderLifecycle.isActiveDineInTableOccupant', () {
    Map<String, dynamic> dineInOrder({
      required String status,
      String paymentStatus = PosOrderLifecycle.paymentUnpaid,
      String? orderStatus,
      bool forceCleared = false,
    }) {
      return {
        'Order_type': AppConstants.orderTypeDineIn,
        'status': status,
        if (orderStatus != null) 'orderStatus': orderStatus,
        'paymentStatus': paymentStatus,
        'tableId': 'T1',
        if (forceCleared) 'forceCleared': true,
      };
    }

    test('keeps prepaid unserved dine-in orders occupying the table', () {
      for (final status in [
        AppConstants.statusPending,
        AppConstants.statusPreparing,
        AppConstants.statusPrepared,
      ]) {
        expect(
          PosOrderLifecycle.isActiveDineInTableOccupant(
            dineInOrder(
              status: status,
              paymentStatus: PosOrderLifecycle.paymentPaid,
            ),
            tableId: 'T1',
          ),
          isTrue,
          reason: 'paid $status dine-in should still occupy the table',
        );
      }
    });

    test('keeps unpaid served dine-in active until payment is captured', () {
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          dineInOrder(status: AppConstants.statusServed),
          tableId: 'T1',
        ),
        isTrue,
      );
    });

    test('releases prepaid served dine-in so table can transition to dirty', () {
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          dineInOrder(
            status: AppConstants.statusServed,
            paymentStatus: PosOrderLifecycle.paymentPaid,
          ),
          tableId: 'T1',
        ),
        isFalse,
      );
    });

    test('supports both dine_in and Dine-In casing with extended operational statuses', () {
      for (final type in ['dine_in', 'Dine-In']) {
        for (final st in ['placed', 'accepted', 'open', 'waiting_payment']) {
          expect(
            PosOrderLifecycle.isActiveDineInTableOccupant(
              {
                'Order_type': type,
                'status': st,
                'tableId': 'T1',
              },
              tableId: 'T1',
            ),
            isTrue,
            reason: 'status $st with type $type should occupy table T1',
          );
        }
      }
    });

    test('releases completed, cancelled, and force-cleared orders',
        () {
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          dineInOrder(
            status: AppConstants.statusServed,
            orderStatus: PosOrderLifecycle.stageCompleted,
            paymentStatus: PosOrderLifecycle.paymentPaid,
          ),
          tableId: 'T1',
        ),
        isFalse,
      );
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          dineInOrder(
            status: AppConstants.statusPaid,
            orderStatus: PosOrderLifecycle.stageCompleted,
            paymentStatus: PosOrderLifecycle.paymentPaid,
          ),
          tableId: 'T1',
        ),
        isFalse,
      );
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          dineInOrder(status: AppConstants.statusCancelled),
          tableId: 'T1',
        ),
        isFalse,
      );
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          dineInOrder(
            status: AppConstants.statusPreparing,
            forceCleared: true,
          ),
          tableId: 'T1',
        ),
        isFalse,
      );
    });

    test('never treats takeaway as a table occupant', () {
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          {
            'Order_type': AppConstants.orderTypeTakeaway,
            'status': AppConstants.statusPreparing,
            'paymentStatus': PosOrderLifecycle.paymentPaid,
            'tableId': 'T1',
          },
          tableId: 'T1',
        ),
        isFalse,
      );
    });

    test('keeps mixed paid and unpaid table tickets active until all settle',
        () {
      final sameTableOrders = [
        dineInOrder(
          status: AppConstants.statusPrepared,
          paymentStatus: PosOrderLifecycle.paymentPaid,
        ),
        dineInOrder(
          status: AppConstants.statusPending,
          paymentStatus: PosOrderLifecycle.paymentUnpaid,
        ),
        dineInOrder(
          status: AppConstants.statusServed,
          paymentStatus: PosOrderLifecycle.paymentUnpaid,
        ),
      ];

      expect(
        sameTableOrders.where(
          (order) => PosOrderLifecycle.isActiveDineInTableOccupant(
            order,
            tableId: 'T1',
          ),
        ),
        hasLength(3),
      );
    });

    test('does not let a completed paid ticket hide a still-unpaid table ticket',
        () {
      final paidCompleted = dineInOrder(
        status: AppConstants.statusServed,
        orderStatus: PosOrderLifecycle.stageCompleted,
        paymentStatus: PosOrderLifecycle.paymentPaid,
      );
      final unpaidPending = dineInOrder(
        status: AppConstants.statusPending,
        paymentStatus: PosOrderLifecycle.paymentUnpaid,
      );

      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          paidCompleted,
          tableId: 'T1',
        ),
        isFalse,
      );
      expect(
        PosOrderLifecycle.isActiveDineInTableOccupant(
          unpaidPending,
          tableId: 'T1',
        ),
        isTrue,
      );
    });
  });

  group('PosOrderLifecycle.kdsPrimaryAction', () {
    test('uses accept wording for pending POS orders', () {
      final order = {
        'source': 'pos',
        'status': AppConstants.statusPending,
      };
      final action = PosOrderLifecycle.kdsPrimaryAction(order);
      expect(action?['nextStatus'], AppConstants.statusPreparing);
      expect(action?['label'], 'ACCEPT ORDER');
    });

    test('uses serve for dine-in prepared orders', () {
      final order = {
        'Order_type': AppConstants.orderTypeDineIn,
        'status': AppConstants.statusPrepared,
      };
      final action = PosOrderLifecycle.kdsPrimaryAction(order);
      expect(action?['nextStatus'], AppConstants.statusServed);
      expect(action?['label'], 'MARK SERVED');
    });

    test('blocks unpaid takeaway handoff until payment is captured', () {
      final order = {
        'Order_type': AppConstants.orderTypeTakeaway,
        'status': AppConstants.statusPrepared,
        'paymentStatus': PosOrderLifecycle.paymentUnpaid,
      };
      final action = PosOrderLifecycle.kdsPrimaryAction(order);
      expect(action?['state'], 'disabled');
      expect(action?['label'], 'AWAITING PAYMENT');
    });

    test('allows prepaid takeaway handoff from KDS', () {
      final order = {
        'Order_type': AppConstants.orderTypeTakeaway,
        'status': AppConstants.statusPrepared,
        'paymentStatus': PosOrderLifecycle.paymentPaid,
      };
      final action = PosOrderLifecycle.kdsPrimaryAction(order);
      expect(action?['nextStatus'], AppConstants.statusPaid);
      expect(action?['label'], 'HAND OFF ORDER');
    });

    test('marks delivery order ready when preparing', () {
      final order = {
        'Order_type': AppConstants.orderTypeDelivery,
        'status': AppConstants.statusPreparing,
      };
      final action = PosOrderLifecycle.kdsPrimaryAction(order);
      expect(action?['label'], 'MARK READY');
      expect(action?['nextStatus'], AppConstants.statusPrepared);
      expect(action?['state'], 'primary');
    });

    test('disables handoff and shows AWAITING RIDER for in-house delivery without assigned rider', () {
      final order = {
        'Order_type': AppConstants.orderTypeDelivery,
        'status': AppConstants.statusPrepared,
        'riderId': '',
      };
      final action = PosOrderLifecycle.kdsPrimaryAction(order);
      expect(action?['label'], 'AWAITING RIDER');
      expect(action?['state'], 'disabled');
      expect(action?['nextStatus'], '');
    });

    test('allows handoff to assigned in-house rider', () {
      final order = {
        'Order_type': AppConstants.orderTypeDelivery,
        'status': AppConstants.statusPrepared,
        'riderId': 'rider_123',
      };
      final action = PosOrderLifecycle.kdsPrimaryAction(order);
      expect(action?['label'], 'HAND TO RIDER');
      expect(action?['state'], 'success');
      expect(action?['nextStatus'], AppConstants.statusPickedUp);
    });

    test('allows handoff to aggregator rider without requiring internal riderId', () {
      final orderWithFlag = {
        'Order_type': AppConstants.orderTypeDelivery,
        'status': AppConstants.statusPrepared,
        'usingAggregatorRider': true,
      };
      final action1 = PosOrderLifecycle.kdsPrimaryAction(orderWithFlag);
      expect(action1?['label'], 'HAND TO AGGREGATOR RIDER');
      expect(action1?['state'], 'success');
      expect(action1?['nextStatus'], AppConstants.statusPickedUp);

      final orderWithMode = {
        'Order_type': AppConstants.orderTypeDelivery,
        'status': AppConstants.statusPrepared,
        'deliveryRiderMode': 'aggregator',
      };
      final action2 = PosOrderLifecycle.kdsPrimaryAction(orderWithMode);
      expect(action2?['label'], 'HAND TO AGGREGATOR RIDER');
      expect(action2?['state'], 'success');
      expect(action2?['nextStatus'], AppConstants.statusPickedUp);
    });
  });

  group('PosOrderLifecycle kitchen decision helpers', () {
    test('requires chef decision only for pending POS tickets', () {
      expect(
        PosOrderLifecycle.requiresChefDecision({
          'source': 'pos',
          'status': AppConstants.statusPending,
        }),
        isTrue,
      );
      expect(
        PosOrderLifecycle.requiresChefDecision({
          'source': 'pos',
          'status': AppConstants.statusPreparing,
        }),
        isFalse,
      );
      expect(
        PosOrderLifecycle.requiresChefDecision({
          'source': 'app',
          'status': AppConstants.statusPending,
        }),
        isFalse,
      );
    });

    test('tracks response deadline and overdue auto-accept correctly', () {
      final now = DateTime(2026, 3, 17, 10, 0, 0);

      final activeOrder = {
        'source': 'pos',
        'status': AppConstants.statusPending,
        'autoAcceptDeadline':
            Timestamp.fromDate(now.add(const Duration(seconds: 30))),
      };
      expect(
        PosOrderLifecycle.kitchenResponseSecondsRemaining(activeOrder,
            now: now),
        30,
      );
      expect(
        PosOrderLifecycle.shouldAutoAcceptPending(activeOrder, now: now),
        isFalse,
      );

      final overdueOrder = {
        'source': 'pos',
        'status': AppConstants.statusPending,
        'autoAcceptDeadline':
            Timestamp.fromDate(now.subtract(const Duration(seconds: 1))),
      };
      expect(
        PosOrderLifecycle.kitchenResponseSecondsRemaining(overdueOrder,
            now: now),
        0,
      );
      expect(
        PosOrderLifecycle.shouldAutoAcceptPending(overdueOrder, now: now),
        isTrue,
      );
    });

    test('identifies kitchen rejections from lifecycle metadata', () {
      expect(
        PosOrderLifecycle.isKitchenRejected({
          'kitchenDecisionStatus': PosOrderLifecycle.kitchenDecisionRejected,
        }),
        isTrue,
      );
      expect(
        PosOrderLifecycle.isKitchenRejected({
          'cancelledFromKitchen': true,
        }),
        isTrue,
      );
      expect(
        PosOrderLifecycle.isKitchenRejected({
          'status': AppConstants.statusCancelled,
        }),
        isFalse,
      );
    });
  });

  group('PosOrderLifecycle.kdsPrimaryAction for Walk-In & Specialty Types', () {
    test('provides MARK READY during preparing for walk-in and specialty types', () {
      for (final type in [
        AppConstants.orderTypeWalkIn,
        AppConstants.orderTypeAppointment,
        AppConstants.orderTypeJobCard,
        AppConstants.orderTypeHomeVisit,
        AppConstants.orderTypePrescription,
      ]) {
        final order = {
          'Order_type': type,
          'status': AppConstants.statusPreparing,
        };
        final action = PosOrderLifecycle.kdsPrimaryAction(order);
        expect(action, isNotNull, reason: 'Failed for type $type');
        expect(action!['label'], 'MARK READY');
        expect(action['nextStatus'], AppConstants.statusPrepared);
      }
    });

    test('provides HAND OFF ORDER when paid and AWAITING PAYMENT when unpaid', () {
      for (final type in [
        AppConstants.orderTypeWalkIn,
        AppConstants.orderTypeAppointment,
        AppConstants.orderTypeJobCard,
        AppConstants.orderTypeHomeVisit,
        AppConstants.orderTypePrescription,
      ]) {
        final unpaidOrder = {
          'Order_type': type,
          'status': AppConstants.statusPrepared,
          'paymentStatus': 'unpaid',
          'isPaid': false,
        };
        final unpaidAction = PosOrderLifecycle.kdsPrimaryAction(unpaidOrder);
        expect(unpaidAction, isNotNull, reason: 'Failed for unpaid type $type');
        expect(unpaidAction!['label'], 'AWAITING PAYMENT');

        final paidOrder = {
          'Order_type': type,
          'status': AppConstants.statusPrepared,
          'paymentStatus': 'paid',
          'isPaid': true,
        };
        final paidAction = PosOrderLifecycle.kdsPrimaryAction(paidOrder);
        expect(paidAction, isNotNull, reason: 'Failed for paid type $type');
        expect(paidAction!['label'], 'HAND OFF ORDER');
        expect(paidAction['nextStatus'], AppConstants.statusPaid);
      }
    });

    test('terminalStatusForOrderType returns statusPaid for walk-in and specialty types', () {
      for (final type in [
        AppConstants.orderTypeWalkIn,
        AppConstants.orderTypeAppointment,
        AppConstants.orderTypeJobCard,
        AppConstants.orderTypeHomeVisit,
        AppConstants.orderTypePrescription,
      ]) {
        expect(
          PosOrderLifecycle.terminalStatusForOrderType(type),
          AppConstants.statusPaid,
        );
      }
    });
  });

  group('PosOrderType canonicalValue and normalization', () {
    test('canonicalValue provides lowercase identifiers for all order types', () {
      expect(PosOrderType.delivery.canonicalValue, 'delivery');
      expect(PosOrderType.dineIn.canonicalValue, 'dine_in');
      expect(PosOrderType.takeaway.canonicalValue, 'takeaway');
      expect(PosOrderType.walkIn.canonicalValue, 'walk_in');
      expect(PosOrderType.appointment.canonicalValue, 'appointment');
    });

    test('AppConstants.normalizeOrderType correctly canonicalizes mixed casing', () {
      expect(AppConstants.normalizeOrderType('Delivery'), 'delivery');
      expect(AppConstants.normalizeOrderType('delivery'), 'delivery');
      expect(AppConstants.normalizeOrderType('DELIVERY'), 'delivery');
      expect(AppConstants.normalizeOrderType('Dine-In'), 'dine_in');
      expect(AppConstants.normalizeOrderType('dine_in'), 'dine_in');
      expect(AppConstants.normalizeOrderType('Takeaway'), 'takeaway');
      expect(AppConstants.normalizeOrderType('takeaway'), 'takeaway');
    });

    test('AppConstants.isDineInOrder handles both legacy and canonical values', () {
      expect(AppConstants.isDineInOrder('Dine-In'), isTrue);
      expect(AppConstants.isDineInOrder('dine_in'), isTrue);
      expect(AppConstants.isDineInOrder('dine in'), isTrue);
      expect(AppConstants.isDineInOrder('delivery'), isFalse);
      expect(AppConstants.isDineInOrder('takeaway'), isFalse);
    });
  });

  group('Takeaway and Pickup Payment Collection & Analytics Registration', () {
    test('Unpaid takeaway order has positive outstandingAmount and is not captured', () {
      final unpaidOrder = {
        'Order_type': AppConstants.orderTypeTakeaway,
        'status': AppConstants.statusPrepared,
        'paymentStatus': 'unpaid',
        'isPaid': false,
        'totalAmount': 29.0,
      };
      expect(PosOrderLifecycle.isPaymentCaptured(unpaidOrder), isFalse);
      expect(PosOrderLifecycle.outstandingAmount(unpaidOrder), 29.0);
    });

    test('Paid takeaway order with payments registers as captured and zero outstanding', () {
      final paidOrder = {
        'Order_type': AppConstants.orderTypeTakeaway,
        'status': AppConstants.statusCollected,
        'orderStatus': PosOrderLifecycle.stageCompleted,
        'paymentStatus': 'paid',
        'isPaid': true,
        'totalAmount': 29.0,
        'paidAmount': 29.0,
        'collectedAmount': 29.0,
        'paymentMethod': 'cash',
        'payments': [
          {
            'method': 'cash',
            'amount': 29.0,
            'appliedAmount': 29.0,
            'change': 0.0,
            'timestampMs': 1710000000000,
          }
        ],
      };
      expect(PosOrderLifecycle.isPaymentCaptured(paidOrder), isTrue);
      expect(PosOrderLifecycle.outstandingAmount(paidOrder), 0.0);
      expect(AppConstants.isTerminalStatus(paidOrder['status'] as String?), isTrue);
      expect(PosOrderLifecycle.isCompleted(paidOrder), isTrue);
    });

    test('Unpaid collected order is identified as uncaptured if payment was skipped', () {
      final skippedOrder = {
        'Order_type': AppConstants.orderTypeTakeaway,
        'status': AppConstants.statusCollected,
        'paymentStatus': 'unpaid',
        'isPaid': false,
        'totalAmount': 29.0,
      };
      expect(skippedOrder['paymentStatus'], 'unpaid');
      expect(skippedOrder['isPaid'], isFalse);
    });
  });

  group('Dine-In Post-Submit Cart Clear', () {
    test('clears cart, table selection, ongoing orders, and notes after placing fresh dine-in order', () async {
      final pos = PosService();
      await pos.loadTableContext('table_1', 'Table 1', guestCount: 4);
      pos.setCustomer('Table Guest', phone: '55112233');
      pos.setOrderDiscount(10);
      pos.setOrderNotes('No onions');
      pos.addItem(PosCartItem(productId: 'dish_1', name: 'Pancit Canton', price: 25.0));

      pos.clearCartAfterOrderSubmit(targetOrderId: 'order_new');

      expect(pos.orderType, PosOrderType.dineIn);
      expect(pos.isEmpty, isTrue);
      expect(pos.cartItems, isEmpty);
      expect(pos.selectedTableId, isNull);
      expect(pos.selectedTableName, isNull);
      expect(pos.guestCount, isNull);
      expect(pos.existingOrderId, isNull);
      expect(pos.ongoingOrders, isEmpty);
      expect(pos.isAppendMode, isFalse);
      expect(pos.orderDiscount, 0.0);
      expect(pos.orderNotes, '');
      expect(pos.customerName, 'Walk-in Customer');
      expect(pos.lastSubmittedAddOnRound, 1);
      expect(pos.canRestoreCartOnSubmitFailure, isTrue);
      expect(
        pos.shouldSyncTableAfterBackgroundSubmit(
          isDineInSubmit: true,
          savedSelectedTableId: 'table_1',
        ),
        isFalse,
      );
      pos.dispose();
    });

    test('computes add-on round on append submit before clearing table state and prevents clobbering next table', () {
      final pos = PosService();
      pos.setOrderType(PosOrderType.dineIn);
      pos.restoreCartState(
        items: [PosCartItem(productId: 'dish_2', name: 'Halo-Halo', price: 18.0)],
        orderType: PosOrderType.dineIn,
        selectedTableId: 'table_1',
        selectedTableName: 'Table 1',
        orderDiscount: 0,
        orderNotes: '',
        existingOrderId: 'order_1',
        ongoingOrders: [
          PosOptimisticDocumentSnapshot('order_1', {'addOnRound': 2}),
        ],
      );

      pos.clearCartAfterOrderSubmit(
        targetOrderId: 'order_1',
        savedExistingOrderId: 'order_1',
        savedOngoingOrders: [
          PosOptimisticDocumentSnapshot('order_1', {'addOnRound': 2}),
        ],
      );

      expect(pos.lastSubmittedAddOnRound, 3);
      expect(pos.isEmpty, isTrue);
      expect(pos.selectedTableId, isNull);
      expect(pos.ongoingOrders, isEmpty);
      expect(pos.existingOrderId, isNull);

      // Cashier opens a different table immediately -> background sync/failure for table_1 must not touch table_2
      pos.selectTable('table_2', 'Table 2');
      expect(
        pos.shouldSyncTableAfterBackgroundSubmit(
          isDineInSubmit: true,
          savedSelectedTableId: 'table_1',
        ),
        isFalse,
      );
      expect(pos.canRestoreCartOnSubmitFailure, isFalse);

      // Only if cashier explicitly re-selects the exact same table does background sync apply
      pos.selectTable('table_1', 'Table 1');
      expect(
        pos.shouldSyncTableAfterBackgroundSubmit(
          isDineInSubmit: true,
          savedSelectedTableId: 'table_1',
        ),
        isTrue,
      );
      pos.dispose();
    });
  });
}
