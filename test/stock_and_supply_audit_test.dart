import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/inventory/purchase_order.dart';
import 'package:mdd/Models/inventory/supplier.dart';
import 'package:mdd/Models/inventory/supplier_item_price.dart';
import 'package:mdd/services/inventory/supplier_price_service.dart';

void main() {
  group('Stock & Supply Audit Regressions', () {
    test('Supplier.initials handles extra, leading, trailing spaces safely', () {
      expect(Supplier(id: '1', companyName: 'Fresh Foods').initials, 'FF');
      expect(Supplier(id: '2', companyName: 'Fresh  Foods').initials, 'FF');
      expect(Supplier(id: '3', companyName: '  Fresh   ').initials, 'FR');
      expect(Supplier(id: '4', companyName: 'A').initials, 'A');
      expect(Supplier(id: '5', companyName: '   ').initials, 'S');
      expect(Supplier(id: '6', companyName: '').initials, 'S');
    });

    test('PurchaseOrderLineItem.fromMap parses string numbers & guards non-finite', () {
      final item = PurchaseOrderLineItem.fromMap({
        'ingredientId': 'ing-1',
        'ingredientName': 'Tomato',
        'orderedQty': '12.5',
        'receivedQty': '1,000.25',
        'unit': 'kg',
        'unitCost': double.nan,
        'quotedUnitCost': double.infinity,
        'normalizedUnitCost': '4.50',
      });
      expect(item.orderedQty, 12.5);
      expect(item.receivedQty, 1000.25);
      expect(item.unitCost, 0.0);
      expect(item.quotedUnitCost, 0.0);
      expect(item.normalizedUnitCost, 4.5);
    });

    test('PurchaseOrder.fromMap parses string totalAmount safely', () {
      final po = PurchaseOrder.fromMap('po-1', {
        'poNumber': 'PO-202612-001',
        'supplierId': 'sup-1',
        'supplierName': 'Al Meera',
        'status': 'submitted',
        'totalAmount': '2,345.75',
        'branchIds': ['b1'],
        'lineItems': const [],
      });
      expect(po.totalAmount, 2345.75);
    });

    test('SupplierPriceService.buildComparisonOptions ranks valid cheapest first', () {
      final suppliers = {
        's1': Supplier(id: 's1', companyName: 'Cheapest Inactive', isActive: false),
        's2': Supplier(id: 's2', companyName: 'Best Vendor', isActive: true, ratingAvg: 4.8, ratingCount: 5),
        's3': Supplier(id: 's3', companyName: 'Higher Vendor', isActive: true, ratingAvg: 4.2, ratingCount: 2),
      };
      final prices = [
        SupplierItemPrice(
          id: 'p1',
          supplierId: 's1',
          supplierName: 'Cheapest Inactive',
          ingredientId: 'ing-1',
          ingredientName: 'Onion',
          branchIds: const ['b1'],
          purchaseUnit: 'kg',
          stockUnit: 'kg',
          conversionFactorToStockUnit: 1,
          pricePerPurchaseUnit: 2,
          normalizedUnitCost: 2,
        ),
        SupplierItemPrice(
          id: 'p3',
          supplierId: 's3',
          supplierName: 'Higher Vendor',
          ingredientId: 'ing-1',
          ingredientName: 'Onion',
          branchIds: const ['b1'],
          purchaseUnit: 'kg',
          stockUnit: 'kg',
          conversionFactorToStockUnit: 1,
          pricePerPurchaseUnit: 6,
          normalizedUnitCost: 6,
        ),
        SupplierItemPrice(
          id: 'p2',
          supplierId: 's2',
          supplierName: 'Best Vendor',
          ingredientId: 'ing-1',
          ingredientName: 'Onion',
          branchIds: const ['b1'],
          purchaseUnit: 'kg',
          stockUnit: 'kg',
          conversionFactorToStockUnit: 1,
          pricePerPurchaseUnit: 4.5,
          normalizedUnitCost: 4.5,
        ),
      ];

      final options = SupplierPriceService.buildComparisonOptions(
        prices: prices,
        suppliersById: suppliers,
        ingredientId: 'ing-1',
        ingredientName: 'Onion',
        branchIds: const ['b1'],
        requestedQty: 10,
        requestedUnit: 'kg',
      );
      expect(options.first['supplierId'], 's2');
      expect(options.first['recommended'], true);
      expect(options.last['supplierId'], 's1');
      expect(options.last['warning'], 'Supplier inactive');
    });
  });
}
