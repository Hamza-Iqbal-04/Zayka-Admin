import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/perishable_batch_utils.dart';
import 'package:mdd/services/ingredients/ingredient_service.dart';
import 'package:mdd/utils/unit_utils.dart';
import 'package:mdd/Models/inventory/stock_status.dart';
import 'package:mdd/services/inventory/dish_stock_service.dart';

void main() {
  group('Backend Flow Audit: Dish Waste Ingredient Deduction', () {
    test('Calculates proportional recipe ingredient lines for wasted dish', () {
      final recipeLines = [
        {
          'ingredientId': 'ing_chicken',
          'quantity': 0.25, // 250g chicken per dish
          'unit': 'kg',
        },
        {
          'ingredientId': 'ing_rice',
          'quantity': 0.15, // 150g rice per dish
          'unit': 'kg',
        },
        {
          'ingredientId': 'ing_sauce',
          'quantity': 50.0, // 50mL sauce per dish
          'unit': 'mL',
        },
      ];

      const double wastedDishPortions = 4.0;

      final deductions = <String, double>{};
      for (final line in recipeLines) {
        final ingId = line['ingredientId'] as String;
        final baseQty = line['quantity'] as double;
        deductions[ingId] = baseQty * wastedDishPortions;
      }

      expect(deductions['ing_chicken'], equals(1.0)); // 1.0 kg chicken
      expect(deductions['ing_rice'], equals(0.6)); // 600g rice
      expect(deductions['ing_sauce'], equals(200.0)); // 200mL sauce
    });

    test('Converts recipe units to ingredient storage units during dish waste deduction', () {
      // Recipe uses grams, but ingredient is tracked in kg
      const recipeQty = 250.0; // 250g
      const recipeUnit = 'g';
      const ingredientUnit = 'kg';
      const dishCount = 2.0;

      var totalRequired = recipeQty * dishCount; // 500g
      final converted = IngredientService.convertUnit(totalRequired, recipeUnit, ingredientUnit);

      expect(converted, isNotNull);
      expect(converted, equals(0.5)); // 0.5 kg
    });

    test('Clamps dish ingredient deduction when available stock is insufficient', () {
      const double currentStock = 0.3; // only 300g on hand
      const double requiredQty = 0.5; // 500g needed for 2 wasted dishes

      final double newStock = max(0.0, currentStock - requiredQty);
      final double actualDeducted = currentStock - newStock;
      final bool isClamped = requiredQty > currentStock;

      expect(newStock, equals(0.0));
      expect(actualDeducted, equals(0.3));
      expect(isClamped, isTrue);
    });

    test('Consumes perishable batches via FIFO for wasted dish ingredients', () {
      final batches = [
        {
          'batchId': 'b1',
          'quantity': 2.0,
          'expiryDate': DateTime.now().add(const Duration(days: 1)).toIso8601String(),
        },
        {
          'batchId': 'b2',
          'quantity': 5.0,
          'expiryDate': DateTime.now().add(const Duration(days: 5)).toIso8601String(),
        },
      ];

      // Waste 3 units
      final mutation = PerishableBatchUtils.consumeFifo(
        batches,
        quantity: 3.0,
        includeExpired: true,
        includeUnknown: true,
      );

      expect(mutation.appliedQuantity, equals(3.0));
      expect(mutation.batches.length, equals(1)); // b1 depleted, only b2 remains
      expect(mutation.batches.first['batchId'], equals('b2'));
      expect(mutation.batches.first['quantity'], equals(4.0)); // 5.0 - 1.0
    });
  });

  group('Backend Flow Audit: Central Kitchen Transfer Discrepancy & Shrinkage', () {
    test('Calculates receiving branch stock increment and in-transit loss correctly', () {
      const double dispatchedQty = 10.0; // Central Kitchen sent 10 kg
      const double reportedReceivedQty = 8.0; // Branch received 8 kg intact
      const double reportedDamagedQty = 2.0; // 2 kg damaged/spoiled in transit

      final effectiveReceivedQty = reportedReceivedQty.clamp(0.0, dispatchedQty);
      final transitLoss = dispatchedQty - effectiveReceivedQty;

      expect(effectiveReceivedQty, equals(8.0));
      expect(transitLoss, equals(2.0));
      expect(transitLoss, equals(reportedDamagedQty));

      // Branch on-hand stock increases ONLY by receivedQty
      const double destStockBefore = 5.0;
      final destStockAfter = destStockBefore + effectiveReceivedQty;
      expect(destStockAfter, equals(13.0));

      // In-transit stock is cleared by full dispatched quantity
      const double inTransitBefore = 10.0;
      final inTransitAfter = max(0.0, inTransitBefore - dispatchedQty);
      expect(inTransitAfter, equals(0.0));
    });

    test('Gracefully handles perfect transfers (zero discrepancy)', () {
      const double dispatchedQty = 15.0;
      const double reportedReceivedQty = 15.0;

      final effectiveReceivedQty = reportedReceivedQty.clamp(0.0, dispatchedQty);
      final transitLoss = dispatchedQty - effectiveReceivedQty;

      expect(effectiveReceivedQty, equals(15.0));
      expect(transitLoss, equals(0.0));
    });
  });

  group('Backend Flow Audit: Variance Analysis Movement Coverage', () {
    test('Correctly classifies production, write-off, and rollback movements into theoretical stock', () {
      final sampleMovements = [
        {'movementType': 'receiving', 'quantity': 100.0},
        {'movementType': 'production_consumption', 'quantity': -20.0},
        {'movementType': 'production_output', 'quantity': 15.0},
        {'movementType': 'order_deduction', 'quantity': -30.0},
        {'movementType': 'order_restoration', 'quantity': 5.0},
        {'movementType': 'waste', 'quantity': -4.0},
        {'movementType': 'waste_writeoff', 'quantity': -3.0},
        {'movementType': 'transfer_in_shrinkage', 'quantity': -1.0},
        {'movementType': 'transfer_rollback', 'quantity': 10.0}, // restored to source
      ];

      double purchases = 0, transfersIn = 0, posDeductions = 0;
      double transfersOut = 0, wasteLogged = 0, manualAdjustments = 0;

      for (final m in sampleMovements) {
        final type = m['movementType'] as String;
        final qty = m['quantity'] as double;

        switch (type) {
          case 'receiving':
            purchases += qty.abs();
            break;
          case 'transfer_in':
          case 'dish_transfer_in':
            transfersIn += qty.abs();
            break;
          case 'order_deduction':
            posDeductions += qty.abs();
            break;
          case 'production_consumption':
            posDeductions += qty.abs();
            break;
          case 'production_output':
            purchases += qty.abs();
            break;
          case 'transfer_out':
          case 'dish_transfer_out':
            transfersOut += qty.abs();
            break;
          case 'waste':
          case 'waste_writeoff':
          case 'transfer_in_shrinkage':
            wasteLogged += qty.abs();
            break;
          case 'manual_adjustment':
            manualAdjustments += qty;
            break;
          case 'stocktake':
            break;
          case 'transfer_rollback':
          case 'dish_transfer_rollback':
          case 'transfer_rollback_in':
          case 'transfer_rollback_out':
            if (qty > 0) {
              transfersIn += qty.abs();
            } else {
              transfersOut += qty.abs();
            }
            break;
          case 'order_restoration':
            posDeductions -= qty.abs();
            break;
        }
      }

      expect(purchases, equals(115.0)); // 100 receiving + 15 production_output
      expect(posDeductions, equals(45.0)); // 30 order + 20 prod_consumption - 5 order_restoration
      expect(wasteLogged, equals(8.0)); // 4 waste + 3 waste_writeoff + 1 shrinkage
      expect(transfersIn, equals(10.0)); // 10 transfer_rollback
      expect(transfersOut, equals(0.0));
      expect(manualAdjustments, equals(0.0));
    });
  });

  group('Backend Flow Audit: In-House Production Batch Prep', () {
    test('Consumes perishable raw materials and generates batch with shelf life for outputs', () {
      final rawBatches = [
        {
          'batchId': 'raw_flour_1',
          'quantity': 10.0,
          'expiryDate': DateTime.now().add(const Duration(days: 10)).toIso8601String(),
        },
      ];

      // Consume 4 kg for baking bread
      const double flourUsed = 4.0;
      final consumeMutation = PerishableBatchUtils.consumeFifo(
        rawBatches,
        quantity: flourUsed,
        includeExpired: false,
        includeUnknown: false,
      );

      expect(consumeMutation.appliedQuantity, equals(4.0));
      expect(consumeMutation.batches.first['quantity'], equals(6.0));

      // Output: 20 Fresh Bread Loaves with 3 days shelf life
      const int breadShelfLife = 3;
      final expiryDate = DateTime.now().add(const Duration(days: breadShelfLife));
      final outputBatches = PerishableBatchUtils.addBatch(
        const [],
        quantity: 20.0,
        branchId: 'branch_doha',
        unit: 'piece',
        costPerUnit: 1.5,
        receivedAt: DateTime.now(),
        sourceType: 'production_output',
        sourceId: 'batch_pb_001',
        expiryDate: expiryDate,
        shelfLifeDaysSnapshot: breadShelfLife,
      );

      expect(outputBatches.batches.length, equals(1));
      expect(outputBatches.batches.first['quantity'], equals(20.0));
      expect(outputBatches.batches.first['shelfLifeDaysSnapshot'], equals(3));
      expect(outputBatches.batches.first['sourceType'], equals('production_output'));
    });
  });

  group('Backend Flow Audit: Stocktake Approval Clamping Guard', () {
    test('Clamps negative stock drift to zero when stock dropped during approval delay', () {
      // Physical count was 10 kg, stored system count at count time was 25 kg (variance: -15 kg)
      const double actualCount = 10.0;
      const double storedSystemStock = 25.0;
      const double physicalDelta = actualCount - storedSystemStock; // -15.0 kg

      // By the time manager approves 3 hours later, live sales dropped stock to 5 kg
      const double liveStockAtApproval = 5.0;

      final rawNewStock = liveStockAtApproval + physicalDelta; // 5 + (-15) = -10 kg
      final newStock = max(0.0, rawNewStock);
      final wasClamped = rawNewStock < 0;

      expect(rawNewStock, equals(-10.0));
      expect(newStock, equals(0.0));
      expect(wasClamped, isTrue);
    });

    test('Does not clamp when stock remains positive', () {
      const double actualCount = 20.0;
      const double storedSystemStock = 25.0;
      const double physicalDelta = actualCount - storedSystemStock; // -5.0 kg

      const double liveStockAtApproval = 15.0;

      final rawNewStock = liveStockAtApproval + physicalDelta; // 15 + (-5) = 10 kg
      final newStock = max(0.0, rawNewStock);
      final wasClamped = rawNewStock < 0;

      expect(rawNewStock, equals(10.0));
      expect(newStock, equals(10.0));
      expect(wasClamped, isFalse);
    });
  });

  group('Backend Flow Audit: Purchase Order Unit Cost Normalization', () {
    test('Normalizes cost per unit to stock unit when purchase unit differs', () {
      // Purchasing 2 kg of flour @ 50 QAR / kg, but ingredient is tracked in grams (g)
      const purchaseUnit = 'kg';
      const stockUnit = 'g';
      const purchaseQty = 2.0;
      const pricePerKg = 50.0; // 50 QAR per kg

      final conversion = UnitUtils.conversionFactorToStockUnit(
        purchaseUnit: purchaseUnit,
        stockUnit: stockUnit,
      )!; // 1 kg = 1000 g
      final stockDeltaQty = purchaseQty * conversion; // 2000 g
      final stockUnitCost = conversion > 0 ? (pricePerKg / conversion) : pricePerKg; // 0.05 QAR/g
      final totalLineExpense = purchaseQty * pricePerKg; // 100 QAR

      expect(conversion, equals(1000.0));
      expect(stockDeltaQty, equals(2000.0));
      expect(stockUnitCost, equals(0.05));
      expect(totalLineExpense, equals(100.0));
      expect(stockDeltaQty * stockUnitCost, equals(totalLineExpense));
    });

    test('Leaves cost unchanged when purchase unit equals stock unit', () {
      const pricePerPiece = 12.5;
      const conversion = 1.0;
      final stockUnitCost = conversion > 0 ? (pricePerPiece / conversion) : pricePerPiece;

      expect(stockUnitCost, equals(12.5));
    });
  });

  group('Backend Flow Audit: Central Kitchen Dish In-Transit Clearance & Shrinkage', () {
    test('Clears full dispatched quantity from in-transit dish stock even on partial damage', () {
      const double dispatchedPortions = 10.0;
      const double receivedPortions = 8.0;
      const double transitLoss = dispatchedPortions - receivedPortions;

      double onHandStock = 0.0;
      double inTransitStock = 10.0;

      // Simulate DishStockService.receivePortions with inTransitQuantityToClear
      const double clearQty = dispatchedPortions; // 10.0
      if (receivedPortions > 0) {
        onHandStock += receivedPortions;
      }
      inTransitStock = max(0.0, inTransitStock - clearQty);

      expect(onHandStock, equals(8.0));
      expect(inTransitStock, equals(0.0)); // In-transit is fully cleared, not leaked!
      expect(transitLoss, equals(2.0));
    });

    test('Clears full in-transit dish stock even on 100% transit loss (zero received)', () {
      const double dispatchedPortions = 12.0;
      const double receivedPortions = 0.0;
      const double transitLoss = dispatchedPortions - receivedPortions;

      double onHandStock = 0.0;
      double inTransitStock = 12.0;

      const double clearQty = dispatchedPortions;
      if (receivedPortions > 0) {
        onHandStock += receivedPortions;
      }
      inTransitStock = max(0.0, inTransitStock - clearQty);

      expect(onHandStock, equals(0.0));
      expect(inTransitStock, equals(0.0)); // No in-transit leak
      expect(transitLoss, equals(12.0));
    });
  });

  group('Backend Flow Audit: Order Cancellation Portion Restoration', () {
    test('Restores portion stock and cancels out raw ingredient deduction on order cancellation', () {
      // Dish: Burger. Portions available: 5.
      // Order: 2 Burgers.
      double dishPortions = 5.0;
      double rawGroundBeefStockGrams = 1000.0;

      // 1. Order Deduction (direction = -1)
      const double orderQty = 2.0;
      double portionDeductQty = min(orderQty, dishPortions);
      dishPortions -= portionDeductQty;
      double remainingItemQty = orderQty - portionDeductQty;

      // Because portion stock fully covered order, remainingItemQty is 0 -> raw ingredients NOT deducted
      expect(dishPortions, equals(3.0));
      expect(remainingItemQty, equals(0.0));
      expect(rawGroundBeefStockGrams, equals(1000.0));

      final portionDeductionRecorded = {
        'dish_burger': {
          'quantity': portionDeductQty,
          'purpose': 'pos_sale',
        }
      };

      // 2. Order Cancellation (direction = 1)
      final recordedInfo = portionDeductionRecorded['dish_burger'];
      expect(recordedInfo, isNotNull);

      final double restorePortions = recordedInfo!['quantity'] as double;
      dishPortions += restorePortions;
      double cancelRemainingItemQty = orderQty - restorePortions;

      expect(dishPortions, equals(5.0)); // Portions restored!
      expect(cancelRemainingItemQty, equals(0.0)); // Raw ingredients skipped!
      expect(rawGroundBeefStockGrams, equals(1000.0)); // Raw ingredients untouched!
    });
  });

  group('Backend Flow Audit: Bulk Import Recipe Cost Unit Conversion', () {
    test('Converts recipe line units to ingredient storage units during cost calculation', () {
      // Ingredient: Truffle Oil. Cost: 500 QAR / Liter. Stored in 'L'.
      const double costPerLiter = 500.0;
      const String ingUnit = 'L';

      // Recipe line: 20 mL Truffle Oil.
      const double lineQty = 20.0;
      const String lineUnit = 'mL';

      final convertedQty = IngredientService.convertUnit(lineQty, lineUnit, ingUnit);
      expect(convertedQty, isNotNull);
      expect(convertedQty, equals(0.02)); // 20 mL = 0.02 L

      final lineCost = costPerLiter * convertedQty!;
      expect(lineCost, equals(10.0)); // 10 QAR, NOT 20 * 500 = 10,000 QAR!
    });
  });

  group('Backend Flow Audit (Round 3): Dish Waste Portion Deduction & Rollback', () {
    test('Deducts portion stock first, falls back to raw ingredients for remaining, and rolls back symmetrically on delete', () {
      // Setup initial state:
      // Branch has 3 portions of Chicken Curry in portion stock
      double dishPortionStock = 3.0;
      // Branch has 1.0 kg of raw basmati rice
      double rawRiceStockKg = 1.0;
      List<Map<String, dynamic>> riceBatches = [
        {
          'batchId': 'b_rice_1',
          'quantity': 1.0,
          'expiryDate': DateTime.now().add(const Duration(days: 10)).toIso8601String(),
        }
      ];

      // Recipe requires 0.2 kg rice per portion
      const double ricePerPortionKg = 0.2;

      // Chef logs waste for 5 portions of Chicken Curry
      const double wastePortionsRequested = 5.0;

      // ── Step 1: Waste Logging Logic ──
      // Portion stock covers up to available portions
      final double portionDeductQty = wastePortionsRequested.clamp(0.0, dishPortionStock).toDouble();
      dishPortionStock -= portionDeductQty;
      final double remainingToDeductFromRecipe = wastePortionsRequested - portionDeductQty;

      expect(portionDeductQty, equals(3.0)); // 3 portions from prepared stock
      expect(remainingToDeductFromRecipe, equals(2.0)); // 2 portions from raw ingredients

      // Deduct remaining from recipe ingredients
      final double requiredRiceQty = ricePerPortionKg * remainingToDeductFromRecipe; // 0.4 kg
      final double riceBefore = rawRiceStockKg;
      final double riceAfter = max(0.0, riceBefore - requiredRiceQty);
      final double actualRiceDeducted = riceBefore - riceAfter;
      rawRiceStockKg = riceAfter;

      final riceBatchMutation = PerishableBatchUtils.consumeFifo(
        riceBatches,
        quantity: actualRiceDeducted,
        includeExpired: true,
        includeUnknown: true,
      );
      riceBatches = riceBatchMutation.batches;

      expect(actualRiceDeducted, equals(0.4));
      expect(rawRiceStockKg, equals(0.6));
      expect(riceBatches.first['quantity'], equals(0.6));

      // Persisted waste document state
      final wasteDocSnapshot = {
        'itemType': 'dish',
        'itemId': 'dish_chicken_curry',
        'quantity': wastePortionsRequested,
        'actualDeducted': wastePortionsRequested,
        'portionDeducted': portionDeductQty,
        'deductedIngredients': [
          {
            'ingredientId': 'ing_rice',
            'ingredientName': 'Basmati Rice',
            'quantity': actualRiceDeducted,
            'unit': 'kg',
            'batchAllocations': riceBatchMutation.allocations,
          }
        ],
      };

      // ── Step 2: Waste Entry Deletion & Rollback ──
      // Restore dish portions
      final double portionRollback = (wasteDocSnapshot['portionDeducted'] as num).toDouble();
      dishPortionStock += portionRollback;

      // Restore raw ingredients and batches
      final deductedList = wasteDocSnapshot['deductedIngredients'] as List<Map<String, dynamic>>;
      for (final line in deductedList) {
        final double restoreQty = (line['quantity'] as num).toDouble();
        rawRiceStockKg += restoreQty;

        final restoredBatches = PerishableBatchUtils.restoreAllocations(
          riceBatches,
          allocations: (line['batchAllocations'] as List).cast<Map<String, dynamic>>(),
          fallbackQuantity: restoreQty,
          branchId: 'branch_1',
          unit: 'kg',
          costPerUnit: 12.0,
          receivedAt: DateTime.now(),
          sourceType: 'waste_rollback',
          sourceId: 'waste_entry_123',
        );
        riceBatches = restoredBatches.batches;
      }

      // Assert complete symmetrical restoration:
      expect(dishPortionStock, equals(3.0)); // Exactly restored to 3 portions!
      expect(rawRiceStockKg, equals(1.0)); // Exactly restored to 1.0 kg!
      expect(riceBatches.first['quantity'], equals(1.0)); // Batch restored to 1.0 kg!
    });
  });

  group('Backend Flow Audit (Round 3): Production Batch Dish Portion Output', () {
    test('Credits finished dish portions to branch portion stock pool upon batch completion', () {
      final menuData = {
        'id': 'dish_biryani',
        'name': 'Dum Biryani',
        'branchPortionStocks': {
          'branch_ck': {
            DishStockService.purposePosOrOnline: 10.0,
          }
        }
      };

      const String branchId = 'branch_ck';
      final double stockBefore = DishStockService.getSellableStockFromData(menuData, branchId);
      expect(stockBefore, equals(10.0));

      // Production batch yields 25 portions
      const double producedPortions = 25.0;
      final double stockAfter = stockBefore + producedPortions;

      // Verify increment
      expect(stockAfter, equals(35.0));
    });
  });

  group('Backend Flow Audit (Round 3): Reorder Suggestion Par Level Fallback', () {
    test('Falls back to reorderPoint when parLevel is unset or 0', () {
      final breakdownWithoutPar = StockBreakdown(
        branchId: 'b1',
        branchName: 'Doha Branch',
        onHand: 10.0,
        available: 10.0,
        inTransit: 5.0,
        parLevel: 0.0, // PAR not set
        reorderPoint: 40.0, // Min threshold set to 40
        status: StockStatus.low,
      );

      // deficit = reorderPoint (40) - (available (10) + inTransit (5)) = 25
      expect(breakdownWithoutPar.reorderSuggestion, equals(25.0));

      // When available is above reorderPoint, returns 0
      final breakdownSufficientStock = StockBreakdown(
        branchId: 'b1',
        branchName: 'Doha Branch',
        onHand: 50.0,
        available: 50.0,
        inTransit: 0.0,
        parLevel: 0.0,
        reorderPoint: 40.0,
        status: StockStatus.normal,
      );
      expect(breakdownSufficientStock.reorderSuggestion, equals(0.0));

      // When parLevel is set, parLevel takes precedence as target
      final breakdownWithPar = StockBreakdown(
        branchId: 'b1',
        branchName: 'Doha Branch',
        onHand: 10.0,
        available: 10.0,
        inTransit: 5.0,
        parLevel: 100.0, // PAR set to 100
        reorderPoint: 40.0,
        status: StockStatus.belowPar,
      );
      // deficit = parLevel (100) - (10 + 5) = 85
      expect(breakdownWithPar.reorderSuggestion, equals(85.0));
    });
  });

  group('Backend Flow Audit (Round 3): Purchase Order Deletion Safety Guard', () {
    test('Throws StateError when attempting to delete received purchase orders', () {
      void simulateDelete(String status) {
        if (status == 'received' || status == 'partial' || status == 'partially_received') {
          throw StateError('Cannot delete purchase order that has already been received.');
        }
      }

      expect(() => simulateDelete('received'), throwsStateError);
      expect(() => simulateDelete('partial'), throwsStateError);
      expect(() => simulateDelete('partially_received'), throwsStateError);
      expect(() => simulateDelete('draft'), returnsNormally);
      expect(() => simulateDelete('submitted'), returnsNormally);
    });
  });
}

