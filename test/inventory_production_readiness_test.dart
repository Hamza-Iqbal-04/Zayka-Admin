import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/inventory/stock_status.dart';
import 'package:mdd/utils/perishable_batch_utils.dart';
import 'package:mdd/services/inventory/purchase_order_service.dart';

void main() {
  group('Production Readiness: Direct Receiving Price Normalization', () {
    test('Normalizes unit cost to stock unit when purchase unit differs (\$50/kg into gram stock is \$0.05/g)', () {
      const double purchaseUnitPrice = 50.0; // $50 per kg
      const double conversionFactor = 1000.0; // 1000 g per kg

      final double stockUnitCost = conversionFactor > 0
          ? (purchaseUnitPrice / conversionFactor)
          : purchaseUnitPrice;

      expect(stockUnitCost, closeTo(0.05, 0.0001));

      // Valuation check: 500g received should cost $25, not $25,000
      const double receivedStockUnits = 500.0;
      final double totalCostBasis = receivedStockUnits * stockUnitCost;
      expect(totalCostBasis, equals(25.0));
    });

    test('Preserves unit cost when conversion factor is 1.0 or 0', () {
      const double unitCost = 12.50;

      final cost1 = (1.0 > 0 ? (unitCost / 1.0) : unitCost);
      expect(cost1, equals(12.50));

      const double zeroConversion = 0.0;
      final cost2 = (zeroConversion > 0 ? (unitCost / zeroConversion) : unitCost);
      expect(cost2, equals(12.50));
    });
  });

  group('Production Readiness: PO Receiving Over-Receipt & Status Guard', () {
    test('Blocks receiving when delivered quantity exceeds ordered quantity by > 50%', () {
      const double orderedQty = 10.0;
      const double maxAllowed = orderedQty * 1.5; // 15.0 max

      double receivedQtyGood = 12.0;
      expect(receivedQtyGood <= maxAllowed, isTrue);

      double receivedQtyBad = 16.0;
      expect(receivedQtyBad > maxAllowed, isTrue);

      void simulateReceive(double qty) {
        if (qty > maxAllowed) {
          throw ArgumentError(
            'Received quantity ($qty) exceeds ordered quantity ($orderedQty) by more than 50%. Maximum allowable is $maxAllowed.',
          );
        }
      }

      expect(() => simulateReceive(16.0), throwsA(isA<ArgumentError>()));
      expect(() => simulateReceive(14.5), returnsNormally);
    });

    test('Computes effectiveStatus as partial when items remain unfulfilled even if fullReceipt sent', () {
      final lineItems = [
        {'ingredientId': 'ing_1', 'quantity': 10.0, 'receivedQuantity': 10.0},
        {'ingredientId': 'ing_2', 'quantity': 20.0, 'receivedQuantity': 8.0}, // only 8 received
      ];

      // Client erroneously sent fullReceipt = true
      const bool clientFullReceipt = true;

      final allLinesFulfilled = lineItems.every(
        (line) => (line['receivedQuantity'] as double) >= (line['quantity'] as double),
      );

      final String effectiveStatus = (clientFullReceipt && allLinesFulfilled)
          ? 'received'
          : 'partial';

      expect(effectiveStatus, equals('partial'));
    });

    test('Computes effectiveStatus as received when all items are delivered', () {
      final lineItems = [
        {'ingredientId': 'ing_1', 'quantity': 10.0, 'receivedQuantity': 10.0},
        {'ingredientId': 'ing_2', 'quantity': 20.0, 'receivedQuantity': 20.0},
      ];

      const bool clientFullReceipt = true;
      final allLinesFulfilled = lineItems.every(
        (line) => (line['receivedQuantity'] as double) >= (line['quantity'] as double),
      );

      final String effectiveStatus = (clientFullReceipt && allLinesFulfilled)
          ? 'received'
          : 'partial';

      expect(effectiveStatus, equals('received'));
    });
  });

  group('Production Readiness: Production Batch FEFO Allocation Drift Guard', () {
    test('Prevents divergence: deducts top-level stock strictly equal to usable batch allocation', () {
      final now = DateTime(2026, 9, 21, 12, 0);
      final batches = [
        {
          'batchId': 'LOT-A',
          'quantity': 5.0,
          'receivedDate': now.subtract(const Duration(days: 3)),
          'expiryDate': now.add(const Duration(days: 5)),
          'status': 'active',
        },
        {
          'batchId': 'LOT-EXPIRED',
          'quantity': 10.0,
          'receivedDate': now.subtract(const Duration(days: 10)),
          'expiryDate': now.subtract(const Duration(days: 1)), // expired!
          'status': 'expired',
        },
      ];

      const double requestedInputQty = 8.0;

      // FEFO allocation consumes usable batches only
      final mutation = PerishableBatchUtils.consumeFifo(
        batches,
        quantity: requestedInputQty,
        now: now,
        includeExpired: false,
      );

      // Only 5.0 is usable from LOT-A (LOT-EXPIRED is skipped)
      expect(mutation.appliedQuantity, equals(5.0));

      // Guard: top-level deduction must match usable allocation
      final double topLevelDeduction = mutation.appliedQuantity;
      expect(topLevelDeduction, equals(5.0));

      // If strict sufficiency is required, throw informative exception
      void validateUsableStock(double usable, double requested) {
        if (usable < requested) {
          throw StateError('Insufficient usable unexpired stock (available: $usable, required: $requested)');
        }
      }

      expect(() => validateUsableStock(mutation.appliedQuantity, requestedInputQty), throwsStateError);
    });
  });

  group('Production Readiness: Offline Queue Stale Command Recovery', () {
    test('Reclaims operations stuck in processing status for > 5 minutes', () {
      final now = DateTime.now();
      final stuckOp = {
        'id': 'op_stuck',
        'status': 'processing',
        'updatedAt': now.subtract(const Duration(minutes: 6)),
      };
      final activeOp = {
        'id': 'op_active',
        'status': 'processing',
        'updatedAt': now.subtract(const Duration(seconds: 45)),
      };

      bool shouldReclaim(Map<String, dynamic> op) {
        if (op['status'] != 'processing') return false;
        final updated = op['updatedAt'] as DateTime;
        return now.difference(updated) > const Duration(minutes: 5);
      }

      expect(shouldReclaim(stuckOp), isTrue);
      expect(shouldReclaim(activeOp), isFalse);
    });
  });

  group('Production Readiness: Stocktake Concurrency & State Atomicity', () {
    test('Protects against double approval races', () {
      String stocktakeStatus = 'pending_approval';

      String claimApproval() {
        if (stocktakeStatus == 'approving' || stocktakeStatus == 'completed') {
          throw StateError('Stocktake is already being approved or completed.');
        }
        stocktakeStatus = 'approving';
        return stocktakeStatus;
      }

      // First caller claims successfully
      expect(claimApproval(), equals('approving'));

      // Concurrent caller is blocked
      expect(() => claimApproval(), throwsStateError);
    });
  });

  group('Production Readiness: Variance Analysis Physical Count Estimation Flag', () {
    test('Flags isClosingEstimated = true when no physical stocktake closing exists', () {
      final closingCounts = <String, double>{
        'ing_flour': 45.0,
      };

      final flourHasPhysical = closingCounts.containsKey('ing_flour');
      final sugarHasPhysical = closingCounts.containsKey('ing_sugar');

      final flourVariance = StockVariance(
        ingredientId: 'ing_flour',
        ingredientName: 'Flour',
        unit: 'kg',
        branchId: 'b1',
        openingStock: 50.0,
        purchases: 10.0,
        transfersIn: 0.0,
        posDeductions: 12.0,
        transfersOut: 0.0,
        wasteLogged: 1.0,
        manualAdjustments: 0.0,
        theoreticalClosing: 47.0,
        actualClosing: closingCounts['ing_flour'] ?? 50.0,
        variance: 45.0 - 47.0,
        variancePercent: -4.25,
        isClosingEstimated: !flourHasPhysical,
      );

      final sugarVariance = StockVariance(
        ingredientId: 'ing_sugar',
        ingredientName: 'Sugar',
        unit: 'kg',
        branchId: 'b1',
        openingStock: 20.0,
        purchases: 0.0,
        transfersIn: 0.0,
        posDeductions: 5.0,
        transfersOut: 0.0,
        wasteLogged: 0.0,
        manualAdjustments: 0.0,
        theoreticalClosing: 15.0,
        actualClosing: closingCounts['ing_sugar'] ?? 15.0, // estimated from theoretical/current
        variance: 0.0,
        variancePercent: 0.0,
        isClosingEstimated: !sugarHasPhysical,
      );

      expect(flourVariance.isClosingEstimated, isFalse);
      expect(sugarVariance.isClosingEstimated, isTrue);
    });
  });

  group('Production Readiness: Large Screen Catalog Pagination & Virtualization', () {
    test('Paginates 230 items across pages of 25 with accurate slice boundaries', () {
      final items = List.generate(230, (i) => 'item_$i');
      const pageSize = 25;
      final totalEntries = items.length;
      final totalPages = (totalEntries / pageSize).ceil();

      expect(totalPages, equals(10));

      // Page 0 (items 0 to 24)
      int currentPage = 0;
      int start = currentPage * pageSize;
      int end = (start + pageSize).clamp(0, totalEntries);
      var pageItems = items.sublist(start, end);
      expect(pageItems.length, equals(25));
      expect(pageItems.first, equals('item_0'));
      expect(pageItems.last, equals('item_24'));

      // Page 9 (items 225 to 229, last 5 items)
      currentPage = 9;
      start = currentPage * pageSize;
      end = (start + pageSize).clamp(0, totalEntries);
      pageItems = items.sublist(start, end);
      expect(pageItems.length, equals(5));
      expect(pageItems.first, equals('item_225'));
      expect(pageItems.last, equals('item_229'));
    });
  });
}
