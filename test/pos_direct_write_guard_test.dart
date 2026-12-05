import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/pos/pos_direct_write_guard.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_models.dart';

void main() {
  const actor = PosMutationActor(id: 'cashier@example.com', uid: 'uid-1');

  group('PosDirectWriteGuard.requireSubmit', () {
    test('accepts a concrete branch, operation id, actor, table, and item', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'branch-1',
          operationId: 'op-1',
          actor: actor,
          orderData: const {
            'orderType': AppConstants.orderTypeDineIn,
            'tableId': 'T1',
            'items': [
              {
                'productId': 'dish-1',
                'name': 'Dish',
                'quantity': 2,
                'price': 10,
                'total': 20,
              }
            ],
          },
        ),
        returnsNormally,
      );
    });

    test('blocks missing branch and missing dine-in table context', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: '',
          operationId: 'op-1',
          actor: actor,
          orderData: const {
            'orderType': AppConstants.orderTypeTakeaway,
            'items': [
              {'productId': 'dish-1', 'quantity': 1, 'price': 5}
            ],
          },
        ),
        throwsStateError,
      );

      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'branch-1',
          operationId: 'op-1',
          actor: actor,
          orderData: const {
            'orderType': AppConstants.orderTypeDineIn,
            'items': [
              {'productId': 'dish-1', 'quantity': 1, 'price': 5}
            ],
          },
        ),
        throwsStateError,
      );
    });

    test('blocks malformed quantities and negative prices', () {
      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'branch-1',
          operationId: 'op-1',
          actor: actor,
          orderData: const {
            'orderType': AppConstants.orderTypeTakeaway,
            'items': [
              {'productId': 'dish-1', 'quantity': 0, 'price': 5}
            ],
          },
        ),
        throwsStateError,
      );

      expect(
        () => PosDirectWriteGuard.requireSubmit(
          branchId: 'branch-1',
          operationId: 'op-1',
          actor: actor,
          orderData: const {
            'orderType': AppConstants.orderTypeTakeaway,
            'items': [
              {'productId': 'dish-1', 'quantity': 1, 'price': -1}
            ],
          },
        ),
        throwsStateError,
      );
    });
  });

  group('PosDirectWriteGuard.requirePayment', () {
    test('accepts full and split collected payments', () {
      expect(
        () => PosDirectWriteGuard.requirePayment(
          orderIds: const ['order-1'],
          payment: PosPayment(
              method: 'cash', amount: 100, appliedAmount: 95, change: 5),
          operationId: 'pay-1',
          actor: actor,
        ),
        returnsNormally,
      );

      expect(
        () => PosDirectWriteGuard.requirePayment(
          orderIds: const ['order-1', 'order-2'],
          payment: PosPayment(
            method: 'split',
            amount: 125,
            appliedAmount: 120,
            change: 5,
            splits: [
              PosPayment(method: 'cash', amount: 50, appliedAmount: 50),
              PosPayment(
                  method: 'card', amount: 75, appliedAmount: 70, change: 5),
            ],
          ),
          operationId: 'pay-2',
          actor: actor,
        ),
        returnsNormally,
      );
    });

    test('blocks empty order ids, zero applied amount, and impossible change',
        () {
      expect(
        () => PosDirectWriteGuard.requirePayment(
          orderIds: const [],
          payment: PosPayment(method: 'cash', amount: 10),
          operationId: 'pay-1',
          actor: actor,
        ),
        throwsStateError,
      );

      expect(
        () => PosDirectWriteGuard.requirePayment(
          orderIds: const ['order-1'],
          payment: PosPayment(method: 'cash', amount: 10, appliedAmount: 0),
          operationId: 'pay-1',
          actor: actor,
        ),
        throwsStateError,
      );

      expect(
        () => PosDirectWriteGuard.requirePayment(
          orderIds: const ['order-1'],
          payment: PosPayment(method: 'cash', amount: 10, change: 15),
          operationId: 'pay-1',
          actor: actor,
        ),
        throwsStateError,
      );
    });
  });

  group('PosDirectWriteGuard.requireTableTransfer', () {
    test('blocks same-table transfers and all-branch mutations', () {
      expect(
        () => PosDirectWriteGuard.requireTableTransfer(
          branchId: 'branch-1',
          sourceTableId: 'T1',
          targetTableId: 'T1',
          operationId: 'transfer-1',
          actor: actor,
        ),
        throwsStateError,
      );

      expect(
        () => PosDirectWriteGuard.requireTableTransfer(
          branchId: 'all',
          sourceTableId: 'T1',
          targetTableId: 'T2',
          operationId: 'transfer-1',
          actor: actor,
        ),
        throwsStateError,
      );
    });
  });
}
