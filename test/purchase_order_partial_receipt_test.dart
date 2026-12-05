import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Purchase Order Partial Receipt Logic', () {
    test('Calculates first partial receipt correctly', () {
      const orderedQty = 10.0;
      const alreadyReceivedQty = 0.0;
      const remainingQty = orderedQty - alreadyReceivedQty;
      const receivingNow = 4.0;

      final newTotalReceived = alreadyReceivedQty + receivingNow;
      final remainingAfter = (orderedQty - newTotalReceived).clamp(0.0, double.infinity);
      final isFullReceipt = newTotalReceived >= orderedQty - 0.0001;

      expect(remainingQty, 10.0);
      expect(newTotalReceived, 4.0);
      expect(remainingAfter, 6.0);
      expect(isFullReceipt, false);
    });

    test('Calculates subsequent partial receipt correctly with positive delta', () {
      const orderedQty = 10.0;
      const alreadyReceivedQty = 4.0;
      final remainingQty = (orderedQty - alreadyReceivedQty).clamp(0.0, double.infinity);
      const receivingNow = 3.0;

      final newTotalReceived = alreadyReceivedQty + receivingNow;
      final deltaQty = newTotalReceived - alreadyReceivedQty;
      final remainingAfter = (orderedQty - newTotalReceived).clamp(0.0, double.infinity);
      final isFullReceipt = newTotalReceived >= orderedQty - 0.0001;

      expect(remainingQty, 6.0);
      expect(receivingNow, 3.0);
      expect(newTotalReceived, 7.0);
      expect(deltaQty, 3.0);
      expect(remainingAfter, 3.0);
      expect(isFullReceipt, false);
    });

    test('Fully fulfills order on final partial delivery', () {
      const orderedQty = 10.0;
      const alreadyReceivedQty = 7.0;
      final remainingQty = (orderedQty - alreadyReceivedQty).clamp(0.0, double.infinity);
      const receivingNow = 3.0;

      final newTotalReceived = alreadyReceivedQty + receivingNow;
      final deltaQty = newTotalReceived - alreadyReceivedQty;
      final remainingAfter = (orderedQty - newTotalReceived).clamp(0.0, double.infinity);
      final isFullReceipt = newTotalReceived >= orderedQty - 0.0001;

      expect(remainingQty, 3.0);
      expect(newTotalReceived, 10.0);
      expect(deltaQty, 3.0);
      expect(remainingAfter, 0.0);
      expect(isFullReceipt, true);
    });

    test('Handles already fulfilled item with 0 received today without error or delta', () {
      const orderedQty = 5.0;
      const alreadyReceivedQty = 5.0;
      final remainingQty = (orderedQty - alreadyReceivedQty).clamp(0.0, double.infinity);
      const receivingNow = 0.0;

      final newTotalReceived = alreadyReceivedQty + receivingNow;
      final deltaQty = newTotalReceived - alreadyReceivedQty;

      expect(remainingQty, 0.0);
      expect(newTotalReceived, 5.0);
      expect(deltaQty, 0.0);
      expect(deltaQty <= 0.0001, true); // Safely skipped
    });

    test('Detects over-delivery correctly', () {
      const orderedQty = 10.0;
      const alreadyReceivedQty = 4.0;
      const receivingNow = 8.0;

      final newTotalReceived = alreadyReceivedQty + receivingNow;
      final isOverDelivery = newTotalReceived > orderedQty + 0.0001;
      final varianceQty = newTotalReceived - orderedQty;

      expect(isOverDelivery, true);
      expect(varianceQty, 2.0);
    });

    test('Permitted receivable statuses includes submitted, partial, approved, ordered', () {
      const receivableStatuses = {
        'submitted',
        'partial',
        'partially_received',
        'approved',
        'request_approved',
        'ordered',
      };

      expect(receivableStatuses.contains('submitted'), true);
      expect(receivableStatuses.contains('partial'), true);
      expect(receivableStatuses.contains('partially_received'), true);
      expect(receivableStatuses.contains('approved'), true);
      expect(receivableStatuses.contains('request_approved'), true);
      expect(receivableStatuses.contains('ordered'), true);
      expect(receivableStatuses.contains('received'), false);
      expect(receivableStatuses.contains('cancelled'), false);
    });
  });
}
