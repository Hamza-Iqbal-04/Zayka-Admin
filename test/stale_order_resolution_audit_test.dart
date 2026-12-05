import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/core/ConnectionUtils.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/stale_order_resolution_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Stale Order System - Comprehensive Audit Suite', () {
    final now = DateTime.utc(2026, 9, 3, 14, 0, 0);

    test('categorizes active orders into 4 stale tiers accurately', () {
      final orders = <Map<String, dynamic>>[
        {
          'id': 'ord_warning',
          'orderType': 'delivery',
          'status': 'preparing',
          'totalAmount': 50.0,
          'lastUpdated': now.subtract(const Duration(minutes: 45)),
        },
        {
          'id': 'ord_stale',
          'orderType': 'takeaway',
          'status': 'prepared',
          'totalAmount': 75.0,
          'lastUpdated': now.subtract(const Duration(hours: 2)),
        },
        {
          'id': 'ord_critical',
          'orderType': 'pickup',
          'status': 'preparing',
          'totalAmount': 120.0,
          'lastUpdated': now.subtract(const Duration(hours: 6)),
        },
        {
          'id': 'ord_dead',
          'orderType': 'delivery',
          'status': 'pending',
          'totalAmount': 200.0,
          'lastUpdated': now.subtract(const Duration(hours: 26)),
        },
        {
          'id': 'ord_fresh',
          'orderType': 'delivery',
          'status': 'preparing',
          'totalAmount': 30.0,
          'lastUpdated': now.subtract(const Duration(minutes: 10)),
        },
      ];

      final summary = StaleOrderResolutionService.getStaleOrderSummary(
        orders,
        now: now,
      );

      expect(summary.totalCount, 4);
      expect(summary.totalValue, 445.0);

      final deadGroup = summary.groups.firstWhere((g) => g.tier == StaleOrderResolutionService.tierDead);
      expect(deadGroup.orderIds, ['ord_dead']);
      expect(deadGroup.totalValue, 200.0);

      final criticalGroup = summary.groups.firstWhere((g) => g.tier == StaleOrderResolutionService.tierCritical);
      expect(criticalGroup.orderIds, ['ord_critical']);
      expect(criticalGroup.totalValue, 120.0);

      final staleGroup = summary.groups.firstWhere((g) => g.tier == StaleOrderResolutionService.tierStale);
      expect(staleGroup.orderIds, ['ord_stale']);
      expect(staleGroup.totalValue, 75.0);

      final warningGroup = summary.groups.firstWhere((g) => g.tier == StaleOrderResolutionService.tierWarning);
      expect(warningGroup.orderIds, ['ord_warning']);
      expect(warningGroup.totalValue, 50.0);
    });

    test('excludes cancelled orders from all stale tiers', () {
      final orders = <Map<String, dynamic>>[
        {
          'id': 'ord_cancelled',
          'orderType': 'delivery',
          'status': AppConstants.statusCancelled,
          'totalAmount': 90.0,
          'lastUpdated': now.subtract(const Duration(hours: 5)),
        },
      ];

      final summary = StaleOrderResolutionService.getStaleOrderSummary(
        orders,
        now: now,
      );

      expect(summary.totalCount, 0);
      expect(summary.totalValue, 0.0);
    });

    test('Dine-In orders with completed kitchen stage remain in stale list if table is actively occupied', () {
      final orders = <Map<String, dynamic>>[
        {
          'id': 'ord_dinein_stuck_table',
          'orderType': AppConstants.orderTypeDineIn,
          'status': 'completed',
          'orderStatus': '', // No explicit orderStatus means table occupancy is active
          'tableId': 'table_01',
          'isPaid': true,
          'paymentStatus': 'paid',
          'totalAmount': 150.0,
          'lastUpdated': now.subtract(const Duration(hours: 3)),
        },
        {
          'id': 'ord_delivery_completed',
          'orderType': AppConstants.orderTypeDelivery,
          'status': 'completed',
          'totalAmount': 60.0,
          'lastUpdated': now.subtract(const Duration(hours: 3)),
        },
      ];

      final summary = StaleOrderResolutionService.getStaleOrderSummary(
        orders,
        now: now,
      );

      // Delivery completed is excluded, but Dine-In occupied table is included
      expect(summary.totalCount, 1);
      final staleGroup = summary.groups.firstWhere((g) => g.tier == StaleOrderResolutionService.tierStale);
      expect(staleGroup.orderIds, ['ord_dinein_stuck_table']);
      expect(staleGroup.totalValue, 150.0);
    });

    test('staleElapsedMinutes returns 9999 sentinel when no timestamps exist', () {
      final noTimeData = <String, dynamic>{
        'id': 'ord_no_time',
        'orderType': 'delivery',
        'status': 'pending',
      };

      expect(
        PosOrderLifecycle.staleElapsedMinutes(noTimeData, now: now),
        PosOrderLifecycle.staleMissingTimestampMinutes,
      );

      final withTimeData = <String, dynamic>{
        'id': 'ord_with_time',
        'orderType': 'delivery',
        'status': 'pending',
        'createdAt': now.subtract(const Duration(minutes: 90)),
      };

      expect(
        PosOrderLifecycle.staleElapsedMinutes(withTimeData, now: now),
        90,
      );
    });

    test('resolveSingleOrder rejects unauthorized non-manager actors', () async {
      ConnectionUtils.isMockOnline = true;

      const nonManagerActor = PosMutationActor(
        id: 'waiter_1',
        name: 'Waiter One',
        role: 'waiter',
        isManager: false,
        isSuperAdmin: false,
      );

      final orderData = <String, dynamic>{
        'id': 'ord_unauthorized_test',
        'status': 'preparing',
        'orderType': 'takeaway',
        'totalAmount': 40.0,
      };

      expect(
        () => StaleOrderResolutionService.resolveSingleOrder(
          orderId: 'ord_unauthorized_test',
          data: orderData,
          resolution: 'cancel',
          actor: nonManagerActor,
        ),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Manager or Admin access required'),
        )),
      );

      ConnectionUtils.isMockOnline = null;
    });

    test('resolveSingleOrder rejects force cancelling paid orders', () async {
      ConnectionUtils.isMockOnline = true;

      const managerActor = PosMutationActor(
        id: 'mgr_1',
        name: 'Manager One',
        role: 'manager',
        isManager: true,
        isSuperAdmin: false,
      );

      final paidOrderData = <String, dynamic>{
        'id': 'ord_paid_test',
        'status': 'preparing',
        'orderType': 'delivery',
        'isPaid': true,
        'paymentStatus': 'paid',
        'totalAmount': 80.0,
      };

      expect(
        () => StaleOrderResolutionService.resolveSingleOrder(
          orderId: 'ord_paid_test',
          data: paidOrderData,
          resolution: 'cancel',
          actor: managerActor,
        ),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Cannot cancel a paid order'),
        )),
      );

      ConnectionUtils.isMockOnline = null;
    });

    test('resolveSingleOrder rejects marking unpaid orders complete without forceMode', () async {
      ConnectionUtils.isMockOnline = true;

      const managerActor = PosMutationActor(
        id: 'mgr_1',
        name: 'Manager One',
        role: 'manager',
        isManager: true,
        isSuperAdmin: false,
      );

      final unpaidOrderData = <String, dynamic>{
        'id': 'ord_unpaid_test',
        'status': 'preparing',
        'orderType': 'dine_in',
        'isPaid': false,
        'paymentStatus': 'unpaid',
        'totalAmount': 80.0,
      };

      expect(
        () => StaleOrderResolutionService.resolveSingleOrder(
          orderId: 'ord_unpaid_test',
          data: unpaidOrderData,
          resolution: 'complete',
          actor: managerActor,
          forceMode: false,
        ),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Cannot mark an unpaid order complete'),
        )),
      );

      ConnectionUtils.isMockOnline = null;
    });

    test('resolveSingleOrder and bulkResolveStaleOrders enforce online connectivity', () async {
      ConnectionUtils.isMockOnline = false;

      const managerActor = PosMutationActor(
        id: 'mgr_1',
        name: 'Manager One',
        role: 'manager',
        isManager: true,
        isSuperAdmin: false,
      );

      final orderData = <String, dynamic>{
        'id': 'ord_offline_test',
        'status': 'preparing',
        'orderType': 'takeaway',
        'totalAmount': 40.0,
      };

      expect(
        () => StaleOrderResolutionService.resolveSingleOrder(
          orderId: 'ord_offline_test',
          data: orderData,
          resolution: 'cancel',
          actor: managerActor,
        ),
        throwsA(isA<OfflineOperationException>()),
      );

      expect(
        () => StaleOrderResolutionService.bulkResolveStaleOrders(
          branchIds: ['branch_1'],
          actor: managerActor,
        ),
        throwsA(isA<OfflineOperationException>()),
      );

      ConnectionUtils.isMockOnline = null;
    });
  });
}
