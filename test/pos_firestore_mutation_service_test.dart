import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_models.dart';

void main() {
  group('PosFirestoreMutationService.allocatePaymentAcrossAmounts', () {
    test('allocates recorded split tenders across multiple POS orders', () {
      final payment = PosPayment(
        method: 'split',
        amount: 125,
        change: 5,
        appliedAmount: 120,
        splits: [
          PosPayment(method: 'cash', label: 'Cash drawer', amount: 50),
          PosPayment(
              method: 'card', label: 'Terminal note', amount: 75, change: 5),
        ],
      );

      final allocations =
          PosFirestoreMutationService.allocatePaymentAcrossAmounts(
        payment: payment,
        dueAmounts: const [30, 90],
      );

      expect(allocations, hasLength(2));
      expect(allocations.first.appliedAmount, 30);
      expect(allocations.first.method, 'cash');
      expect(allocations.last.method, 'split');
      expect(allocations.last.appliedAmount, 90);
      expect(allocations.last.amount, 95);
      expect(allocations.last.change, 5);
      expect(
          allocations.last.splits.map((part) => part.method), ['cash', 'card']);
    });

    test('rejects payment totals that do not match outstanding amount', () {
      final payment = PosPayment(
        method: 'cash',
        amount: 100,
        appliedAmount: 100,
      );

      expect(
        () => PosFirestoreMutationService.allocatePaymentAcrossAmounts(
          payment: payment,
          dueAmounts: const [40, 30],
        ),
        throwsStateError,
      );
    });
  });

  group('PosFirestoreMutationService.operationPayloadForTesting', () {
    test('builds an idempotent branch-scoped POS ledger record', () {
      const actor = PosMutationActor(
        id: 'cashier@example.com',
        uid: 'uid-123',
        role: 'cashier',
        branchIds: ['b1'],
      );

      final payload = PosFirestoreMutationService.operationPayloadForTesting(
        operationId: 'pay b1/order 7',
        type: 'payment_finalize',
        status: 'pending',
        branchIds: const ['b1', 'b1', ''],
        orderIds: const ['order-7'],
        actor: actor,
        payload: const {'amount': 42.5},
        result: const {'offlineQueued': true},
      );

      expect(payload['operationId'], 'pay_b1_order_7');
      expect(payload['syncStatus'], 'pending');
      expect(payload['status'], 'pending');
      expect(payload['branchIds'], ['b1']);
      expect(payload['orderIds'], ['order-7']);
      expect(payload['actorId'], 'cashier@example.com');
      expect(payload['actorUid'], 'uid-123');
      expect(payload['deviceId'], 'uid-123');
      expect(payload['offlineQueued'], isFalse);
      expect(payload['payload'], {'amount': 42.5});
      expect(payload['result'], {'offlineQueued': true});
    });
  });

  group('PosFirestoreMutationService force clear PIN hashing', () {
    test('hashes PINs deterministically without exposing the raw PIN', () {
      final first = PosFirestoreMutationService.forceClearPinHashForTesting(
        branchId: 'branch-1',
        salt: 'salt-1',
        pin: '1234',
      );
      final second = PosFirestoreMutationService.forceClearPinHashForTesting(
        branchId: 'branch-1',
        salt: 'salt-1',
        pin: '1234',
      );
      final differentPin =
          PosFirestoreMutationService.forceClearPinHashForTesting(
        branchId: 'branch-1',
        salt: 'salt-1',
        pin: '4321',
      );

      expect(first, second);
      expect(first, isNot(contains('1234')));
      expect(first, isNot(differentPin));
    });

    test('hashes are sensitive to branch and salt boundaries', () {
      final base = PosFirestoreMutationService.forceClearPinHashForTesting(
        branchId: 'branch-A',
        salt: 'salt-A',
        pin: '5678',
      );
      final diffBranch = PosFirestoreMutationService.forceClearPinHashForTesting(
        branchId: 'branch-B',
        salt: 'salt-A',
        pin: '5678',
      );
      final diffSalt = PosFirestoreMutationService.forceClearPinHashForTesting(
        branchId: 'branch-A',
        salt: 'salt-B',
        pin: '5678',
      );

      expect(base, isNot(diffBranch));
      expect(base, isNot(diffSalt));
    });
  });

  group('PosFirestoreMutationService.tableRootKeyForTesting', () {
    test('prefers the root map that actually contains target tableId', () {
      expect(
        PosFirestoreMutationService.tableRootKeyForTesting(
          {
            'Tables': <String, dynamic>{},
            'DineInTables': {'T5': {'status': 'available'}},
          },
          tableId: 'T5',
        ),
        'DineInTables',
      );
      expect(
        PosFirestoreMutationService.tableRootKeyForTesting(
          {
            'Tables': <String, dynamic>{},
            'tables': {'T2': {'status': 'occupied'}},
          },
          tableId: 'T2',
        ),
        'tables',
      );
    });

    test('falls back to first non-empty table map when tableId is absent', () {
      expect(
        PosFirestoreMutationService.tableRootKeyForTesting({
          'Tables': <String, dynamic>{},
          'DineInTables': {'T1': {'status': 'available'}},
        }),
        'DineInTables',
      );
      expect(
        PosFirestoreMutationService.tableRootKeyForTesting(null),
        'Tables',
      );
    });
  });
}
