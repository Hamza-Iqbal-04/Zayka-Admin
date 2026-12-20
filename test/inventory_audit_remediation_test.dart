import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/inventory/inventory_branch_query_helper.dart';
import 'package:mdd/services/inventory/inventory_feature_guard.dart';
import 'package:mdd/services/inventory/inventory_service.dart';
import 'package:mdd/services/inventory/offline_inventory_queue.dart';

void main() {
  group('INV-02 feature guard states', () {
    test('feature_config_unavailable is non-terminal while feature_disabled is terminal', () {
      const disabledSkip = InventoryFeatureSkip(
        reason: 'feature_disabled',
        message: 'Inventory Management is not enabled for this tier.',
      );
      const transientSkip = InventoryFeatureSkip(
        reason: 'feature_config_unavailable',
        message: 'Feature configuration is temporarily unavailable.',
        isTerminal: false,
      );

      expect(disabledSkip.isTerminal, isTrue);
      expect(transientSkip.isTerminal, isFalse);
      expect(
        RecipeStockControlStatus.values,
        containsAll(const [
          RecipeStockControlStatus.enabled,
          RecipeStockControlStatus.disabled,
          RecipeStockControlStatus.unavailable,
        ]),
      );
    });
  });

  group('INV-07 deterministic queue doc IDs and branch extraction', () {
    test('deterministicDocId reuses safe keys and hashes complex/long keys', () {
      final safeA = OfflineInventoryQueue.deterministicDocId('stocktake_approve_st_1');
      final safeB = OfflineInventoryQueue.deterministicDocId('  stocktake_approve_st_1  ');
      expect(safeA, 'stocktake_approve_st_1');
      expect(safeB, safeA);

      final hashedA = OfflineInventoryQueue.deterministicDocId('order/123:with spaces & symbols');
      final hashedB = OfflineInventoryQueue.deterministicDocId('order/123:with spaces & symbols');
      final hashedC = OfflineInventoryQueue.deterministicDocId('order/124:with spaces & symbols');
      expect(hashedA, startsWith('op_'));
      expect(hashedA.length, 35);
      expect(hashedA, hashedB);
      expect(hashedA, isNot(hashedC));
    });

    test('extractBranchIdsFromMap collects, deduplicates, and sorts branch fields', () {
      final branches = OfflineInventoryQueue.extractBranchIdsFromMap({
        'branchIds': ['b2', ' b1 ', ''],
        'branchId': 'b2',
        'sourceBranchId': 'ck_main',
        'destinationBranchId': 'b3',
        'requestingBranchId': 'b1',
        'centralKitchenId': 'ck_main',
      });
      expect(branches, ['b1', 'b2', 'b3', 'ck_main']);
    });
  });

  group('INV-03 recipe resolution failure tracking', () {
    test('distinguishes clean resolution from failed lookup item IDs', () {
      const cleanEmpty = RecipeResolutionResult();
      expect(cleanEmpty.hasFailures, isFalse);
      expect(cleanEmpty.recipeIds, isEmpty);

      const partialFailure = RecipeResolutionResult(
        recipeIds: {'menu_1': 'rec_1'},
        failedItemIds: ['menu_2'],
      );
      expect(partialFailure.hasFailures, isTrue);
      expect(partialFailure.recipeIds['menu_1'], 'rec_1');
      expect(partialFailure.failedItemIds, ['menu_2']);
    });
  });

  group('INV-08 query helper error transparency & branch helpers', () {
    test('normalizeBranchIds deduplicates and sorts branch identifiers', () {
      expect(
        InventoryBranchQueryHelper.normalizeBranchIds(['b2', ' b1 ', '', 'b2']),
        ['b1', 'b2'],
      );
    });

    test('requireSingleBranchId enforces exactly one non-empty branch', () {
      expect(
        () => InventoryBranchQueryHelper.requireSingleBranchId([], action: 'count'),
        throwsStateError,
      );
      expect(
        () => InventoryBranchQueryHelper.requireSingleBranchId(
          ['b1', 'b2'],
          action: 'count',
        ),
        throwsStateError,
      );
      expect(
        InventoryBranchQueryHelper.requireSingleBranchId([' b1 '], action: 'count'),
        'b1',
      );
    });

    test('InventoryBranchQueryResult exposes ok, partialFailure, and totalFailure states', () {
      const ok = InventoryBranchQueryResult(
        status: InventoryBranchQueryStatus.ok,
        docs: [],
      );
      final partial = InventoryBranchQueryResult(
        status: InventoryBranchQueryStatus.partialFailure,
        docs: const [],
        errors: [StateError('chunk 2 permission-denied')],
      );
      final total = InventoryBranchQueryResult(
        status: InventoryBranchQueryStatus.totalFailure,
        docs: const [],
        errors: [StateError('unavailable')],
      );

      expect(ok.hasError, isFalse);
      expect(partial.hasError, isTrue);
      expect(partial.isPartialFailure, isTrue);
      expect(partial.isTotalFailure, isFalse);
      expect(total.hasError, isTrue);
      expect(total.isTotalFailure, isTrue);

      final ex = InventoryBranchQueryException(
        status: partial.status,
        errors: partial.errors,
      );
      expect(ex.toString(), contains('partialFailure'));
    });
  });
}
