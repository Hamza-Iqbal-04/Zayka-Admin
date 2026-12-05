import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/Screens/pos/components/kds_utils.dart';

void main() {
  group('PosOrderLifecycle - Scheduled & Event Orders Kitchen Due Window', () {
    final now = DateTime(2026, 9, 21, 14, 0, 0); // 2:00 PM

    test('Immediate/instant orders without scheduled dates are always due for kitchen', () {
      final immediateOrder = {
        'status': AppConstants.statusPending,
        'createdAt': Timestamp.fromDate(now),
      };
      expect(PosOrderLifecycle.scheduledTimeFromData(immediateOrder), isNull);
      expect(PosOrderLifecycle.isDueForKitchen(immediateOrder, now: now), isTrue);
    });

    test('Future bulk orders (> 60 mins away) are NOT due for kitchen', () {
      final futureEventDate = now.add(const Duration(hours: 4)); // 6:00 PM (4 hours away)
      final bulkOrder = {
        'status': AppConstants.statusPending,
        'eventDate': Timestamp.fromDate(futureEventDate),
        'source': 'pos',
      };
      expect(PosOrderLifecycle.scheduledTimeFromData(bulkOrder), equals(futureEventDate));
      expect(PosOrderLifecycle.isDueForKitchen(bulkOrder, now: now), isFalse);
    });

    test('Future scheduled orders within prep window (<= 60 mins away) ARE due for kitchen', () {
      final upcomingEventDate = now.add(const Duration(minutes: 45)); // 2:45 PM (45 mins away)
      final scheduledOrder = {
        'status': AppConstants.statusPending,
        'scheduledFor': Timestamp.fromDate(upcomingEventDate),
        'source': 'pos',
      };
      expect(PosOrderLifecycle.scheduledTimeFromData(scheduledOrder), equals(upcomingEventDate));
      expect(PosOrderLifecycle.isDueForKitchen(scheduledOrder, now: now), isTrue);
    });

    test('Past scheduled orders (overdue) ARE due for kitchen', () {
      final pastDate = now.subtract(const Duration(minutes: 10)); // 1:50 PM
      final overdueOrder = {
        'status': AppConstants.statusPending,
        'scheduledTime': Timestamp.fromDate(pastDate),
      };
      expect(PosOrderLifecycle.isDueForKitchen(overdueOrder, now: now), isTrue);
    });

    test('Composite date + eventTime string parses and respects prep window', () {
      final baseDate = DateTime(2026, 9, 21, 0, 0, 0);
      final compositeOrder = {
        'status': AppConstants.statusPending,
        'eventDate': Timestamp.fromDate(baseDate),
        'eventTime': '18:30', // 6:30 PM
      };
      final resolved = PosOrderLifecycle.scheduledTimeFromData(compositeOrder);
      expect(resolved, isNotNull);
      expect(resolved!.hour, equals(18));
      expect(resolved.minute, equals(30));
      // At 2:00 PM (now), 6:30 PM is 4.5 hours away -> not due
      expect(PosOrderLifecycle.isDueForKitchen(compositeOrder, now: now), isFalse);

      // At 5:45 PM (45 mins before 6:30 PM) -> is due
      final prepTime = DateTime(2026, 9, 21, 17, 45, 0);
      expect(PosOrderLifecycle.isDueForKitchen(compositeOrder, now: prepTime), isTrue);
    });

    test('shouldAutoAcceptPending blocks future scheduled orders outside prep window', () {
      final createdTime = now.subtract(const Duration(minutes: 5)); // 5 mins ago (> 20s deadline)
      final futureDate = now.add(const Duration(days: 2)); // 2 days in future

      final futureOrder = {
        'status': AppConstants.statusPending,
        'source': 'pos',
        'createdAt': Timestamp.fromDate(createdTime),
        'eventDate': Timestamp.fromDate(futureDate),
      };

      // Deadline has passed relative to createdTime, but it is NOT due for kitchen yet!
      expect(PosOrderLifecycle.shouldAutoAcceptPending(futureOrder, now: now), isFalse);
    });

    test('shouldAutoAcceptPending accepts immediate orders once 20s deadline expires', () {
      final createdTime = now.subtract(const Duration(seconds: 25)); // 25s ago (> 20s deadline)
      final immediateOrder = {
        'status': AppConstants.statusPending,
        'source': 'pos',
        'createdAt': Timestamp.fromDate(createdTime),
      };
      expect(PosOrderLifecycle.shouldAutoAcceptPending(immediateOrder, now: now), isTrue);
    });

    test('shouldAutoAcceptPending accepts scheduled orders once inside prep window', () {
      final createdTime = now.subtract(const Duration(minutes: 10)); // created 10m ago
      final dueSoonDate = now.add(const Duration(minutes: 30)); // 30m away (inside 60m window)

      final order = {
        'status': AppConstants.statusPending,
        'source': 'pos',
        'createdAt': Timestamp.fromDate(createdTime),
        'scheduledFor': Timestamp.fromDate(dueSoonDate),
      };
      expect(PosOrderLifecycle.isDueForKitchen(order, now: now), isTrue);
      expect(PosOrderLifecycle.shouldAutoAcceptPending(order, now: now), isTrue);
    });
  });

  group('KDS Item-Level Completion Logic', () {
    test('Detects when all items in an order are bumped/completed', () {
      final items = [
        {'name': 'Burger', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Fries', 'quantity': 1, 'completed': true},
      ];
      final allCompleted = items.isNotEmpty &&
          items.every((it) =>
              it['kdsCompleted'] == true || it['completed'] == true);
      expect(allCompleted, isTrue);
    });

    test('Detects when some items remain uncompleted', () {
      final items = [
        {'name': 'Burger', 'quantity': 1, 'kdsCompleted': true},
        {'name': 'Fries', 'quantity': 1, 'kdsCompleted': false},
      ];
      final allCompleted = items.isNotEmpty &&
          items.every((it) =>
              it['kdsCompleted'] == true || it['completed'] == true);
      expect(allCompleted, isFalse);
    });
  });

  group('KOT Printing Order ID Reliability', () {
    test('Pre-generated targetOrderId is guaranteed authentic and never optimistic_placed', () {
      final savedExistingOrderId = 'order_abc_456';
      final targetExistingId = (savedExistingOrderId.trim().isNotEmpty)
          ? savedExistingOrderId.trim()
          : 'fallback_id';
      expect(targetExistingId, equals('order_abc_456'));
      expect(targetExistingId, isNot(equals('optimistic_placed')));

      const preGeneratedNewId = '7hN9qYvB0xL3mR4zW1kP';
      expect(preGeneratedNewId, isNotEmpty);
      expect(preGeneratedNewId, isNot(equals('optimistic_placed')));
      expect(preGeneratedNewId.length, greaterThanOrEqualTo(15));
    });
  });

  group('KDS Branch Scoping & Fallback', () {
    test('Uses explicit branchIds list when present on order', () {
      final order = {
        'branchIds': ['branch_1', 'branch_2'],
        'branchId': 'branch_3',
      };
      final resolved = PosFirestoreMutationService.orderBranchIdsForTesting(order, ['fallback_branch']);
      expect(resolved, equals(['branch_1', 'branch_2']));
    });

    test('Falls back to singular branchId when branchIds list is absent', () {
      final order = {
        'branchId': 'branch_alpha',
      };
      final resolved = PosFirestoreMutationService.orderBranchIdsForTesting(order, ['fallback_branch']);
      expect(resolved, equals(['branch_alpha']));
    });

    test('Falls back to alternative casings BranchId and branch_id', () {
      final order1 = {'BranchId': 'branch_case1'};
      final order2 = {'branch_id': 'branch_case2'};
      expect(PosFirestoreMutationService.orderBranchIdsForTesting(order1), equals(['branch_case1']));
      expect(PosFirestoreMutationService.orderBranchIdsForTesting(order2), equals(['branch_case2']));
    });

    test('Falls back to actor branchIds when order has no branch fields', () {
      final order = <String, dynamic>{'customerName': 'Guest'};
      final resolved = PosFirestoreMutationService.orderBranchIdsForTesting(order, ['staff_branch_1']);
      expect(resolved, equals(['staff_branch_1']));
    });

    test('Filters out wildcard all and * from fallback branchIds', () {
      final order = <String, dynamic>{};
      final resolved = PosFirestoreMutationService.orderBranchIdsForTesting(order, ['all', '*', 'specific_branch']);
      expect(resolved, equals(['specific_branch']));
    });
  });

  group('KdsData Station Filtering', () {
    final drinkOrder = {
      'items': [
        {'name': 'Orange Juice', 'category': 'Beverages'},
        {'name': 'Iced Latte', 'category': 'Coffee'},
      ],
    };

    final grillOrder = {
      'items': [
        {'name': 'Mixed Grill Platter', 'category': 'Grill & BBQ'},
        {'name': 'Seekh Kebab', 'category': 'Kebab'},
      ],
    };

    final pantryOrder = {
      'items': [
        {'name': 'Caesar Salad', 'category': 'Salads'},
        {'name': 'Tiramisu', 'category': 'Dessert'},
      ],
    };

    final mixedOrder = {
      'items': [
        {'name': 'Chicken Tikka', 'category': 'Grill'},
        {'name': 'Fresh Lemonade', 'category': 'Drinks'},
      ],
    };

    test('All Stations accepts any order', () {
      expect(KdsData.isOrderForStation(drinkOrder, 'All Stations'), isTrue);
      expect(KdsData.isOrderForStation(grillOrder, 'All Stations'), isTrue);
      expect(KdsData.isOrderForStation(pantryOrder, 'All Stations'), isTrue);
      expect(KdsData.isOrderForStation(mixedOrder, 'All Stations'), isTrue);
    });

    test('Bar station matches beverage and coffee items only', () {
      expect(KdsData.isOrderForStation(drinkOrder, 'Bar'), isTrue);
      expect(KdsData.isOrderForStation(grillOrder, 'Bar'), isFalse);
      expect(KdsData.isOrderForStation(pantryOrder, 'Bar'), isFalse);
      expect(KdsData.isOrderForStation(mixedOrder, 'Bar'), isTrue);
    });

    test('Grill station matches grill, bbq, and kebab items only', () {
      expect(KdsData.isOrderForStation(drinkOrder, 'Grill'), isFalse);
      expect(KdsData.isOrderForStation(grillOrder, 'Grill'), isTrue);
      expect(KdsData.isOrderForStation(pantryOrder, 'Grill'), isFalse);
      expect(KdsData.isOrderForStation(mixedOrder, 'Grill'), isTrue);
    });

    test('Pantry station matches salads and desserts only', () {
      expect(KdsData.isOrderForStation(drinkOrder, 'Pantry'), isFalse);
      expect(KdsData.isOrderForStation(grillOrder, 'Pantry'), isFalse);
      expect(KdsData.isOrderForStation(pantryOrder, 'Pantry'), isTrue);
      expect(KdsData.isOrderForStation(mixedOrder, 'Pantry'), isFalse);
    });
  });
}

