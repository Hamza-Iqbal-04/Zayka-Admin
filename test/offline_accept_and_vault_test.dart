import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mdd/Screens/core/ConnectionUtils.dart';
import 'package:mdd/Screens/pos/components/offline_vault_recovery_dialog.dart';
import 'package:mdd/services/pos/offline_pos_storage_queue.dart';
import 'package:mdd/services/pos/pos_deduplication_service.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';

class _FakeDeduplicationService extends PosDeduplicationService {
  List<PosCollisionCheckResult> results;
  final List<String> discardedIds = [];
  bool failDiscard = false;
  bool failForcePush = false;

  _FakeDeduplicationService({required this.results})
      : super(connectivityChecker: () async => true);

  @override
  Future<List<PosCollisionCheckResult>> checkAllPending({
    String? branchId,
    bool? assumeOnline,
  }) async {
    return List<PosCollisionCheckResult>.from(results);
  }

  @override
  Future<void> discardDuplicate(QueuedOfflineOrder order) async {
    if (failDiscard) {
      throw StateError('Disk locked');
    }
    discardedIds.add(order.localVaultId);
    results = results
        .where((c) => c.queuedOrder.localVaultId != order.localVaultId)
        .toList();
  }

  @override
  Future<PosSubmitResult> forcePushOrder({
    required QueuedOfflineOrder order,
    required PosMutationActor actor,
    bool markForcePushed = true,
  }) async {
    if (failForcePush) {
      throw StateError('Server rejected order');
    }
    results = results
        .where((c) => c.queuedOrder.localVaultId != order.localVaultId)
        .toList();
    return PosSubmitResult(
      orderId: 'cloud_${order.localVaultId}',
      orderIds: ['cloud_${order.localVaultId}'],
      offlineQueued: false,
      appended: false,
      addOnRound: 1,
    );
  }
}

