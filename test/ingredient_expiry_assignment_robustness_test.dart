import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/IngredientModel.dart';
import 'package:mdd/utils/perishable_batch_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final branchA = 'branch_main';
  final now = DateTime(2026, 9, 23, 12, 0);

  group('PerishableBatchUtils — Robust Expiry Normalization & Sticky Status Healing', () {
    test('Heals sticky unknown_expiry status when a valid expiry date is present', () {
      final futureExpiry = now.add(const Duration(days: 30));
      final rawBatch = {
        'batchId': 'LOT-TEST-01',
        'quantity': 10.0,
        'expiryDate': futureExpiry,
        'status': 'unknown_expiry', // Legacy sticky status
        'warning': 'Expiry date is unknown. This stock is not orderable.',
      };

      final normalized = PerishableBatchUtils.normalizeBatchList(
        [rawBatch],
        branchId: branchA,
        stockUnit: 'kg',
        costPerUnit: 15.0,
      );

      expect(normalized.length, 1);
      final batch = normalized.first;
      expect(batch['status'], PerishableBatchUtils.statusActive);
      expect(batch['expiryDate'], futureExpiry);
      expect(batch['warning'], isNull);
    });

    test('Applies fallbackExpiry to unallocated stock even when other batches exist', () {
      final futureExpiry = now.add(const Duration(days: 14));
      final rootFallback = now.add(const Duration(days: 20));

      final data = {
        'unit': 'kg',
        'costPerUnit': 5.0,
        'expiryDate': rootFallback,
        'branchStocks': {branchA: 15.0},
        'branchExpiryBatches': {
          branchA: [
            {
              'batchId': 'BATCH-01',
              'quantity': 5.0,
              'expiryDate': futureExpiry,
              'status': 'active',
            },
          ],
        },
      };

      final batchesMap = PerishableBatchUtils.parseBranchExpiryBatches(
        data,
        branchStocks: {branchA: 15.0},
      );

      final branchBatches = batchesMap[branchA]!;
      expect(branchBatches.length, 2);

      // The first batch has 5 kg with futureExpiry
      expect(branchBatches[0]['batchId'], 'BATCH-01');
      expect(branchBatches[0]['quantity'], 5.0);

      // The unallocated 10 kg inherits root fallback expiry instead of becoming unknown!
      expect(branchBatches[1]['quantity'], 10.0);
      expect(branchBatches[1]['expiryDate'], rootFallback);
      expect(branchBatches[1]['status'], PerishableBatchUtils.statusActive);
    });

    test('stats ignores legacy unknown_expiry status when expiryDate is present', () {
      final futureExpiry = now.add(const Duration(days: 10));
      final batches = [
        {
          'batchId': 'BATCH-VALID',
          'quantity': 8.0,
          'expiryDate': futureExpiry,
          'status': 'unknown_expiry', // Mismatched status with valid date
        },
        {
          'batchId': 'BATCH-NO-EXPIRY',
          'quantity': 4.0,
          'status': 'unknown_expiry',
        },
      ];

      final stats = PerishableBatchUtils.stats(batches, now: now);

      expect(stats.totalQuantity, 12.0);
      expect(stats.usableQuantity, 8.0);
      expect(stats.unknownExpiryQuantity, 4.0); // Only the one with null expiry
    });

    test('addBatch applies fallbackExpiryDate when expiryDate and shelf life are missing', () {
      final fallbackDate = now.add(const Duration(days: 25));
      final mutation = PerishableBatchUtils.addBatch(
        const [],
        quantity: 12.0,
        branchId: branchA,
        unit: 'L',
        costPerUnit: 3.5,
        receivedAt: now,
        sourceType: 'manual_stock_in',
        fallbackExpiryDate: fallbackDate,
      );

      expect(mutation.batches.length, 1);
      final batch = mutation.batches.first;
      expect(batch['expiryDate'], Timestamp.fromDate(fallbackDate));
      expect(batch['status'], PerishableBatchUtils.statusActive);
    });
  });

  group('IngredientModel — Multi-Branch & Root Expiry Date Synchronization', () {
    test('getEarliestExpiryDate falls back to root expiryDate when branch batches have no dates', () {
      final rootExpiry = now.add(const Duration(days: 15));
      final ingredient = IngredientModel(
        id: 'ing_oil',
        name: 'Olive Oil',
        category: 'Oils',
        unit: 'L',
        costPerUnit: 25.0,
        branchIds: [branchA],
        branchStocks: {branchA: 10.0},
        branchMinThresholds: {branchA: 1.0},
        expiryDate: rootExpiry,
        isPerishable: true,
        branchExpiryBatches: {
          branchA: [
            {
              'batchId': 'BATCH-NO-DATE',
              'quantity': 10.0,
              'expiryDate': null,
              'status': 'unknown_expiry',
            },
          ],
        },
        supplierIds: const [],
        allergenTags: const [],
        isActive: true,
        createdAt: now,
        updatedAt: now,
      );

      final date = ingredient.getEarliestExpiryDate(branchA);
      expect(date, rootExpiry);
    });

    test('getEarliestExpiryDateForBranches falls back to root expiryDate even when branchExpiryBatches is not empty', () {
      final rootExpiry = now.add(const Duration(days: 15));
      final branchB = 'branch_secondary';

      final ingredient = IngredientModel(
        id: 'ing_flour',
        name: 'Wheat Flour',
        category: 'Flour',
        unit: 'kg',
        costPerUnit: 4.0,
        branchIds: [branchA, branchB],
        branchStocks: {branchA: 10.0, branchB: 8.0},
        branchMinThresholds: {branchA: 1.0, branchB: 1.0},
        expiryDate: rootExpiry,
        isPerishable: true,
        branchExpiryBatches: {
          branchA: [
            {
              'batchId': 'BATCH-A',
              'quantity': 10.0,
              'expiryDate': null, // No explicit date
            },
          ],
          branchB: [],
        },
        supplierIds: const [],
        allergenTags: const [],
        isActive: true,
        createdAt: now,
        updatedAt: now,
      );

      final date = ingredient.getEarliestExpiryDateForBranches([branchA, branchB]);
      expect(date, rootExpiry);
    });

    test('getUnknownExpiryStock returns 0 when root expiryDate is assigned', () {
      final rootExpiry = now.add(const Duration(days: 30));
      final ingredient = IngredientModel(
        id: 'ing_cheese',
        name: 'Mozzarella Cheese',
        category: 'Dairy',
        unit: 'kg',
        costPerUnit: 18.0,
        branchIds: [branchA],
        branchStocks: {branchA: 6.0},
        branchMinThresholds: {branchA: 1.0},
        expiryDate: rootExpiry,
        isPerishable: true,
        branchExpiryBatches: {
          branchA: [
            {
              'batchId': 'BATCH-UNKNOWN',
              'quantity': 6.0,
              'status': 'unknown_expiry',
            },
          ],
        },
        supplierIds: const [],
        allergenTags: const [],
        isActive: true,
        createdAt: now,
        updatedAt: now,
      );

      expect(ingredient.getUnknownExpiryStock(branchA), 0.0);
      expect(ingredient.getUnknownExpiryStockForBranches([branchA]), 0.0);
    });
  });
}
