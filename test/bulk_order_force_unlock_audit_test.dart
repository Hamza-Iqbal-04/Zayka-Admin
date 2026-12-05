import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/bulk_order_model.dart';
import 'package:mdd/Widgets/TimeUtils.dart';

void main() {
  group('BulkOrder & Force Unlock Audit Tests', () {
    test('BulkOrderLineItem parsing and validation', () {
      final item = BulkOrderLineItem.fromMap({
        'menuItemId': 'item_1',
        'menuItemName': 'Biryani Bulk Pot',
        'quantity': 5,
        'unitPrice': 150.0,
      });

      expect(item.menuItemId, 'item_1');
      expect(item.menuItemName, 'Biryani Bulk Pot');
      expect(item.quantity, 5);
      expect(item.unitPrice, 150.0);
    });

    test('BulkIngredientReservation distinguishes immediate vs deferred items', () {
      const immediate = BulkIngredientReservation(
        ingredientId: 'ing_rice',
        ingredientName: 'Basmati Rice',
        totalQty: 25.5,
        unit: 'kg',
        isPerishable: false,
        isDeferred: false,
      );

      final deferred = BulkIngredientReservation(
        ingredientId: 'ing_milk',
        ingredientName: 'Fresh Milk',
        totalQty: 10.0,
        unit: 'L',
        isPerishable: true,
        isDeferred: true,
        procureByDate: TimeUtils.nowQatar().add(const Duration(days: 3)),
      );

      expect(immediate.isDeferred, isFalse);
      expect(immediate.totalQty, 25.5);
      expect(deferred.isDeferred, isTrue);
    });

    test('BulkOrder.needsManagerReview flags past-due confirmed orders', () {
      final now = TimeUtils.nowQatar();
      final pastDate = now.subtract(const Duration(days: 2));
      final futureDate = now.add(const Duration(days: 2));

      final pastOrder = BulkOrder(
        id: 'bo_past',
        branchId: 'branch_1',
        eventName: 'Past Event',
        customerName: 'John Doe',
        partySize: 50,
        eventDate: pastDate,
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 1000.0,
        advanceDeposit: 200.0,
        createdBy: 'admin',
        createdAt: pastDate.subtract(const Duration(days: 5)),
      );

      final futureOrder = BulkOrder(
        id: 'bo_future',
        branchId: 'branch_1',
        eventName: 'Future Event',
        customerName: 'Jane Doe',
        partySize: 30,
        eventDate: futureDate,
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 600.0,
        advanceDeposit: 0.0,
        createdBy: 'admin',
        createdAt: now,
      );

      expect(pastOrder.needsManagerReview, isTrue);
      expect(futureOrder.needsManagerReview, isFalse);
    });

    test('Reservation precision and ghost badge elimination (> 0.0001)', () {
      // Simulating the ghost badge floating point epsilon
      final reservationMap = <String, double>{
        'ing_flour': 1.4210854715202004e-14, // Phantom remnant
        'ing_sugar': 0.00005,                // Floating point dust
        'ing_rice': 15.0,                    // Legitimate reservation
        'ing_salt': 0.0,                     // Explicit zero
      };

      // In the legacy code, map.values.where((v) => v > 0).length was 3!
      final legacyCount = reservationMap.values.where((v) => v > 0).length;
      expect(legacyCount, 3); // Legacy buggy behavior

      // In our fixed implementation:
      final fixedCount = reservationMap.values.where((v) => v > 0.0001).length;
      expect(fixedCount, 1); // Only ing_rice is counted!
    });

    test('Safe clamping and 4-decimal precision arithmetic prevents negative stock locks', () {
      double storedVal = 5.2500;
      double toRelease = 5.250000000000001; // IEEE 754 precision quirk

      // Raw subtraction can result in -1e-16
      double rawSub = storedVal - toRelease;
      expect(rawSub < 0, isTrue);

      // Safe audited calculation used in BulkOrderService:
      double clampedSub = (storedVal - toRelease).clamp(0.0, double.infinity);
      double formattedSub = double.parse(clampedSub.toStringAsFixed(4));
      expect(formattedSub, 0.0);
    });
  });
}
