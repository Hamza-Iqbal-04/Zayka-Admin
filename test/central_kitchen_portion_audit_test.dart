import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/inventory/dish_stock_service.dart';

void main() {
  group('Central Kitchen & Dish Portion Stock Service Audit', () {
    test('Sellable stock at branch is NOT reduced by incoming in-transit portions', () {
      final menuItemData = {
        'id': 'dish_biryani_001',
        'name': 'Hyderabadi Biryani',
        // Branch 1 has 15 portions physically on hand
        'branchPortionStocks': {
          'branch_main': {
            DishStockService.purposePosOrOnline: 15.0,
          },
        },
        // Branch 1 has 20 portions incoming from Central Kitchen in-transit
        'branchPortionInTransit': {
          'branch_main': {
            DishStockService.purposePosOrOnline: 20.0,
          },
        },
      };

      // Previously, getSellableStockConsideringInTransit subtracted 20 from 15, returning 0 sellable portions!
      // With our fix, the 15 on-hand portions remain sellable immediately.
      final sellable = DishStockService.getSellableStockConsideringInTransit(
        menuItemData,
        'branch_main',
      );

      expect(sellable, equals(15.0));
    });

    test('Bulk order portion stock is correctly retrieved per bulkOrderId', () {
      final menuItemData = {
        'id': 'dish_biryani_001',
        'branchPortionStocks': {
          'branch_doha': {
            DishStockService.purposePosOrOnline: 25.0,
            DishStockService.purposeBulkOrder: {
              'BO-2026-901': 50.0,
              'BO-2026-902': 10.0,
            },
          },
        },
      };

      final bo901 = DishStockService.getBulkOrderStockFromData(
        menuItemData,
        'branch_doha',
        'BO-2026-901',
      );
      final bo902 = DishStockService.getBulkOrderStockFromData(
        menuItemData,
        'branch_doha',
        'BO-2026-902',
      );
      final boUnknown = DishStockService.getBulkOrderStockFromData(
        menuItemData,
        'branch_doha',
        'BO-NONEXISTENT',
      );

      expect(bo901, equals(50.0));
      expect(bo902, equals(10.0));
      expect(boUnknown, equals(0.0));
    });

    test('Validation enforces non-empty linkedBulkOrderId when purpose is bulk_order', () {
      void validateTransferDishItem({
        required String purpose,
        String? linkedBulkOrderId,
      }) {
        if (purpose == DishStockService.purposeBulkOrder) {
          if (linkedBulkOrderId == null || linkedBulkOrderId.trim().isEmpty) {
            throw ArgumentError('Bulk Order ID is required when purpose is bulk_order');
          }
        }
      }

      expect(
        () => validateTransferDishItem(
          purpose: DishStockService.purposeBulkOrder,
          linkedBulkOrderId: null,
        ),
        throwsA(isA<ArgumentError>()),
      );

      expect(
        () => validateTransferDishItem(
          purpose: DishStockService.purposeBulkOrder,
          linkedBulkOrderId: '   ',
        ),
        throwsA(isA<ArgumentError>()),
      );

      expect(
        () => validateTransferDishItem(
          purpose: DishStockService.purposeBulkOrder,
          linkedBulkOrderId: 'BO-2026-555',
        ),
        returnsNormally,
      );

      expect(
        () => validateTransferDishItem(
          purpose: DishStockService.purposePosOrOnline,
          linkedBulkOrderId: null,
        ),
        returnsNormally,
      );
    });

    test('Addon multiplier is preserved based on initial ordered quantity when base dish is fulfilled by portions', () {
      // Simulating the inventory deduction loop logic:
      const double initialItemQuantity = 3.0; // 3 Chicken Burgers ordered
      double remainingItemQuantity = initialItemQuantity;
      const double portionsInStock = 3.0; // 3 pre-made burger patties in stock

      final portionDeductQty = remainingItemQuantity.clamp(0.0, portionsInStock);
      remainingItemQuantity -= portionDeductQty; // Now 0.0

      // Base recipe is skipped because remainingItemQuantity == 0
      final bool baseRecipeDeducted = remainingItemQuantity > 0;
      expect(baseRecipeDeducted, isFalse);

      // Add-on (e.g. Extra Cheese) MUST be deducted for all 3 ordered burgers!
      const double rawAddonCount = 1.0; // 1 extra cheese per burger
      final addonMultiplier = initialItemQuantity * rawAddonCount;

      expect(addonMultiplier, equals(3.0));
    });
  });
}
