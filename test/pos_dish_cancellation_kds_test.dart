import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/components/kds_utils.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';

void main() {
  group('PosOrderLifecycle.isItemCancelled', () {
    test('detects isCancelled: true', () {
      expect(PosOrderLifecycle.isItemCancelled({'name': 'Dish A', 'isCancelled': true}), isTrue);
    });

    test('detects isVoided: true', () {
      expect(PosOrderLifecycle.isItemCancelled({'name': 'Dish A', 'isVoided': true}), isTrue);
    });

    test('detects status variations case-insensitively', () {
      expect(PosOrderLifecycle.isItemCancelled({'status': 'cancelled'}), isTrue);
      expect(PosOrderLifecycle.isItemCancelled({'status': 'CANCELLED'}), isTrue);
      expect(PosOrderLifecycle.isItemCancelled({'status': 'canceled'}), isTrue);
      expect(PosOrderLifecycle.isItemCancelled({'status': 'void'}), isTrue);
      expect(PosOrderLifecycle.isItemCancelled({'status': 'voided'}), isTrue);
      expect(PosOrderLifecycle.isItemCancelled({'status': 'rejected'}), isTrue);
    });

    test('detects itemStatus field', () {
      expect(PosOrderLifecycle.isItemCancelled({'itemStatus': 'cancelled'}), isTrue);
      expect(PosOrderLifecycle.isItemCancelled({'itemStatus': 'void'}), isTrue);
    });

    test('detects cancelledAt timestamp', () {
      expect(
        PosOrderLifecycle.isItemCancelled({
          'name': 'Dish A',
          'cancelledAt': '2026-09-23T12:00:00Z',
          'cancelledBy': 'Cashier 1',
        }),
        isTrue,
      );
    });

    test('returns false for normal active items', () {
      expect(
        PosOrderLifecycle.isItemCancelled({
          'name': 'Chicken Biryani',
          'quantity': 2,
          'price': 25.0,
          'kdsCompleted': false,
        }),
        isFalse,
      );
      expect(
        PosOrderLifecycle.isItemCancelled({
          'name': 'Burger',
          'status': 'preparing',
          'itemStatus': 'preparing',
        }),
        isFalse,
      );
    });

    test('returns false for non-map inputs', () {
      expect(PosOrderLifecycle.isItemCancelled(null), isFalse);
      expect(PosOrderLifecycle.isItemCancelled('not-a-map'), isFalse);
      expect(PosOrderLifecycle.isItemCancelled(123), isFalse);
    });
  });

  group('KdsData.isItemCancelled delegates to lifecycle', () {
    test('delegates properly for cancelled and active items', () {
      expect(KdsData.isItemCancelled({'isCancelled': true}), isTrue);
      expect(KdsData.isItemCancelled({'status': 'voided'}), isTrue);
      expect(KdsData.isItemCancelled({'name': 'Pizza'}), isFalse);
    });
  });

  group('PosOrderLifecycle.stageFromData with cancelled items', () {
    test('returns stageCancelled when all items in items array are cancelled', () {
      final orderData = {
        'status': AppConstants.statusPreparing,
        'orderStatus': AppConstants.statusPreparing,
        'items': [
          {'name': 'Dish 1', 'isCancelled': true},
          {'name': 'Dish 2', 'status': 'cancelled'},
        ],
      };
      expect(PosOrderLifecycle.stageFromData(orderData), PosOrderLifecycle.stageCancelled);
      expect(PosOrderLifecycle.isCancelled(orderData), isTrue);
    });

    test('preserves active kitchen stage when at least one item remains active', () {
      final orderData = {
        'status': AppConstants.statusPreparing,
        'orderStatus': AppConstants.statusPreparing,
        'items': [
          {'name': 'Dish 1', 'isCancelled': true},
          {'name': 'Dish 2', 'status': 'preparing', 'quantity': 1},
        ],
      };
      expect(PosOrderLifecycle.stageFromData(orderData), AppConstants.statusPreparing);
      expect(PosOrderLifecycle.isCancelled(orderData), isFalse);
    });
  });

  group('KDS Ticket Auto-Completion with Cancelled Items', () {
    test('areNonCancelledItemsCompletedForTesting excludes cancelled dishes from completion check', () {
      final items = [
        {
          'name': 'Active Dish 1',
          'kdsCompleted': true,
          'completed': true,
        },
        {
          'name': 'Cancelled Dish 2 (POS or QR)',
          'isCancelled': true,
          'kdsCompleted': false,
          'completed': false,
        },
        {
          'name': 'Voided Dish 3',
          'status': 'voided',
          'kdsCompleted': false,
          'completed': false,
        },
      ];

      // Active Dish 1 is completed. The other 2 are cancelled.
      // Order should count as allCompleted = true!
      expect(
        PosFirestoreMutationService.areNonCancelledItemsCompletedForTesting(items),
        isTrue,
      );
    });

    test('returns false if active item is not completed even when cancelled items exist', () {
      final items = [
        {
          'name': 'Active Dish 1',
          'kdsCompleted': false,
          'completed': false,
        },
        {
          'name': 'Cancelled Dish 2',
          'isCancelled': true,
        },
      ];
      expect(
        PosFirestoreMutationService.areNonCancelledItemsCompletedForTesting(items),
        isFalse,
      );
    });
  });
}
