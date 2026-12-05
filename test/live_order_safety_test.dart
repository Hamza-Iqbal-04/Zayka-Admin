import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/orders/live_order_safety.dart';

void main() {
  group('LiveOrderReadModel', () {
    test('terminal status wins over stale orderStatus', () {
      final cancelled = LiveOrderReadModel(
        id: 'order-1',
        data: const {
          'status': 'cancelled',
          'orderStatus': 'pending',
        },
      );
      expect(cancelled.status, AppConstants.statusCancelled);
      expect(cancelled.isTerminalForActions, isTrue);

      final stalePrimary = LiveOrderReadModel(
        id: 'order-2',
        data: const {
          'status': 'pending',
          'orderStatus': 'refunded',
        },
      );
      expect(stalePrimary.status, AppConstants.statusRefunded);
      expect(stalePrimary.isTerminalForActions, isTrue);
    });

    test('normalizes legacy status and parses tolerant values', () {
      final date = DateTime.utc(2026, 6, 10, 12, 30);
      final order = LiveOrderReadModel(
        id: 'order-3',
        data: {
          'status': 'pickedup',
          'timestamp': Timestamp.fromDate(date),
          'totalAmount': '42.50',
          'branchIds': ['b1', ' b2 ', ''],
          'items': [
            {'name': 'Coffee', 'quantity': '2'},
            'bad-row',
          ],
        },
      );

      expect(order.status, AppConstants.statusPickedUp);
      expect(
          order.timestamp?.millisecondsSinceEpoch, date.millisecondsSinceEpoch);
      expect(order.totalAmount, 42.50);
      expect(order.branchIds, ['b1', 'b2']);
      expect(LiveOrderReadModel.mapListFrom(order.data['items']).length, 1);
    });

    test('branch access is strict except legacy branchless orders', () {
      final branchOrder = LiveOrderReadModel(
        id: 'order-4',
        data: const {
          'branchIds': ['branch-a']
        },
      );
      expect(branchOrder.hasBranchAccess(['branch-a']), isTrue);
      expect(branchOrder.hasBranchAccess(['branch-b']), isFalse);
      expect(branchOrder.hasBranchAccess([], hasAllBranchAccess: true), isTrue);

      final legacyOrder = LiveOrderReadModel(
        id: 'order-5',
        data: const {},
      );
      expect(legacyOrder.hasBranchAccess(['branch-a']), isTrue);
    });

    test('guards block stale terminal actions with friendly exceptions', () {
      final order = LiveOrderReadModel(
        id: 'order-6',
        data: const {
          'status': 'paid',
          'branchIds': ['branch-a'],
        },
      );

      expect(
        () => LiveOrderReadModel.ensureCanUpdateStatus(
          order,
          AppConstants.statusPreparing,
          ['branch-a'],
        ),
        throwsA(isA<LiveOrderSafetyException>()),
      );
      expect(
        LiveOrderReadModel.friendlyError(
          const LiveOrderSafetyException('Already handled.'),
        ),
        'Already handled.',
      );
    });
  });
}
