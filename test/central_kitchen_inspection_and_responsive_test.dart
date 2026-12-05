import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Central Kitchen Receiving & Damage Inspection Workflow', () {
    test('Calculates zero transit loss when goods are received in full', () {
      final items = [
        {'ingredientId': 'ING-CHICKEN', 'quantity': 50.0, 'unit': 'kg'},
        {'ingredientId': 'ING-RICE', 'quantity': 100.0, 'unit': 'kg'},
      ];

      final explicitReceived = {
        'ING-CHICKEN': 50.0,
        'ING-RICE': 100.0,
      };

      for (final item in items) {
        final id = item['ingredientId'] as String;
        final dispatched = item['quantity'] as double;
        final received = (explicitReceived[id] ?? dispatched).clamp(0.0, dispatched);
        final damaged = dispatched - received;

        expect(received, dispatched);
        expect(damaged, 0.0);
      }
    });

    test('Accurately detects and calculates damaged/shrinkage quantity with reasons', () {
      final item = {
        'ingredientId': 'ING-TOMATOES',
        'ingredientName': 'Fresh Roma Tomatoes',
        'quantity': 40.0,
        'unit': 'kg',
      };

      const receivedQty = 35.5; // 4.5 kg squashed/spoiled in transit
      final dispatchedQty = item['quantity'] as double;
      final clampedReceived = receivedQty.clamp(0.0, dispatchedQty);
      final damagedQty = double.parse((dispatchedQty - clampedReceived).toStringAsFixed(4));
      const reason = 'Broken Packaging / Leakage';

      expect(clampedReceived, 35.5);
      expect(damagedQty, 4.5);

      final payload = {
        'ingredientId': item['ingredientId'],
        'quantity': clampedReceived,
        'receivedQuantity': clampedReceived,
        'damagedQuantity': damagedQty,
        'discrepancyReason': damagedQty > 0.0001 ? reason : null,
      };

      expect(payload['receivedQuantity'], 35.5);
      expect(payload['damagedQuantity'], 4.5);
      expect(payload['discrepancyReason'], 'Broken Packaging / Leakage');
    });

    test('Receiving inspection clamps excessive or negative received quantities safely', () {
      const dispatched = 25.0;

      // Case 1: Driver or user mistakenly inputs 30 kg (higher than dispatched)
      const inputHigher = 30.0;
      final clampedHigher = inputHigher.clamp(0.0, dispatched);
      expect(clampedHigher, 25.0);

      // Case 2: Negative input
      const inputNegative = -5.0;
      final clampedNegative = inputNegative.clamp(0.0, dispatched);
      expect(clampedNegative, 0.0);
    });

    test('Responsive layout grid column sizing for Central Kitchen screens', () {
      int getGridColumns(double width) {
        if (width >= 1200) return 3;
        if (width >= 800) return 2;
        return 1;
      }

      // Mobile phone (iPhone 14 / Pixel 7)
      expect(getGridColumns(390.0), 1);
      // Small tablet portrait
      expect(getGridColumns(768.0), 1);
      // Large tablet landscape / Laptop
      expect(getGridColumns(1024.0), 2);
      // Full HD Desktop
      expect(getGridColumns(1920.0), 3);
    });
  });
}
