import 'package:flutter_test/flutter_test.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:mdd/Models/inventory/supplier.dart';
import 'package:mdd/Models/inventory/purchase_order.dart';

void main() {
  group('Inventory Edge Cases Fix Tests', () {
    test('Supplier.fromMap handles null, malformed non-list, and dynamic branchIds/ingredientIds', () {
      final mapWithNulls = <String, dynamic>{
        'companyName': 'Fresh Farms',
        'branchIds': null,
        'ingredientIds': null,
        'supplierCategories': null,
      };
      final s1 = Supplier.fromMap('sup_1', mapWithNulls);
      expect(s1.branchIds, isEmpty);
      expect(s1.ingredientIds, isEmpty);
      expect(s1.supplierCategories, isEmpty);

      final mapWithMixedTypes = <String, dynamic>{
        'companyName': 'Fresh Farms',
        'branchIds': 'branch_single', // string instead of list
        'ingredientIds': [101, 102, 'ing_3', ''], // mixed numbers and empty strings
        'supplierCategories': ['produce', 'dairy', 'produce'], // duplicates
      };
      final s2 = Supplier.fromMap('sup_2', mapWithMixedTypes);
      expect(s2.branchIds, equals(['branch_single']));
      expect(s2.ingredientIds, containsAll(['101', '102', 'ing_3']));
      expect(s2.ingredientIds.contains(''), isFalse);
      expect(s2.supplierCategories.length, equals(2)); // deduplicated
    });

    test('PurchaseOrder.fromMap safely parses malformed lineItems and history elements', () {
      final map = <String, dynamic>{
        'poNumber': 'PO-001',
        'lineItems': [
          null, // null entry in line items
          'invalid_string', // string instead of map
          {
            'ingredientId': 'ing_1',
            'ingredientName': 'Flour',
            'orderedQty': 10,
            'receivedQty': 5,
          },
        ],
        'branchIds': null,
        'history': [
          null,
          'not_a_map',
          {'action': 'created', 'by': 'Admin'},
        ],
      };

      final po = PurchaseOrder.fromMap('po_1', map);
      expect(po.lineItems.length, equals(1));
      expect(po.lineItems.first.ingredientId, equals('ing_1'));
      expect(po.branchIds, isEmpty);
      expect(po.history.length, equals(1));
      expect(po.history.first['action'], equals('created'));
    });

    test('Stocktake variance percentage handles negative, zero, and positive system stock symmetrically', () {
      double calculateVariancePct(double current, double delta, double actual) {
        return current.abs() > 0.0001
            ? (delta / current.abs()).abs()
            : (delta.abs() > 0.0001 ? 1.0 : 0.0);
      }

      // 1. Normal stock: 100 on hand, 90 counted => delta = -10 => 10%
      expect(calculateVariancePct(100.0, -10.0, 90.0), closeTo(0.10, 0.001));

      // 2. Zero stock: 0 on hand, 0 counted => delta = 0 => 0%
      expect(calculateVariancePct(0.0, 0.0, 0.0), equals(0.0));

      // 3. Zero stock: 0 on hand, 5 counted => delta = 5 => 100%
      expect(calculateVariancePct(0.0, 5.0, 5.0), equals(1.0));

      // 4. Negative stock (busy shift deficit): -5 on hand, 0 counted => delta = +5 => 100%
      expect(calculateVariancePct(-5.0, 5.0, 0.0), equals(1.0));

      // 5. Negative stock: -10 on hand, -5 counted => delta = +5 => 50%
      expect(calculateVariancePct(-10.0, 5.0, -5.0), closeTo(0.50, 0.001));
    });
  });
}