QueuedOfflineOrder _makeQueuedOrder({
  required String id,
  String branchId = 'branch_1',
  String? customerName = 'Ali',
  String? customerPhone,
  List<dynamic>? items,
}) {
  return QueuedOfflineOrder(
    localVaultId: id,
    branchId: branchId,
    terminalDeviceId: 'pos_term_test',
    createdAt: DateTime(2026, 12, 23, 14, 0),
    orderPayload: {
      'items': items ??
          [
            {'name': 'Chicken Lauriat', 'quantity': 2},
          ],
      'totalAmount': 55.0,
    },
    semanticFingerprint: 'fp_$id',
    orderType: 'takeaway',
    customerName: customerName,
    customerPhone: customerPhone,
    totalAmount: 55.0,
    itemCount: 2,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PosFirestoreMutationService.validateKdsTransition', () {
    const cashier = PosMutationActor(
      id: 'staff_1',
      name: 'Cashier',
      role: 'cashier',
      branchIds: ['branch_1'],
      isManager: false,
      isSuperAdmin: false,
    );

    const manager = PosMutationActor(
      id: 'mgr_1',
      name: 'Manager',
      role: 'manager',
      branchIds: ['branch_1'],
      isManager: true,
      isSuperAdmin: false,
    );

    test('allows cashier to accept a pending offline order into preparing', () {
      final isRecall = PosFirestoreMutationService.validateKdsTransition(
        data: {
          'status': 'pending',
          'orderStatus': 'pending',
          'offlineCreated': true,
          'offlineSyncStatus': 'pending_upload',
        },
        action: 'preparing',
        actor: cashier,
        cleanOrderId: 'ord_offline_1',
      );
      expect(isRecall, isFalse);
    });

    test('blocks cashier from cancelling a paid order', () {
      expect(
        () => PosFirestoreMutationService.validateKdsTransition(
          data: {
            'status': 'preparing',
            'paymentStatus': 'paid',
            'isPaid': true,
          },
          action: '__kds_cancel_order__',
          actor: cashier,
          cleanOrderId: 'ord_paid_1',
        ),
        throwsStateError,
      );
    });

    test('allows manager to cancel a paid order', () {
      expect(
        () => PosFirestoreMutationService.validateKdsTransition(
          data: {
            'status': 'preparing',
            'paymentStatus': 'paid',
            'isPaid': true,
          },
          action: '__kds_cancel_order__',
          actor: manager,
          cleanOrderId: 'ord_paid_1',
        ),
        returnsNormally,
      );
    });

    test('blocks transitioning an already cancelled order unless dismissing', () {
      expect(
        () => PosFirestoreMutationService.validateKdsTransition(
          data: {'status': 'cancelled', 'orderStatus': 'cancelled'},
          action: 'preparing',
          actor: manager,
          cleanOrderId: 'ord_cancel_1',
        ),
        throwsStateError,
      );
      expect(
        () => PosFirestoreMutationService.validateKdsTransition(
          data: {'status': 'cancelled', 'orderStatus': 'cancelled'},
          action: 'dismiss_cancelled',
          actor: cashier,
          cleanOrderId: 'ord_cancel_1',
        ),
        returnsNormally,
      );
    });

    test('blocks recalling a refunded order', () {
      expect(
        () => PosFirestoreMutationService.validateKdsTransition(
          data: {'status': 'refunded', 'orderStatus': 'refunded'},
          action: 'preparing',
          actor: manager,
          cleanOrderId: 'ord_ref_1',
          extraUpdates: {'isRecall': true},
        ),
        throwsStateError,
      );
    });

    test('blocks advancing order flagged for pricing integrity review', () {
      expect(
        () => PosFirestoreMutationService.validateKdsTransition(
          data: {
            'status': 'pending',
            'pricingIntegrityFailed': true,
          },
          action: 'preparing',
          actor: manager,
          cleanOrderId: 'ord_fraud_1',
        ),
        throwsStateError,
      );
    });
  });

  group('PosDeduplicationService offline & edge-case guards', () {
    test('returns staleRebootReview immediately when offline', () async {
      final dedup = PosDeduplicationService(
        connectivityChecker: () async => false,
      );
      final order = _makeQueuedOrder(id: 'vault_offline_1');
      final res = await dedup.checkOrderCollision(order);

      expect(res.collisionType, equals(PosCollisionType.staleRebootReview));
      expect(res.message.toLowerCase(), contains('offline'));
    });

    test('flags missing branchId instead of marking safe to push', () async {
      final dedup = PosDeduplicationService(
        connectivityChecker: () async => true,
      );
      final order = _makeQueuedOrder(id: 'vault_no_branch', branchId: '');
      final res = await dedup.checkOrderCollision(order);

      expect(res.collisionType, equals(PosCollisionType.staleRebootReview));
      expect(res.message.toLowerCase(), contains('branch'));
    });

    test('forcePushOrder refuses cleanly when offline', () async {
      final dedup = PosDeduplicationService(
        connectivityChecker: () async => false,
      );
      final order = _makeQueuedOrder(id: 'vault_push_offline');
      const actor = PosMutationActor(
        id: 'staff_1',
        role: 'cashier',
        branchIds: ['branch_1'],
      );
      await expectLater(
        dedup.forcePushOrder(order: order, actor: actor),
        throwsA(isA<StateError>().having(
          (e) => e.message.toLowerCase(),
          'message',
          contains('no internet'),
        )),
      );
    });

    test('discardDuplicate is idempotent for empty vault ID', () async {
      final dedup = PosDeduplicationService(
        connectivityChecker: () async => false,
      );
      await dedup.discardDuplicate(_makeQueuedOrder(id: '   '));
    });
  });

  group('OfflineVaultRecoveryDialog widget robustness', () {
    testWidgets(
      'disables cloud upload buttons offline, handles malformed items, and omits dangling bullet',
      (tester) async {
        final order = _makeQueuedOrder(
          id: 'vault_ui_1',
          customerName: 'Guest',
          customerPhone: null,
          items: [
            {'name': 'Pancit Canton', 'quantity': 1},
            'legacy_corrupted_item',
          ],
        );
        final fakeDedup = _FakeDeduplicationService(
          results: [
            PosCollisionCheckResult(
              queuedOrder: order,
              collisionType: PosCollisionType.staleRebootReview,
              message: 'Offline review required',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: OfflineVaultRecoveryDialog(
                branchId: 'branch_1',
                cashierName: 'Test Cashier',
                cashierId: 'staff_1',
                connectivityChecker: () async => false,
                deduplicationService: fakeDedup,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('offline_vault_status_banner')), findsOneWidget);
        expect(find.textContaining('currently offline'), findsOneWidget);
        expect(find.textContaining('1× Pancit Canton, legacy_corrupted_item'), findsOneWidget);
        expect(find.text('Guest'), findsOneWidget);
        expect(find.textContaining('•'), findsNothing);

        final syncBtn = tester.widget<ButtonStyleButton>(
          find.byKey(const Key('sync_vault_btn_vault_ui_1')),
        );
        final uploadAllBtn = tester.widget<ButtonStyleButton>(
          find.byKey(const Key('sync_all_valid_btn')),
        );
        final discardBtn = tester.widget<ButtonStyleButton>(
          find.byKey(const Key('discard_vault_btn_vault_ui_1')),
        );

        expect(syncBtn.onPressed, isNull);
        expect(uploadAllBtn.onPressed, isNull);
        expect(discardBtn.onPressed, isNotNull);
      },
    );

    testWidgets(
      'discard removes order immediately and displays inline success banner inside dialog',
      (tester) async {
        final order = _makeQueuedOrder(id: 'vault_disc_1');
        final fakeDedup = _FakeDeduplicationService(
          results: [
            PosCollisionCheckResult(
              queuedOrder: order,
              collisionType: PosCollisionType.duplicateOnAnotherDevice,
              message: 'Already placed on POS-2',
            ),
          ],
        );
        var changedCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: OfflineVaultRecoveryDialog(
                branchId: 'branch_1',
                cashierName: 'Test Cashier',
                cashierId: 'staff_1',
                connectivityChecker: () async => true,
                deduplicationService: fakeDedup,
                onOrdersChanged: () => changedCount++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('discard_vault_btn_vault_disc_1')));
        await tester.pumpAndSettle();

        expect(fakeDedup.discardedIds, equals(['vault_disc_1']));
        expect(changedCount, equals(1));
        expect(find.text('Vault Clean & Synchronized'), findsOneWidget);
        expect(find.byKey(const Key('offline_vault_status_banner')), findsOneWidget);
        expect(find.textContaining('removed from local vault'), findsOneWidget);
      },
    );

    testWidgets(
      'upload all valid syncs online and shows accurate summary banner',
      (tester) async {
        final order1 = _makeQueuedOrder(id: 'vault_sync_1');
        final order2 = _makeQueuedOrder(id: 'vault_sync_2');
        final fakeDedup = _FakeDeduplicationService(
          results: [
            PosCollisionCheckResult(
              queuedOrder: order1,
              collisionType: PosCollisionType.none,
              message: 'Safe to sync',
            ),
            PosCollisionCheckResult(
              queuedOrder: order2,
              collisionType: PosCollisionType.staleRebootReview,
              message: 'Review before sync',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: OfflineVaultRecoveryDialog(
                branchId: 'branch_1',
                cashierName: 'Manager',
                cashierId: 'mgr_1',
                isManager: true,
                connectivityChecker: () async => true,
                deduplicationService: fakeDedup,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('sync_all_valid_btn')));
        await tester.pumpAndSettle();

        expect(find.text('Vault Clean & Synchronized'), findsOneWidget);
        expect(find.textContaining('Successfully uploaded 2 order(s)'), findsOneWidget);
      },
    );
  });

  group('Offline hang prevention guards', () {
    tearDown(() {
      ConnectionUtils.clearOfflineHint();
      ConnectionUtils.isMockOnline = null;
    });

    test('markOfflineHint immediately forces hasInternetConnection false', () async {
      ConnectionUtils.markOfflineHint(duration: const Duration(seconds: 5));
      expect(await ConnectionUtils.hasInternetConnection(), isFalse);
      ConnectionUtils.clearOfflineHint();
    });

    test('enqueueOfflineWrite returns promptly when server ACK never resolves', () async {
      final neverCompletes = Completer<void>();
      final sw = Stopwatch()..start();
      await PosFirestoreMutationService.enqueueOfflineWriteForTesting(
        neverCompletes.future,
        label: 'test_never_acks',
        enqueueWindow: const Duration(milliseconds: 120),
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(1000));
    });

    test('enqueueOfflineWrite still surfaces immediate permission errors', () async {
      final failing = Future<void>.error(StateError('permission-denied'));
      await expectLater(
        PosFirestoreMutationService.enqueueOfflineWriteForTesting(
          failing,
          label: 'test_immediate_err',
          enqueueWindow: const Duration(milliseconds: 300),
        ),
        throwsStateError,
      );
    });
  });
}
