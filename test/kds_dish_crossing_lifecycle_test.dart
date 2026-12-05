import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';

void main() {
  group('KDS 2-Stage Dish Crossing Lifecycle', () {
    test('In preparing stage: partial crossing keeps order in preparing', () {
      final orderData = {
        'status': AppConstants.statusPreparing,
        'orderStatus': AppConstants.statusPreparing,
        'Order_type': 'dine_in',
      };
      final items = [
        {'name': 'Burger', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Fries', 'quantity': 1, 'kdsCompleted': false},
        {'name': 'Cola', 'quantity': 1, 'kdsCompleted': false},
      ];

      final updates = PosFirestoreMutationService.computeKdsItemTransitionForTesting(
        orderData: orderData,
        items: items,
      );

      // No status change triggered because not all items are completed
      expect(updates['status'], isNull);
      expect(updates['orderStatus'], isNull);
    });

    test('In preparing stage: crossing all active dishes transitions to prepared and resets items for serving stage', () {
      final orderData = {
        'status': AppConstants.statusPreparing,
        'orderStatus': AppConstants.statusPreparing,
        'Order_type': 'dine_in',
      };
      final items = [
        {'name': 'Burger', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Fries', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Cola', 'quantity': 1, 'kdsCompleted': true},
      ];

      final updates = PosFirestoreMutationService.computeKdsItemTransitionForTesting(
        orderData: orderData,
        items: items,
      );

      expect(updates['status'], equals(AppConstants.statusPrepared));
      expect(updates['orderStatus'], equals(AppConstants.statusPrepared));
      expect(updates['completedItems'], equals(<int>[]));

      // Items should be reset to uncrossed (ready for the serving/expo phase)
      final resetItems = updates['items'] as List<Map<String, dynamic>>;
      expect(resetItems.length, equals(3));
      for (final item in resetItems) {
        expect(item['kdsCompleted'], isFalse);
        expect(item['completed'], isFalse);
      }
    });

    test('In preparing stage: cancelled dishes are excluded so remaining active dishes transition to prepared', () {
      final orderData = {
        'status': AppConstants.statusPreparing,
        'orderStatus': AppConstants.statusPreparing,
        'Order_type': 'dine_in',
      };
      final items = [
        {'name': 'Burger', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Fries', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Pizza', 'quantity': 1, 'isCancelled': true, 'kdsCompleted': false},
      ];

      final updates = PosFirestoreMutationService.computeKdsItemTransitionForTesting(
        orderData: orderData,
        items: items,
      );

      expect(updates['status'], equals(AppConstants.statusPrepared));
      expect(updates['orderStatus'], equals(AppConstants.statusPrepared));
    });

    test('In prepared stage: partial crossing keeps order in prepared without demoting to preparing', () {
      final orderData = {
        'status': AppConstants.statusPrepared,
        'orderStatus': AppConstants.statusPrepared,
        'Order_type': 'dine_in',
      };
      final items = [
        {'name': 'Burger', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Fries', 'quantity': 1, 'kdsCompleted': false},
        {'name': 'Cola', 'quantity': 1, 'kdsCompleted': false},
      ];

      final updates = PosFirestoreMutationService.computeKdsItemTransitionForTesting(
        orderData: orderData,
        items: items,
      );

      // Must NOT demote back to preparing
      expect(updates['status'], isNull);
      expect(updates['orderStatus'], isNull);
    });

    test('In prepared stage: uncrossing a dish keeps order in prepared without demoting to preparing', () {
      final orderData = {
        'status': AppConstants.statusPrepared,
        'orderStatus': AppConstants.statusPrepared,
        'Order_type': 'dine_in',
      };
      // User just uncrossed Burger
      final items = [
        {'name': 'Burger', 'quantity': 1, 'kdsCompleted': false},
        {'name': 'Fries', 'quantity': 1, 'kdsCompleted': false},
        {'name': 'Cola', 'quantity': 1, 'kdsCompleted': false},
      ];

      final updates = PosFirestoreMutationService.computeKdsItemTransitionForTesting(
        orderData: orderData,
        items: items,
      );

      expect(updates['status'], isNull);
      expect(updates['orderStatus'], isNull);
    });

    test('In prepared stage: crossing all dishes transitions Dine-In order to served', () {
      final orderData = {
        'status': AppConstants.statusPrepared,
        'orderStatus': AppConstants.statusPrepared,
        'Order_type': 'dine_in',
      };
      final items = [
        {'name': 'Burger', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Fries', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Cola', 'quantity': 1, 'kdsCompleted': true},
      ];

      final updates = PosFirestoreMutationService.computeKdsItemTransitionForTesting(
        orderData: orderData,
        items: items,
      );

      expect(updates['status'], equals(AppConstants.statusServed));
      expect(updates['orderStatus'], equals(AppConstants.statusServed));
    });

    test('In prepared stage: crossing all dishes for paid takeaway transitions to terminal paid/completed', () {
      final orderData = {
        'status': AppConstants.statusPrepared,
        'orderStatus': AppConstants.statusPrepared,
        'Order_type': 'takeaway',
        'isPaid': true,
        'paymentStatus': PosOrderLifecycle.paymentPaid,
      };
      final items = [
        {'name': 'Biryani', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Raita', 'quantity': 1, 'kdsCompleted': true},
      ];

      final updates = PosFirestoreMutationService.computeKdsItemTransitionForTesting(
        orderData: orderData,
        items: items,
      );

      expect(updates['status'], equals(AppConstants.statusPaid));
      expect(updates['orderStatus'], equals(PosOrderLifecycle.stageCompleted));
    });

    test('In prepared stage: crossing all dishes for unpaid takeaway transitions orderStatus to served', () {
      final orderData = {
        'status': AppConstants.statusPrepared,
        'orderStatus': AppConstants.statusPrepared,
        'Order_type': 'takeaway',
        'isPaid': false,
        'paymentStatus': 'pending',
      };
      final items = [
        {'name': 'Biryani', 'quantity': 1, 'kdsCompleted': true},
      ];

      final updates = PosFirestoreMutationService.computeKdsItemTransitionForTesting(
        orderData: orderData,
        items: items,
      );

      expect(updates['status'], equals(AppConstants.statusServed));
      expect(updates['orderStatus'], equals(AppConstants.statusServed));
    });

    test('In pending stage: crossing partial dish bumps order into preparing', () {
      final orderData = {
        'status': AppConstants.statusPending,
        'orderStatus': AppConstants.statusPending,
        'Order_type': 'dine_in',
      };
      final items = [
        {'name': 'Burger', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Fries', 'quantity': 1, 'kdsCompleted': false},
      ];

      final updates = PosFirestoreMutationService.computeKdsItemTransitionForTesting(
        orderData: orderData,
        items: items,
      );

      expect(updates['status'], equals(AppConstants.statusPreparing));
      expect(updates['orderStatus'], equals(AppConstants.statusPreparing));
    });

    test('In pending stage: crossing all dishes moves directly to prepared', () {
      final orderData = {
        'status': AppConstants.statusPending,
        'orderStatus': AppConstants.statusPending,
        'Order_type': 'dine_in',
      };
      final items = [
        {'name': 'Burger', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Fries', 'quantity': 1, 'kdsCompleted': true},
      ];

      final updates = PosFirestoreMutationService.computeKdsItemTransitionForTesting(
        orderData: orderData,
        items: items,
      );

      expect(updates['status'], equals(AppConstants.statusPrepared));
      expect(updates['orderStatus'], equals(AppConstants.statusPrepared));
    });
  });

  group('KDS Action Transition Synchronization (_kdsTransitionUpdate)', () {
    final actor = PosMutationActor(
      id: 'staff_1',
      uid: 'uid_1',
      name: 'Chef Mario',
      role: 'chef',
      branchIds: ['branch_main'],
      isManager: false,
      isSuperAdmin: false,
    );

    test('transitionOrder with action statusPrepared primes dishes for serving stage', () {
      final orderData = {
        'status': AppConstants.statusPreparing,
        'orderStatus': AppConstants.statusPreparing,
        'items': [
          {'name': 'Burger', 'quantity': 1, 'kdsCompleted': true},
          {'name': 'Fries', 'quantity': 1, 'kdsCompleted': true},
        ],
        'completedItems': [0, 1],
      };

      final update = PosFirestoreMutationService.kdsTransitionUpdateForTesting(
        data: orderData,
        action: AppConstants.statusPrepared,
        actor: actor,
      );

      expect(update['status'], equals(AppConstants.statusPrepared));
      expect(update['completedItems'], equals(<int>[]));
      final resetItems = update['items'] as List<Map<String, dynamic>>;
      for (final it in resetItems) {
        expect(it['kdsCompleted'], isFalse);
        expect(it['kdsPreparedAt'], isA<Timestamp>());
        expect(it['kdsPreparedAt'] is FieldValue, isFalse);
      }
    });

    test('transitionOrder with action statusServed marks all dishes completed', () {
      final orderData = {
        'status': AppConstants.statusPrepared,
        'orderStatus': AppConstants.statusPrepared,
        'Order_type': 'dine_in',
        'items': [
          {'name': 'Burger', 'quantity': 1, 'kdsCompleted': false},
          {'name': 'Fries', 'quantity': 1, 'kdsCompleted': false},
        ],
        'completedItems': <int>[],
      };

      final update = PosFirestoreMutationService.kdsTransitionUpdateForTesting(
        data: orderData,
        action: AppConstants.statusServed,
        actor: actor,
      );

      expect(update['status'], equals(AppConstants.statusServed));
      expect(update['completedItems'], equals([0, 1]));
      final servedItems = update['items'] as List<Map<String, dynamic>>;
      for (final it in servedItems) {
        expect(it['kdsCompleted'], isTrue);
        expect(it['completed'], isTrue);
        expect(it['kdsCompletedAt'], isA<Timestamp>());
        expect(it['kdsCompletedAt'] is FieldValue, isFalse);
      }
    });

    test('transitionOrder with action statusPrepared on add-on order preserves completed state of previous round dishes', () {
      final orderData = {
        'status': AppConstants.statusPreparing,
        'orderStatus': AppConstants.statusPreparing,
        'hasActiveAddOns': true,
        'previousItemCount': 2,
        'addOnRound': 2,
        'items': [
          {'name': 'Round 1 Burger', 'quantity': 1, 'kdsCompleted': true, 'completed': true},
          {'name': 'Round 1 Fries', 'quantity': 1, 'kdsCompleted': true, 'completed': true},
          {'name': 'Round 2 Sundae', 'quantity': 1, 'kdsCompleted': true, 'completed': true},
        ],
        'completedItems': [0, 1, 2],
      };

      final update = PosFirestoreMutationService.kdsTransitionUpdateForTesting(
        data: orderData,
        action: AppConstants.statusPrepared,
        actor: actor,
      );

      expect(update['status'], equals(AppConstants.statusPrepared));
      final items = update['items'] as List<Map<String, dynamic>>;
      expect(items[0]['kdsCompleted'], isTrue, reason: 'Round 1 dish must remain crossed');
      expect(items[0]['completed'], isTrue);
      expect(items[1]['kdsCompleted'], isTrue, reason: 'Round 1 dish must remain crossed');
      expect(items[1]['completed'], isTrue);
      expect(items[2]['kdsCompleted'], isFalse, reason: 'Round 2 dish reset for serving stage');
      expect(update['completedItems'], equals([0, 1]), reason: 'completedItems must keep previous round indices');
    });
  });

  group('KDS Visual Dish Crossing Display Rules', () {
    bool evaluateDishCrossed({
      required String status,
      required bool hasActiveAddOns,
      required int previousItemCount,
      required int itemIndex,
      required bool isBumped,
      required bool isItemCancelled,
      required bool isCancelled,
    }) {
      final isOrderServed = status == AppConstants.statusServed ||
          status == 'completed' ||
          status == AppConstants.statusPaid ||
          status == AppConstants.statusCollected ||
          status == AppConstants.statusPickedUp;
      final isPreviousRoundDish =
          hasActiveAddOns && previousItemCount > 0 && itemIndex < previousItemCount;
      final bool isPreparing = status == AppConstants.statusPreparing ||
          status == AppConstants.statusPending;
      final bool isDishServed = isOrderServed || (!isPreparing && isBumped);
      final bool isCrossed = isPreviousRoundDish || isDishServed;
      return isCrossed || isCancelled || isItemCancelled;
    }

    test('Regular order in preparing: unbumped dish is NOT crossed', () {
      final crossed = evaluateDishCrossed(
        status: AppConstants.statusPreparing,
        hasActiveAddOns: false,
        previousItemCount: 0,
        itemIndex: 0,
        isBumped: false,
        isItemCancelled: false,
        isCancelled: false,
      );
      expect(crossed, isFalse, reason: 'Dish being prepared must not have lineThrough');
    });

    test('Regular order in preparing: bumped dish in kitchen is NOT crossed (shows checkmark only)', () {
      final crossed = evaluateDishCrossed(
        status: AppConstants.statusPreparing,
        hasActiveAddOns: false,
        previousItemCount: 0,
        itemIndex: 0,
        isBumped: true,
        isItemCancelled: false,
        isCancelled: false,
      );
      expect(crossed, isFalse, reason: 'Dish in kitchen prep must not be crossed out even if bumped');
    });

    test('Round 2 order in preparing: Round 1 items ARE crossed, Round 2 items are NOT crossed', () {
      // Table has 2 items from Round 1, now adding 1 item for Round 2
      final round1Dish0 = evaluateDishCrossed(
        status: AppConstants.statusPreparing,
        hasActiveAddOns: true,
        previousItemCount: 2,
        itemIndex: 0,
        isBumped: false,
        isItemCancelled: false,
        isCancelled: false,
      );
      final round1Dish1 = evaluateDishCrossed(
        status: AppConstants.statusPreparing,
        hasActiveAddOns: true,
        previousItemCount: 2,
        itemIndex: 1,
        isBumped: false,
        isItemCancelled: false,
        isCancelled: false,
      );
      final round2Dish = evaluateDishCrossed(
        status: AppConstants.statusPreparing,
        hasActiveAddOns: true,
        previousItemCount: 2,
        itemIndex: 2,
        isBumped: false,
        isItemCancelled: false,
        isCancelled: false,
      );

      expect(round1Dish0, isTrue, reason: 'Round 1 dish 0 must be crossed');
      expect(round1Dish1, isTrue, reason: 'Round 1 dish 1 must be crossed');
      expect(round2Dish, isFalse, reason: 'Round 2 dish currently preparing must NOT be crossed');
    });

    test('Order in prepared/serving stage: unserved dish is NOT crossed, served dish IS crossed', () {
      final unserved = evaluateDishCrossed(
        status: AppConstants.statusPrepared,
        hasActiveAddOns: false,
        previousItemCount: 0,
        itemIndex: 0,
        isBumped: false,
        isItemCancelled: false,
        isCancelled: false,
      );
      final servedByRunner = evaluateDishCrossed(
        status: AppConstants.statusPrepared,
        hasActiveAddOns: false,
        previousItemCount: 0,
        itemIndex: 0,
        isBumped: true,
        isItemCancelled: false,
        isCancelled: false,
      );

      expect(unserved, isFalse);
      expect(servedByRunner, isTrue, reason: 'Dish served by runner must be crossed');
    });

    test('Order in served stage: all active dishes ARE crossed', () {
      final servedDish = evaluateDishCrossed(
        status: AppConstants.statusServed,
        hasActiveAddOns: false,
        previousItemCount: 0,
        itemIndex: 0,
        isBumped: false,
        isItemCancelled: false,
        isCancelled: false,
      );
      expect(servedDish, isTrue, reason: 'Served order dishes must be crossed');
    });

    test('Cancelled item is always crossed', () {
      final cancelled = evaluateDishCrossed(
        status: AppConstants.statusPreparing,
        hasActiveAddOns: false,
        previousItemCount: 0,
        itemIndex: 0,
        isBumped: false,
        isItemCancelled: true,
        isCancelled: false,
      );
      expect(cancelled, isTrue, reason: 'Cancelled dish must be crossed');
    });
  });
}

