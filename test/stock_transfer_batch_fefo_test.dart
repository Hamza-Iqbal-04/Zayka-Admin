import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/perishable_batch_utils.dart';

void main() {
  group('Stock Transfer Batch & Expiry FEFO Pipeline', () {
    final baseTime = DateTime(2026, 9, 25, 10, 0);

    test('Source branch deducts batches in strict FEFO order upon transfer dispatch', () {
      final sourceBatches = [
        {
          'batchId': 'BATCH-LATE',
          'vendorBatchNumber': 'LOT-2026-LATE',
          'quantity': 20.0,
          'expiryDate': baseTime.add(const Duration(days: 30)), // Expires in 30 days
          'receivedAt': baseTime,
          'shelfLifeDaysSnapshot': 30,
          'status': 'active',
          'costPerUnit': 15.0,
        },
        {
          'batchId': 'BATCH-EARLY',
          'vendorBatchNumber': 'LOT-2026-EARLY',
          'quantity': 10.0,
          'expiryDate': baseTime.add(const Duration(days: 5)), // Expires in 5 days (FEFO first!)
          'receivedAt': baseTime,
          'shelfLifeDaysSnapshot': 30,
          'status': 'active',
          'costPerUnit': 15.0,
        },
        {
          'batchId': 'BATCH-MID',
          'vendorBatchNumber': 'LOT-2026-MID',
          'quantity': 15.0,
          'expiryDate': baseTime.add(const Duration(days: 15)), // Expires in 15 days
          'receivedAt': baseTime,
          'shelfLifeDaysSnapshot': 30,
          'status': 'active',
          'costPerUnit': 15.0,
        },
      ];

      // Transfer 18 units from source branch
      final mutation = PerishableBatchUtils.consumeFifo(
        sourceBatches,
        quantity: 18.0,
        now: baseTime,
      );

      expect(mutation.appliedQuantity, 18.0);
      expect(mutation.clamped, isFalse);

      // Allocations must have taken 10 from BATCH-EARLY and 8 from BATCH-MID
      final allocs = mutation.allocations;
      expect(allocs.length, 2);
      expect(allocs[0]['batchId'], 'BATCH-EARLY');
      expect(allocs[0]['quantity'], 10.0);
      expect(allocs[0]['vendorBatchNumber'], 'LOT-2026-EARLY');
      expect(allocs[0]['shelfLifeDaysSnapshot'], 30);

      expect(allocs[1]['batchId'], 'BATCH-MID');
      expect(allocs[1]['quantity'], 8.0);
      expect(allocs[1]['vendorBatchNumber'], 'LOT-2026-MID');
      expect(allocs[1]['shelfLifeDaysSnapshot'], 30);

      // Remaining at source: BATCH-MID has 7.0 left, BATCH-LATE has 20.0 left
      final remainingBatches = mutation.batches;
      expect(remainingBatches.length, 2);
      expect(remainingBatches[0]['batchId'], 'BATCH-MID');
      expect(remainingBatches[0]['quantity'], 7.0);
      expect(remainingBatches[1]['batchId'], 'BATCH-LATE');
      expect(remainingBatches[1]['quantity'], 20.0);
    });

    test('Destination branch receives transferred batches with intact expiry and shelf life in FEFO order', () {
      final transferAllocations = [
        {
          'batchId': 'BATCH-EARLY',
          'vendorBatchNumber': 'LOT-2026-EARLY',
          'quantity': 10.0,
          'expiryDate': baseTime.add(const Duration(days: 5)),
          'receivedAt': baseTime,
          'shelfLifeDaysSnapshot': 30,
          'costPerUnit': 15.0,
          'unit': 'kg',
          'sourceType': 'transfer_in',
          'sourceId': 'transfer_123',
        },
        {
          'batchId': 'BATCH-MID',
          'vendorBatchNumber': 'LOT-2026-MID',
          'quantity': 8.0,
          'expiryDate': baseTime.add(const Duration(days: 15)),
          'receivedAt': baseTime,
          'shelfLifeDaysSnapshot': 30,
          'costPerUnit': 15.0,
          'unit': 'kg',
          'sourceType': 'transfer_in',
          'sourceId': 'transfer_123',
        },
      ];

      // Destination branch already had an existing batch expiring in 10 days
      final existingDestBatches = [
        {
          'batchId': 'DEST-EXISTING',
          'vendorBatchNumber': 'LOT-DEST-01',
          'quantity': 5.0,
          'expiryDate': baseTime.add(const Duration(days: 10)),
          'receivedAt': baseTime,
          'shelfLifeDaysSnapshot': 30,
          'status': 'active',
          'costPerUnit': 15.0,
          'unit': 'kg',
        }
      ];

      final restored = PerishableBatchUtils.restoreAllocations(
        existingDestBatches,
        allocations: transferAllocations,
        branchId: 'dest_branch_1',
        unit: 'kg',
        costPerUnit: 15.0,
        receivedAt: baseTime,
        sourceType: 'transfer_in',
        sourceId: 'transfer_123',
      );

      expect(restored.appliedQuantity, 18.0);
      final destBatches = restored.batches;
      expect(destBatches.length, 3);

      // Must be sorted in strict FEFO order:
      // 1) BATCH-EARLY (5 days)
      // 2) DEST-EXISTING (10 days)
      // 3) BATCH-MID (15 days)
      expect(destBatches[0]['batchId'], 'BATCH-EARLY');
      expect(destBatches[0]['vendorBatchNumber'], 'LOT-2026-EARLY');
      expect(destBatches[0]['quantity'], 10.0);
      expect(destBatches[0]['shelfLifeDaysSnapshot'], 30);

      expect(destBatches[1]['batchId'], 'DEST-EXISTING');
      expect(destBatches[1]['quantity'], 5.0);

      expect(destBatches[2]['batchId'], 'BATCH-MID');
      expect(destBatches[2]['vendorBatchNumber'], 'LOT-2026-MID');
      expect(destBatches[2]['quantity'], 8.0);
      expect(destBatches[2]['shelfLifeDaysSnapshot'], 30);
    });

    test('Computes expiry from shelfLifeDaysSnapshot if allocation expiryDate is missing', () {
      final transferAllocations = [
        {
          'batchId': 'BATCH-FRESH-NO-EXP',
          'vendorBatchNumber': 'LOT-NO-EXP',
          'quantity': 12.0,
          'shelfLifeDaysSnapshot': 7, // 7 days shelf life
          'receivedAt': baseTime,
          'costPerUnit': 20.0,
          'unit': 'kg',
        }
      ];

      final restored = PerishableBatchUtils.restoreAllocations(
        [],
        allocations: transferAllocations,
        branchId: 'dest_branch_2',
        unit: 'kg',
        costPerUnit: 20.0,
        receivedAt: baseTime,
        sourceType: 'transfer_in',
        sourceId: 'transfer_456',
        shelfLifeDaysSnapshot: 7,
      );

      expect(restored.batches.length, 1);
      final batch = restored.batches[0];
      expect(batch['batchId'], 'BATCH-FRESH-NO-EXP');
      expect(batch['vendorBatchNumber'], 'LOT-NO-EXP');
      expect(batch['shelfLifeDaysSnapshot'], 7);
      expect(batch['expiryDate'], isNotNull);
      expect(batch['status'], 'active');
    });
  });
}
