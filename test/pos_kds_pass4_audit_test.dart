import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/components/kds_utils.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';

void main() {
  const testActor = PosMutationActor(
    id: 'chef@restaurant.com',
    uid: 'chef_001',
    name: 'Executive Chef',
    role: 'kitchen_lead',
    branchIds: ['branch_qatar_1'],
  );

  group('KDS Pass 4 Audit - Dish Bumping & Voided Item Invariants', () {
    test('Order with cancelled item auto-completes to prepared when all active items are bumped', () {
      final items = [
        <String, dynamic>{
          'name': 'Wagyu Burger',
          'quantity': 1,
          'kdsCompleted': true,
          'completed': true,
          'isCancelled': false,
        },
        <String, dynamic>{
          'name': 'Onion Rings (Voided)',
          'quantity': 1,
          'kdsCompleted': false,
          'completed': false,
          'isCancelled': true,
        },
        <String, dynamic>{
          'name': 'Truffle Fries',
          'quantity': 1,
          'kdsCompleted': true,
          'completed': true,
          'isCancelled': false,
        },
      ];

      final allCompleted =
          PosFirestoreMutationService.areNonCancelledItemsCompletedForTesting(items);

      expect(allCompleted, isTrue,
          reason: 'Voided items must not block order completion from transitioning to prepared');
    });

    test('Order remains in preparing if any non-cancelled item is not bumped', () {
      final items = [
        <String, dynamic>{
          'name': 'Wagyu Burger',
          'quantity': 1,
          'kdsCompleted': true,
          'completed': true,
          'isCancelled': false,
        },
        <String, dynamic>{
          'name': 'Truffle Fries',
          'quantity': 1,
          'kdsCompleted': false,
          'completed': false,
          'isCancelled': false,
        },
        <String, dynamic>{
          'name': 'Soda (Voided)',
          'quantity': 1,
          'kdsCompleted': false,
          'completed': false,
          'isCancelled': true,
        },
      ];

      final allCompleted =
          PosFirestoreMutationService.areNonCancelledItemsCompletedForTesting(items);

      expect(allCompleted, isFalse,
          reason: 'Active unbumped items must keep ticket in preparing stage');
    });

    test('Returns false if all items in order are cancelled', () {
      final items = [
        <String, dynamic>{
          'name': 'Voided Item 1',
          'isCancelled': true,
          'kdsCompleted': false,
        },
        <String, dynamic>{
          'name': 'Voided Item 2',
          'isCancelled': true,
          'kdsCompleted': false,
        },
      ];

      final allCompleted =
          PosFirestoreMutationService.areNonCancelledItemsCompletedForTesting(items);

      expect(allCompleted, isFalse,
          reason: 'An order with only cancelled items should not transition to prepared');
    });
  });

  group('KDS Pass 4 Audit - Recall Flow & Timestamp Reversion', () {
    test('Recalling a served order cleans up servedAt, completedAt, preparedAt and marks recalledAt', () {
      final servedOrder = <String, dynamic>{
        'id': 'ord_served_99',
        'status': AppConstants.statusServed,
        'orderStatus': 'served',
        'servedAt': Timestamp.fromDate(DateTime(2026, 9, 21, 14, 30)),
        'completedAt': Timestamp.fromDate(DateTime(2026, 9, 21, 14, 30)),
        'preparedAt': Timestamp.fromDate(DateTime(2026, 9, 21, 14, 20)),
        'Order_type': 'dine_in',
        'tableId': 'tbl_4',
        'items': [
          {
            'name': 'Steak',
            'kdsCompleted': true,
            'completed': true,
            'kdsCompletedAt': Timestamp.now(),
            'kdsCompletedBy': 'chef_001',
          },
        ],
        'completedItems': [0],
        'completedItemLineIds': ['line_steak_1'],
      };

      final update = PosFirestoreMutationService.kdsTransitionUpdateForTesting(
        data: servedOrder,
        action: AppConstants.statusPreparing,
        actor: testActor,
      );

      expect(update['status'], equals(AppConstants.statusPreparing));
      expect(update['orderStatus'], equals(AppConstants.statusPreparing));
      expect(update['servedAt'], equals(FieldValue.delete()),
          reason: 'servedAt must be deleted on recall');
      expect(update['completedAt'], equals(FieldValue.delete()),
          reason: 'completedAt must be deleted on recall');
      expect(update['preparedAt'], equals(FieldValue.delete()),
          reason: 'preparedAt must be deleted on recall');
      expect(update['recalledAt'], isNotNull,
          reason: 'recalledAt timestamp must be recorded');
      expect(update['completedItems'], isEmpty);
      expect(update['completedItemLineIds'], isEmpty);

      final resetItems = update['items'] as List;
      expect(resetItems.first['kdsCompleted'], isFalse);
      expect(resetItems.first['completed'], isFalse);
      expect(resetItems.first.containsKey('kdsCompletedAt'), isFalse);
      expect(resetItems.first.containsKey('kdsCompletedBy'), isFalse);
    });

    test('Non-dine-in order handed over in kitchen preserves global status and clears orderStatus', () {
      final takeawayOrder = <String, dynamic>{
        'id': 'ord_takeaway_1',
        'status': 'preparing',
        'orderStatus': 'preparing',
        'Order_type': 'takeaway',
        'items': [
          {'name': 'Shawarma Wrap', 'quantity': 2}
        ],
      };

      final update = PosFirestoreMutationService.kdsTransitionUpdateForTesting(
        data: takeawayOrder,
        action: AppConstants.statusServed,
        actor: testActor,
      );

      expect(update['orderStatus'], equals(AppConstants.statusServed));
      expect(update.containsKey('status'), isFalse,
          reason: 'Takeaway orders must retain top-level status for cashier/collection workflow');
      expect(update.containsKey('timestamps.kds_handed_over'), isTrue);
    });
  });

  group('KDS Pass 4 Audit - Station Item Routing & Multi-Station Highlights', () {
    test('KdsData.isItemForStation routes categories accurately to designated stations', () {
      final barItem = {'name': 'Fresh Lemon Mint', 'category': 'Juices & Beverages'};
      final cocktailItem = {'name': 'Virgin Mojito', 'category': 'Mocktails'};
      final grillItem = {'name': 'Shish Tawook', 'category': 'Tandoor & Grill'};
      final steakItem = {'name': 'Ribeye Steak', 'category': 'Steaks & BBQ'};
      final pantryItem = {'name': 'Greek Salad', 'category': 'Cold Appetizers'};
      final dessertItem = {'name': 'Baklava', 'category': 'Desserts'};

      // Station Bar
      expect(KdsData.isItemForStation(barItem, 'Bar'), isTrue);
      expect(KdsData.isItemForStation(cocktailItem, 'Bar'), isTrue);
      expect(KdsData.isItemForStation(grillItem, 'Bar'), isFalse);
      expect(KdsData.isItemForStation(pantryItem, 'Bar'), isFalse);

      // Station Grill
      expect(KdsData.isItemForStation(grillItem, 'Grill'), isTrue);
      expect(KdsData.isItemForStation(steakItem, 'Grill'), isTrue);
      expect(KdsData.isItemForStation(barItem, 'Grill'), isFalse);

      // Station Pantry
      expect(KdsData.isItemForStation(pantryItem, 'Pantry'), isTrue);
      expect(KdsData.isItemForStation(dessertItem, 'Pantry'), isTrue);
      expect(KdsData.isItemForStation(grillItem, 'Pantry'), isFalse);

      // Station Kitchen (general hot food)
      expect(KdsData.isItemForStation(grillItem, 'Kitchen'), isTrue);
      expect(KdsData.isItemForStation(barItem, 'Kitchen'), isFalse);

      // Explicit station override
      final explicitItem = {
        'name': 'Fried Calamari',
        'category': 'Appetizers',
        'station': 'Fryer',
      };
      expect(KdsData.isItemForStation(explicitItem, 'Fryer'), isTrue);
    });

    test('KdsData.isOrderForStation filters multi-item tickets for station visibility', () {
      final multiStationOrder = {
        'items': [
          {'name': 'Grilled Chicken', 'category': 'Grill'},
          {'name': 'Mango Smoothie', 'category': 'Beverages'},
        ],
      };

      expect(KdsData.isOrderForStation(multiStationOrder, 'All Stations'), isTrue);
      expect(KdsData.isOrderForStation(multiStationOrder, 'Grill'), isTrue);
      expect(KdsData.isOrderForStation(multiStationOrder, 'Bar'), isTrue);
      expect(KdsData.isOrderForStation(multiStationOrder, 'Pantry'), isFalse);
    });
  });

  group('KDS Pass 4 Audit - Thermal KOT Add-On Round Banner Logic', () {
    test('Calculates first new addon item boundary correctly when previousItemCount > 0', () {
      const bool hasActiveAddOns = true;
      const int previousItemCount = 2;
      const int addOnRound = 2;

      bool isFirstNewAddon(int index) {
        return hasActiveAddOns &&
            ((previousItemCount > 0 && index == previousItemCount) ||
                (previousItemCount <= 0 && addOnRound > 1 && index == 0));
      }

      bool isPriorRound(int index) {
        return hasActiveAddOns && previousItemCount > 0 && index < previousItemCount;
      }

      expect(isPriorRound(0), isTrue);
      expect(isPriorRound(1), isTrue);
      expect(isPriorRound(2), isFalse);

      expect(isFirstNewAddon(0), isFalse);
      expect(isFirstNewAddon(1), isFalse);
      expect(isFirstNewAddon(2), isTrue,
          reason: 'Index 2 is the boundary for the new add-on batch banner');
      expect(isFirstNewAddon(3), isFalse);
    });

    test('Safely triggers add-on banner at index 0 when previousItemCount is unpopulated or 0', () {
      const bool hasActiveAddOns = true;
      const int previousItemCount = 0;
      const int addOnRound = 2;

      bool isFirstNewAddon(int index) {
        return hasActiveAddOns &&
            ((previousItemCount > 0 && index == previousItemCount) ||
                (previousItemCount <= 0 && addOnRound > 1 && index == 0));
      }

      expect(isFirstNewAddon(0), isTrue,
          reason: 'If previousItemCount was 0 on an addOnRound > 1 ticket, the banner must display at index 0');
      expect(isFirstNewAddon(1), isFalse);
    });
  });
}
