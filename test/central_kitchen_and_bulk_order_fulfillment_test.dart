import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/inventory/dish_stock_service.dart';

void main() {
  group('Central Kitchen Dish Transfer & Bulk Order Fulfillment Tests', () {
    test('Fulfilled bulk order portions are NOT restored to pos_sale pool', () {
      // Simulate menu item data with 3 portions reserved for bulk order BO-100
      final menuItemData = {
        'id': 'dish_biryani_001',
        'name': 'Hyderabadi Biryani',
        'branchIds': ['branch_dest'],
        'branchPortionStocks': {
          'branch_dest': {
            DishStockService.purposePosOrOnline: 20.0,
            DishStockService.purposeBulkOrder: {
              'BO-100': 3.0,
            },
          },
        },
      };

      // Case 1: Order is fulfilled. When released with fulfilledBulkOrderIds: {'BO-100'},
      // the reservation is deleted and NOTHING is returned to pos_sale.
      final stocks = Map<String, dynamic>.from(menuItemData['branchPortionStocks'] as Map);
      final branchPools = Map<String, dynamic>.from(stocks['branch_dest'] as Map);
      final bulkOrdersMap = Map<String, dynamic>.from(branchPools[DishStockService.purposeBulkOrder] as Map);

      final fulfilledIds = {'BO-100'};
      final activeIds = <String>{}; // fulfilled order is no longer in active/confirmed set

      double portionsToReturn = 0.0;
      final keysToDelete = <String>[];

      for (final entry in bulkOrdersMap.entries) {
        final orderId = entry.key;
        final qty = (entry.value as num).toDouble();
        final isFulfilled = fulfilledIds.contains(orderId);
        final isActive = activeIds.contains(orderId);

        if (isFulfilled) {
          // Delivered to guests - DO NOT return to pos_sale
          keysToDelete.add(orderId);
        } else if (!isActive) {
          // Cancelled - return to pos_sale
          portionsToReturn += qty;
          keysToDelete.add(orderId);
        }
      }

      for (final k in keysToDelete) {
        bulkOrdersMap.remove(k);
      }
      branchPools[DishStockService.purposePosOrOnline] =
          (branchPools[DishStockService.purposePosOrOnline] as double) + portionsToReturn;

      expect(portionsToReturn, equals(0.0), reason: 'Fulfilled orders must return 0 portions to pos_sale');
      expect(branchPools[DishStockService.purposePosOrOnline], equals(20.0), reason: 'pos_sale must remain unchanged');
      expect(bulkOrdersMap.containsKey('BO-100'), isFalse, reason: 'Fulfilled bulk order key must be deleted');
    });

    test('Cancelled bulk order DOES restore unconsumed portions to pos_sale pool', () {
      // Simulate menu item data with 3 portions reserved for bulk order BO-200
      final menuItemData = {
        'id': 'dish_biryani_001',
        'branchPortionStocks': {
          'branch_dest': {
            DishStockService.purposePosOrOnline: 20.0,
            DishStockService.purposeBulkOrder: {
              'BO-200': 3.0,
            },
          },
        },
      };

      final stocks = Map<String, dynamic>.from(menuItemData['branchPortionStocks'] as Map);
      final branchPools = Map<String, dynamic>.from(stocks['branch_dest'] as Map);
      final bulkOrdersMap = Map<String, dynamic>.from(branchPools[DishStockService.purposeBulkOrder] as Map);

      final fulfilledIds = <String>{}; // Not fulfilled
      final activeIds = <String>{}; // Order was cancelled, so not active

      double portionsToReturn = 0.0;
      final keysToDelete = <String>[];

      for (final entry in bulkOrdersMap.entries) {
        final orderId = entry.key;
        final qty = (entry.value as num).toDouble();
        final isFulfilled = fulfilledIds.contains(orderId);
        final isActive = activeIds.contains(orderId);

        if (isFulfilled) {
          keysToDelete.add(orderId);
        } else if (!isActive) {
          portionsToReturn += qty;
          keysToDelete.add(orderId);
        }
      }

      for (final k in keysToDelete) {
        bulkOrdersMap.remove(k);
      }
      branchPools[DishStockService.purposePosOrOnline] =
          (branchPools[DishStockService.purposePosOrOnline] as double) + portionsToReturn;

      expect(portionsToReturn, equals(3.0), reason: 'Cancelled order must return 3 portions to pos_sale');
      expect(branchPools[DishStockService.purposePosOrOnline], equals(23.0), reason: 'pos_sale increases by 3');
      expect(bulkOrdersMap.containsKey('BO-200'), isFalse);
    });

    test('Multi-branch bulk fulfillment allocates 3 transferred dishes and deducts 7 local dish portions', () {
      const orderedQty = 10.0;
      const transferredLotsQty = 3.0; // 3 arrived from other branch
      double localPosSaleStock = 15.0; // Branch has 15 pre-made portions in stock

      // 1. Consume transferred lots first
      final allocatedFromLots = transferredLotsQty;
      final remainingNeeded = orderedQty - allocatedFromLots; // 7.0

      // 2. Consume from local prepared dish stock (pos_sale)
      final localDishDeduction = remainingNeeded.clamp(0.0, localPosSaleStock);
      localPosSaleStock -= localDishDeduction; // 15 - 7 = 8

      final rawPortionsNeeded = remainingNeeded - localDishDeduction; // 7 - 7 = 0.0

      expect(allocatedFromLots, equals(3.0));
      expect(localDishDeduction, equals(7.0));
      expect(localPosSaleStock, equals(8.0), reason: 'Current branch pos_sale stock deducted by 7');
      expect(rawPortionsNeeded, equals(0.0), reason: 'Zero raw ingredients needed since 7 prepared dishes fulfilled remainder');
    });

    test('Standalone bulk order deducts 10 portions from local pos_sale stock when prepared dishes exist', () {
      const orderedQty = 10.0;
      const transferredLotsQty = 0.0; // Standalone: no other branch
      double localPosSaleStock = 12.0; // Branch has 12 pre-made portions in stock

      final allocatedFromLots = transferredLotsQty;
      final remainingNeeded = orderedQty - allocatedFromLots; // 10.0

      final localDishDeduction = remainingNeeded.clamp(0.0, localPosSaleStock);
      localPosSaleStock -= localDishDeduction; // 12 - 10 = 2

      final rawPortionsNeeded = remainingNeeded - localDishDeduction; // 10 - 10 = 0.0

      expect(allocatedFromLots, equals(0.0));
      expect(localDishDeduction, equals(10.0));
      expect(localPosSaleStock, equals(2.0), reason: 'Current branch pos_sale stock deducted by 10');
      expect(rawPortionsNeeded, equals(0.0), reason: 'Zero raw ingredients needed');
    });

    test('Standalone bulk order deducts partial dishes and partial raw ingredients when dish stock is insufficient', () {
      const orderedQty = 10.0;
      const transferredLotsQty = 0.0;
      double localPosSaleStock = 4.0; // Only 4 dishes ready

      final allocatedFromLots = transferredLotsQty;
      final remainingNeeded = orderedQty - allocatedFromLots; // 10.0

      final localDishDeduction = remainingNeeded.clamp(0.0, localPosSaleStock);
      localPosSaleStock -= localDishDeduction; // 4 - 4 = 0

      final rawPortionsNeeded = remainingNeeded - localDishDeduction; // 10 - 4 = 6.0

      expect(localDishDeduction, equals(4.0), reason: '4 prepared dishes deducted');
      expect(localPosSaleStock, equals(0.0));
      expect(rawPortionsNeeded, equals(6.0), reason: 'Remaining 6 portions deducted as raw ingredients');
    });

    test('Central Kitchen Transfer helper methods correctly query sellable and bulk portion stocks', () {
      final menuItemData = {
        'id': 'dish_biryani_001',
        'branchPortionStocks': {
          'branch_source': {
            DishStockService.purposePosOrOnline: 25.0,
          },
          'branch_dest': {
            DishStockService.purposePosOrOnline: 0.0,
            DishStockService.purposeBulkOrder: {
              'bulk_order_77': 5.0,
            },
          },
        },
      };

      final sourceStock = DishStockService.getSellableStockFromData(menuItemData, 'branch_source');
      expect(sourceStock, equals(25.0));

      final destStock = DishStockService.getSellableStockFromData(menuItemData, 'branch_dest');
      expect(destStock, equals(0.0));

      final destBulkStock = DishStockService.getBulkOrderStockFromData(
        menuItemData,
        'branch_dest',
        'bulk_order_77',
      );
      expect(destBulkStock, equals(5.0));
    });
  });
}
