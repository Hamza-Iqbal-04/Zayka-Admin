import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/ingredient_batch_model.dart';

void main() {
  group('IngredientBatch Model Tests', () {
    test('Correctly identifies active vs expired batches', () {
      final now = DateTime(2026, 10, 21, 12, 0);
      final activeBatch = IngredientBatch(
        id: 'b1',
        ingredientId: 'ing_chicken',
        ingredientName: 'Chicken Breast',
        branchIds: ['branch_1'],
        lotNumber: 'LOT-2026-10-001',
        receivedDate: now.subtract(const Duration(days: 2)),
        expiryDate: now.add(const Duration(days: 5)),
        quantityReceived: 50.0,
        quantityRemaining: 30.0,
        unit: 'kg',
      );

      final expiredBatch = IngredientBatch(
        id: 'b2',
        ingredientId: 'ing_chicken',
        ingredientName: 'Chicken Breast',
        branchIds: ['branch_1'],
        lotNumber: 'LOT-2026-10-002',
        receivedDate: now.subtract(const Duration(days: 10)),
        expiryDate: now.subtract(const Duration(days: 1)),
        quantityReceived: 20.0,
        quantityRemaining: 5.0,
        unit: 'kg',
      );

      expect(activeBatch.isExpired(now), isFalse);
      expect(activeBatch.isExpiringSoon(now, 7), isTrue);
      expect(activeBatch.isExpiringSoon(now, 2), isFalse);
      expect(activeBatch.isDepleted, isFalse);

      expect(expiredBatch.isExpired(now), isTrue);
      expect(expiredBatch.isDepleted, isFalse);
    });

    test('Identifies depleted batches when quantityRemaining is 0', () {
      final now = DateTime.now();
      final depletedBatch = IngredientBatch(
        id: 'b3',
        ingredientId: 'ing_beef',
        branchIds: ['branch_1'],
        lotNumber: 'LOT-BEEF-01',
        receivedDate: now,
        quantityReceived: 10.0,
        quantityRemaining: 0.0,
        unit: 'kg',
      );

      expect(depletedBatch.isDepleted, isTrue);
    });

    test('Serialization toMap and fromMap preserves all fields', () {
      final now = DateTime(2026, 10, 21, 10, 0);
      final batch = IngredientBatch(
        id: 'batch_test_1',
        ingredientId: 'ing_sauce',
        ingredientName: 'Tomato Sauce',
        branchIds: ['branch_1', 'branch_2'],
        lotNumber: 'LOT-SAUCE-99',
        supplierId: 'supp_123',
        supplierName: 'Global Foods',
        purchaseOrderId: 'po_555',
        receivedDate: now,
        expiryDate: now.add(const Duration(days: 30)),
        quantityReceived: 100.0,
        quantityRemaining: 85.5,
        unit: 'liters',
        costPerUnit: 4.50,
        status: 'active',
        notes: 'Cold storage row 4',
      );

      final map = batch.toMap();
      final restored = IngredientBatch.fromMap(map, 'batch_test_1');

      expect(restored.id, 'batch_test_1');
      expect(restored.ingredientId, 'ing_sauce');
      expect(restored.ingredientName, 'Tomato Sauce');
      expect(restored.branchIds, ['branch_1', 'branch_2']);
      expect(restored.lotNumber, 'LOT-SAUCE-99');
      expect(restored.supplierId, 'supp_123');
      expect(restored.purchaseOrderId, 'po_555');
      expect(restored.quantityReceived, 100.0);
      expect(restored.quantityRemaining, 85.5);
      expect(restored.unit, 'liters');
      expect(restored.costPerUnit, 4.50);
      expect(restored.status, 'active');
      expect(restored.notes, 'Cold storage row 4');
    });
  });
}
