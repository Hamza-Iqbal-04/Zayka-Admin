import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/perishable_batch_utils.dart';

void main() {
  group('PerishableBatchUtils — Batch Sorting & FEFO', () {
    test('Sorts batches in strict FEFO order (earliest expiry first)', () {
      final now = DateTime(2026, 9, 6, 12, 0);
      final batch1 = {
        'batchId': 'LOT-01',
        'quantity': 10.0,
        'expiryDate': now.add(const Duration(days: 10)),
        'receivedAt': now,
        'status': 'active',
      };
      final batch2 = {
        'batchId': 'LOT-02',
        'quantity': 5.0,
        'expiryDate': now.add(const Duration(days: 2)), // Earlier!
        'receivedAt': now,
        'status': 'active',
      };
      final batch3 = {
        'batchId': 'LOT-03',
        'quantity': 8.0,
        'expiryDate': now.add(const Duration(days: 5)),
        'receivedAt': now,
        'status': 'active',
      };

      final formatted = PerishableBatchUtils.formatBatches([batch1, batch2, batch3]);

      expect(formatted.length, 3);
      expect(formatted[0]['batchId'], 'LOT-02'); // Expires in 2 days
      expect(formatted[1]['batchId'], 'LOT-03'); // Expires in 5 days
      expect(formatted[2]['batchId'], 'LOT-01'); // Expires in 10 days
    });

    test('Places batches with unknown expiry at the end of the queue', () {
      final now = DateTime(2026, 9, 6, 12, 0);
      final withExpiry = {
        'batchId': 'LOT-EXP',
        'quantity': 10.0,
        'expiryDate': now.add(const Duration(days: 5)),
        'receivedAt': now,
        'status': 'active',
      };
      final noExpiry = {
        'batchId': 'LOT-NOEXP',
        'quantity': 15.0,
        'receivedAt': now,
        'status': 'unknown_expiry',
      };

      final formatted = PerishableBatchUtils.formatBatches([noExpiry, withExpiry]);
      expect(formatted[0]['batchId'], 'LOT-EXP');
      expect(formatted[1]['batchId'], 'LOT-NOEXP');
    });
  });

  group('PerishableBatchUtils — Batch Statistics', () {
    test('Accurately counts usable, expiring soon, expired, and unknown stock', () {
      final now = DateTime(2026, 9, 6, 12, 0);
      final batches = [
        {
          'batchId': 'LOT-FRESH',
          'quantity': 20.0,
          'expiryDate': now.add(const Duration(days: 10)),
          'status': 'active',
        },
        {
          'batchId': 'LOT-SOON',
          'quantity': 5.0,
          'expiryDate': now.add(const Duration(days: 2)), // <= 3 days
          'status': 'active',
        },
        {
          'batchId': 'LOT-EXPIRED',
          'quantity': 8.0,
          'expiryDate': now.subtract(const Duration(days: 1)), // In the past
          'status': 'expired',
        },
        {
          'batchId': 'LOT-UNKNOWN',
          'quantity': 12.0,
          'status': 'unknown_expiry',
        },
      ];

      final stats = PerishableBatchUtils.stats(batches, now: now, expiringSoonDays: 3);

      expect(stats.totalQuantity, 45.0);
      expect(stats.usableQuantity, 25.0); // 20 fresh + 5 soon
      expect(stats.expiringSoonQuantity, 5.0);
      expect(stats.expiredQuantity, 8.0);
      expect(stats.unknownExpiryQuantity, 12.0);
      expect(stats.earliestExpiryDate, now.add(const Duration(days: 2)));
    });
  });

  group('PerishableBatchUtils — Add & Deduct FEFO Mutations', () {
    test('addBatch creates new lot with explicit expiry and tracks initial quantity', () {
      final now = DateTime(2026, 9, 6, 12, 0);
      final mutation = PerishableBatchUtils.addBatch(
        const [],
        quantity: 25.0,
        branchId: 'main',
        unit: 'kg',
        costPerUnit: 12.50,
        receivedAt: now,
        sourceType: 'manual_intake',
        batchId: 'LOT-20260906-01',
        expiryDate: now.add(const Duration(days: 14)),
      );

      expect(mutation.appliedQuantity, 25.0);
      expect(mutation.clamped, false);
      expect(mutation.batches.length, 1);

      final batch = mutation.batches.first;
      expect(batch['batchId'], 'LOT-20260906-01');
      expect(batch['quantity'], 25.0);
      expect(batch['initialQuantity'], 25.0);
      expect(batch['status'], 'active');
      expect(batch['costPerUnit'], 12.50);
    });

    test('consumeFifo consumes from earliest expiring batch first', () {
      final now = DateTime(2026, 9, 6, 12, 0);
      final existing = [
        {
          'batchId': 'LOT-EXP-EARLY',
          'quantity': 10.0,
          'expiryDate': now.add(const Duration(days: 3)),
          'status': 'active',
        },
        {
          'batchId': 'LOT-EXP-LATER',
          'quantity': 20.0,
          'expiryDate': now.add(const Duration(days: 15)),
          'status': 'active',
        },
      ];

      // Consume 14 kg (should take 10 kg from LOT-EXP-EARLY and 4 kg from LOT-EXP-LATER)
      final mutation = PerishableBatchUtils.consumeFifo(
        existing,
        quantity: 14.0,
        now: now,
      );

      expect(mutation.appliedQuantity, 14.0);
      expect(mutation.clamped, false);

      // Remaining batches: LOT-EXP-EARLY had 0 so it's dropped, LOT-EXP-LATER has 16 remaining
      expect(mutation.batches.length, 1);
      expect(mutation.batches.first['batchId'], 'LOT-EXP-LATER');
      expect(mutation.batches.first['quantity'], 16.0);

      // Allocations
      expect(mutation.allocations.length, 2);
      expect(mutation.allocations[0]['batchId'], 'LOT-EXP-EARLY');
      expect(mutation.allocations[0]['quantity'], 10.0);
      expect(mutation.allocations[1]['batchId'], 'LOT-EXP-LATER');
      expect(mutation.allocations[1]['quantity'], 4.0);
    });

    test('consumeFifo does not consume expired batches when includeExpired is false', () {
      final now = DateTime(2026, 9, 6, 12, 0);
      final existing = [
        {
          'batchId': 'LOT-EXPIRED',
          'quantity': 10.0,
          'expiryDate': now.subtract(const Duration(days: 2)),
          'status': 'expired',
        },
        {
          'batchId': 'LOT-FRESH',
          'quantity': 10.0,
          'expiryDate': now.add(const Duration(days: 10)),
          'status': 'active',
        },
      ];

      final mutation = PerishableBatchUtils.consumeFifo(
        existing,
        quantity: 5.0,
        now: now,
        includeExpired: false,
      );

      expect(mutation.appliedQuantity, 5.0);
      expect(mutation.allocations.first['batchId'], 'LOT-FRESH');
      expect(mutation.allocations.first['quantity'], 5.0);

      // Expired batch remains unconsumed
      final expiredBatch = mutation.batches.firstWhere((b) => b['batchId'] == 'LOT-EXPIRED');
      expect(expiredBatch['quantity'], 10.0);
    });
  });

  group('PerishableBatchUtils — Shelf Life Calculations', () {
    test('Calculates end of day expiry from shelfLifeDays', () {
      final receivedAt = DateTime(2026, 9, 1, 10, 0);
      final expiry = PerishableBatchUtils.expiryFromShelfLife(
        receivedAt: receivedAt,
        shelfLifeDays: 5,
      );

      expect(expiry, isNotNull);
      expect(expiry!.year, 2026);
      expect(expiry.month, 9);
      expect(expiry.day, 6);
    });

    test('Returns null expiry for non-positive shelf life', () {
      final receivedAt = DateTime(2026, 9, 1, 10, 0);
      expect(PerishableBatchUtils.expiryFromShelfLife(receivedAt: receivedAt, shelfLifeDays: 0), isNull);
      expect(PerishableBatchUtils.expiryFromShelfLife(receivedAt: receivedAt, shelfLifeDays: -3), isNull);
      expect(PerishableBatchUtils.expiryFromShelfLife(receivedAt: receivedAt, shelfLifeDays: null), isNull);
    });
  });

  group('PerishableBatchUtils — Vendor Lot & Dockside Expiry', () {
    test('addBatch stores vendorBatchNumber and allocates with lot traceability', () {
      final now = DateTime(2026, 9, 8, 14, 0);
      final mutation = PerishableBatchUtils.addBatch(
        const [],
        quantity: 50.0,
        branchId: 'branch_doha',
        unit: 'kg',
        costPerUnit: 18.0,
        receivedAt: now,
        sourceType: 'purchase_order',
        sourceId: 'PO-9821',
        batchId: 'po_PO-9821_op1_0_ing123',
        vendorBatchNumber: 'LOT-VENDOR-883A',
        expiryDate: now.add(const Duration(days: 7)),
      );

      expect(mutation.batches.length, 1);
      final batch = mutation.batches.first;
      expect(batch['vendorBatchNumber'], 'LOT-VENDOR-883A');
      expect(batch['batchId'], 'po_PO-9821_op1_0_ing123');
      expect(batch['quantity'], 50.0);

      expect(mutation.allocations.length, 1);
      final alloc = mutation.allocations.first;
      expect(alloc['vendorBatchNumber'], 'LOT-VENDOR-883A');
      expect(alloc['quantity'], 50.0);
    });

    test('parseBranchExpiryBatches preserves vendorBatchNumber across normalization', () {
      final now = DateTime(2026, 9, 8, 14, 0);
      final rawIngredientData = {
        'unit': 'kg',
        'costPerUnit': 15.0,
        'branchStocks': {'branch_1': 30.0},
        'branchExpiryBatches': {
          'branch_1': [
            {
              'batchId': 'b1',
              'vendorBatchNumber': 'LOT-ABC-99',
              'quantity': 30.0,
              'expiryDate': now.add(const Duration(days: 5)),
              'receivedAt': now,
            }
          ]
        }
      };

      final parsed = PerishableBatchUtils.parseBranchExpiryBatches(
        rawIngredientData,
        branchStocks: {'branch_1': 30.0},
      );

      expect(parsed['branch_1'], isNotNull);
      expect(parsed['branch_1']!.length, 1);
      expect(parsed['branch_1']!.first['vendorBatchNumber'], 'LOT-ABC-99');
    });
  });
}
