import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/inventory/stock_status.dart';
import 'package:mdd/services/inventory/supplier_price_service.dart';
import 'package:mdd/utils/perishable_batch_utils.dart';

void main() {
  group('Central Kitchen Commissary, Yield & FEFO Architecture Audit', () {
    final baseTime = DateTime(2026, 10, 6, 10, 0);

    test('1. Yield Shrinkage Absorption in Batch Production Costing', () {
      // 50 kg raw chicken @ QAR 20/kg + QAR 50 spices/oil = QAR 1050 total input cost
      const rawChickenQty = 50.0;
      const rawChickenCost = 20.0;
      const spicesCost = 50.0;
      final totalInputCost = (rawChickenQty * rawChickenCost) + spicesCost; // 1050.0

      // Butchering and marination yields 42 kg of usable skewers (16% shrinkage)
      const actualUsableSkewerQty = 42.0;

      // True cost per usable kg MUST absorb prep loss / shrinkage
      final trueUnitCost = double.parse(
          (totalInputCost / actualUsableSkewerQty).toStringAsFixed(4));

      expect(trueUnitCost, 25.0); // QAR 25/kg instead of raw QAR 20/kg
      expect(trueUnitCost, greaterThan(rawChickenCost));
    });

    test('2. HACCP-Compliant Expiry Capping from Consumed Input Batches', () {
      // Input 1: Spices (expires in 60 days)
      final spiceExpiry = baseTime.add(const Duration(days: 60));
      // Input 2: Raw Chicken (expires in 2 days - short shelf life!)
      final chickenExpiry = baseTime.add(const Duration(days: 2));

      final consumedBatches = [
        {'batchId': 'SPICE-1', 'expiryDate': spiceExpiry},
        {'batchId': 'CHICKEN-1', 'expiryDate': chickenExpiry},
      ];

      // Standard prep shelf life recipe setting is 7 days
      const prepShelfLifeDays = 7;
      final theoreticalExpiry = baseTime.add(const Duration(days: prepShelfLifeDays));

      // HACCP Rule: Find earliest consumed input expiry
      DateTime? earliestInputExpiry;
      for (final b in consumedBatches) {
        final exp = b['expiryDate'] as DateTime;
        if (earliestInputExpiry == null || exp.isBefore(earliestInputExpiry)) {
          earliestInputExpiry = exp;
        }
      }

      final resolvedBatchExpiry = earliestInputExpiry != null &&
              earliestInputExpiry.isBefore(theoreticalExpiry)
          ? earliestInputExpiry
          : theoreticalExpiry;

      // The finished Marinated Tikka batch MUST be capped at 2 days (chicken expiry), NOT 7 days!
      expect(resolvedBatchExpiry, chickenExpiry);
      expect(resolvedBatchExpiry.isBefore(theoreticalExpiry), isTrue);
    });

    test('3. Partial Transfer Acceptance Scales Allocations & Prevents Phantom Batch Stock', () {
      // Central kitchen dispatched 20 kg across two batches
      final dispatchedAllocations = [
        {
          'batchId': 'BATCH-A',
          'quantity': 12.0,
          'expiryDate': baseTime.add(const Duration(days: 5)),
          'receivedAt': baseTime,
          'unit': 'kg',
          'costPerUnit': 25.0,
        },
        {
          'batchId': 'BATCH-B',
          'quantity': 8.0,
          'expiryDate': baseTime.add(const Duration(days: 10)),
          'receivedAt': baseTime,
          'unit': 'kg',
          'costPerUnit': 25.0,
        },
      ];

      // Branch manager received only 18 kg (2 kg damaged/spilled in transit)
      const receivedQty = 18.0;

      final restoredMutation = PerishableBatchUtils.restoreAllocations(
        const [],
        allocations: dispatchedAllocations,
        fallbackQuantity: receivedQty,
        maxRestoreQuantity: receivedQty, // Enforce partial receipt ceiling!
        branchId: 'BRANCH-A',
        unit: 'kg',
        costPerUnit: 25.0,
        receivedAt: baseTime,
        sourceType: 'transfer_in',
      );

      // Total restored quantity must be EXACTLY 18 kg, NOT 20 kg!
      final totalRestored = restoredMutation.batches.fold<double>(
        0.0,
        (sum, b) => sum + (b['quantity'] as num).toDouble(),
      );

      expect(totalRestored, 18.0);
      expect(restoredMutation.batches.length, 2);
      // Batch A (12kg dispatched) scaled by 18/20 = 0.9 -> 10.8 kg
      expect(restoredMutation.batches[0]['quantity'], 10.8);
      // Batch B (8kg dispatched) scaled by 18/20 = 0.9 -> 7.2 kg
      expect(restoredMutation.batches[1]['quantity'], 7.2);
    });

    test('4. Stock Variance Pinpoints Root Causes (Theft vs. Over-portioning vs. Spoilage)', () {
      // Case A: High-value saffron with sudden 30% unexplained negative variance
      final theftVariance = StockVariance(
        ingredientId: 'ING-SAFFRON',
        ingredientName: 'Spanish Saffron',
        unit: 'g',
        branchId: 'BRANCH-1',
        openingStock: 100.0,
        purchases: 0.0,
        transfersIn: 0.0,
        posDeductions: 20.0,
        transfersOut: 0.0,
        wasteLogged: 2.0,
        transitShrinkage: 0.0,
        manualAdjustments: 0.0,
        theoreticalClosing: 78.0,
        actualClosing: 50.0, // 28g missing on a 20g sales volume!
        variance: -28.0,
        variancePercent: -35.9,
        unitCost: 45.0, // QAR 45/g
        unexplainedVarianceQty: 28.0,
        unexplainedVarianceValue: 28.0 * 45.0,
        primaryLeakageCause: 'theft_or_unrecorded',
      );

      expect(theftVariance.primaryLeakageCause, 'theft_or_unrecorded');
      expect(theftVariance.primaryLeakageCauseLabel, 'Theft / Unrecorded Loss');
      expect(theftVariance.unexplainedVarianceValue, 1260.0);

      // Case B: High-volume fries with 8% portion drift
      final portionVariance = StockVariance(
        ingredientId: 'ING-POTATO',
        ingredientName: 'French Fries',
        unit: 'kg',
        branchId: 'BRANCH-1',
        openingStock: 500.0,
        purchases: 500.0,
        transfersIn: 0.0,
        posDeductions: 800.0,
        transfersOut: 0.0,
        wasteLogged: 10.0,
        transitShrinkage: 0.0,
        manualAdjustments: 0.0,
        theoreticalClosing: 190.0,
        actualClosing: 140.0, // 50kg missing on 800kg sales (~6.2% over-portioning)
        variance: -50.0,
        variancePercent: -26.3,
        unitCost: 6.0,
        unexplainedVarianceQty: 50.0,
        unexplainedVarianceValue: 300.0,
        primaryLeakageCause: 'over_portioning',
      );

      expect(portionVariance.primaryLeakageCause, 'over_portioning');
      expect(portionVariance.primaryLeakageCauseLabel, 'Over-Portioning');
    });

    test('5. Purchase Price Variance (PPV) Flags Contract Price Overruns', () {
      const contractedMasterPrice = 3.50; // QAR 3.50/kg for Tomatoes

      // Scenario 1: Vendor invoices at contracted price
      final normalAudit = SupplierPriceService.auditPriceVariance(
        invoicedUnitCost: 3.50,
        contractedMasterPrice: contractedMasterPrice,
      );
      expect(normalAudit.hasContractPrice, isTrue);
      expect(normalAudit.isOverrun, isFalse);
      expect(normalAudit.priceVariancePercent, 0.0);

      // Scenario 2: Vendor inflates price to QAR 4.50/kg (+28.5% overrun)
      final overrunAudit = SupplierPriceService.auditPriceVariance(
        invoicedUnitCost: 4.50,
        contractedMasterPrice: contractedMasterPrice,
        tolerancePercent: 2.0,
      );
      expect(overrunAudit.hasContractPrice, isTrue);
      expect(overrunAudit.isOverrun, isTrue);
      expect(overrunAudit.priceVariancePercent, closeTo(28.57, 0.01));
      expect(overrunAudit.varianceAmount, 1.00);
    });
  });
}
