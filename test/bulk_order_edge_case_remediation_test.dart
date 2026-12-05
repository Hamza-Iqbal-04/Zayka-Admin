import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/bulk_order_model.dart';

void main() {
  group('Bulk Order Fulfillment Type & Prep Status Tests', () {
    test('BulkOrderFulfillmentType correctly parses values and provides friendly labels', () {
      expect(BulkOrderFulfillmentTypeX.fromValue('dine_in_event'), BulkOrderFulfillmentType.dineInEvent);
      expect(BulkOrderFulfillmentTypeX.fromValue('pickup'), BulkOrderFulfillmentType.pickup);
      expect(BulkOrderFulfillmentTypeX.fromValue('catering_delivery'), BulkOrderFulfillmentType.cateringDelivery);
      expect(BulkOrderFulfillmentTypeX.fromValue('cateringdelivery'), BulkOrderFulfillmentType.cateringDelivery);
      expect(BulkOrderFulfillmentTypeX.fromValue('delivery'), BulkOrderFulfillmentType.cateringDelivery);
      expect(BulkOrderFulfillmentTypeX.fromValue('unknown'), BulkOrderFulfillmentType.dineInEvent);
      expect(BulkOrderFulfillmentTypeX.fromValue(null), BulkOrderFulfillmentType.dineInEvent);

      expect(BulkOrderFulfillmentType.dineInEvent.displayName, 'Dine-In Event');
      expect(BulkOrderFulfillmentType.pickup.displayName, 'Self-Pickup');
      expect(BulkOrderFulfillmentType.cateringDelivery.displayName, 'Catering / Delivery');
    });

    test('BulkOrderPrepStatus correctly parses values and lifecycle states', () {
      expect(BulkOrderPrepStatusX.fromValue('scheduled'), BulkOrderPrepStatus.scheduled);
      expect(BulkOrderPrepStatusX.fromValue('prep_in_progress'), BulkOrderPrepStatus.prepInProgress);
      expect(BulkOrderPrepStatusX.fromValue('ready_for_event'), BulkOrderPrepStatus.readyForEvent);
      expect(BulkOrderPrepStatusX.fromValue('dispatched'), BulkOrderPrepStatus.dispatched);
      expect(BulkOrderPrepStatusX.fromValue(null), BulkOrderPrepStatus.scheduled);

      expect(BulkOrderPrepStatus.scheduled.displayName, 'Scheduled');
      expect(BulkOrderPrepStatus.prepInProgress.displayName, 'Prep In Progress');
      expect(BulkOrderPrepStatus.readyForEvent.displayName, 'Ready for Event');
      expect(BulkOrderPrepStatus.dispatched.displayName, 'Dispatched');
    });

    test('Kitchen prep lead time due check correctly triggers based on prepLeadTimeHours', () {
      final now = DateTime(2026, 10, 10, 12, 0); // 12:00 PM
      final orderEventAt6pm = BulkOrder(
        id: 'bo_prep_1',
        branchId: 'branch_1',
        eventName: 'Dinner Banquet',
        customerName: 'Ahmad',
        partySize: 50,
        eventDate: DateTime(2026, 10, 10, 18, 0), // 6:00 PM (6 hours ahead)
        prepLeadTimeHours: 8, // Needs 8 hours lead time
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 500,
        advanceDeposit: 100,
        createdBy: 'admin',
        createdAt: now.subtract(const Duration(days: 1)),
      );

      // Event is 6 hours away, lead time is 8 hours -> Prep is DUE!
      expect(orderEventAt6pm.isPrepDue(now), isTrue);

      final orderEventTomorrow = orderEventAt6pm.copyWith(
        eventDate: DateTime(2026, 10, 11, 18, 0), // 30 hours away
        prepLeadTimeHours: 8,
      );
      // Event is 30 hours away, lead time is 8 hours -> Prep is NOT yet due
      expect(orderEventTomorrow.isPrepDue(now), isFalse);
    });
  });

  group('Composite Table & Floor Plan Allocation Edge Cases', () {
    test('Composite tables with multiple tableIds and tableNames resolve correctly', () {
      final multiTableOrder = BulkOrder(
        id: 'bo_comp_1',
        branchId: 'branch_1',
        eventName: 'Wedding Reception',
        customerName: 'Fatima',
        partySize: 60,
        eventDate: DateTime(2026, 10, 15, 19, 0),
        tableIds: const ['tbl_vip_1', 'tbl_vip_2', 'tbl_vip_3'],
        tableNames: const ['VIP Hall 1', 'VIP Hall 2', 'VIP Hall 3'],
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 3000,
        advanceDeposit: 1000,
        createdBy: 'manager',
        createdAt: DateTime(2026, 10, 1),
      );

      expect(multiTableOrder.isMultiTable, isTrue);
      expect(multiTableOrder.effectiveTableIds, ['tbl_vip_1', 'tbl_vip_2', 'tbl_vip_3']);
      expect(multiTableOrder.effectiveTableNames, ['VIP Hall 1', 'VIP Hall 2', 'VIP Hall 3']);
      expect(multiTableOrder.tableDisplayLabel, 'VIP Hall 1 + VIP Hall 2 + VIP Hall 3 (3 tables)');
    });

    test('Backward compatibility: single legacy tableId gracefully populates effectiveTableIds', () {
      final legacyOrder = BulkOrder(
        id: 'bo_leg_1',
        branchId: 'branch_1',
        eventName: 'Birthday Party',
        customerName: 'Khalid',
        partySize: 12,
        eventDate: DateTime(2026, 10, 12, 14, 0),
        tableId: 'tbl_t12',
        tableName: 'Table 12',
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 600,
        advanceDeposit: 200,
        createdBy: 'staff',
        createdAt: DateTime(2026, 10, 1),
      );

      expect(legacyOrder.isMultiTable, isFalse);
      expect(legacyOrder.effectiveTableIds, ['tbl_t12']);
      expect(legacyOrder.effectiveTableNames, ['Table 12']);
      expect(legacyOrder.tableDisplayLabel, 'Table 12');
    });

    test('Unassigned table returns friendly label', () {
      final unassignedOrder = BulkOrder(
        id: 'bo_unassigned',
        branchId: 'branch_1',
        eventName: 'Delivery Catering',
        customerName: 'Ali',
        partySize: 20,
        eventDate: DateTime(2026, 10, 12, 14, 0),
        fulfillmentType: BulkOrderFulfillmentType.cateringDelivery,
        deliveryAddress: 'Al Sadd, Street 901',
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 1200,
        advanceDeposit: 500,
        createdBy: 'staff',
        createdAt: DateTime(2026, 10, 1),
      );

      expect(unassignedOrder.effectiveTableIds, isEmpty);
      expect(unassignedOrder.effectiveTableNames, isEmpty);
      expect(unassignedOrder.isMultiTable, isFalse);
      expect(unassignedOrder.tableDisplayLabel, 'Unassigned');
    });

    test('Setup window allows non-overlapping daytime seatings while locking event window', () {
      // Event is at 7:00 PM (19:00).
      final eventTime = DateTime(2026, 10, 20, 19, 0);
      final setupStart = eventTime.subtract(const Duration(minutes: 90)); // 17:30 (5:30 PM)
      final teardownEnd = eventTime.add(const Duration(minutes: 180));    // 22:00 (10:00 PM)

      // Lunch reservation at 12:30 PM (ends at 14:00 PM)
      final lunchStart = DateTime(2026, 10, 20, 12, 30);
      final lunchEnd = lunchStart.add(const Duration(minutes: 90)); // 14:00

      // Overlap helper
      bool isConflict(DateTime resStart, DateTime resEnd) {
        return resStart.isBefore(teardownEnd) && resEnd.isAfter(setupStart);
      }

      // Lunch does NOT conflict with the evening banquet setup window
      expect(isConflict(lunchStart, lunchEnd), isFalse,
          reason: 'Lunch walk-in/reservation at 12:30 PM should not be locked out by a 7:00 PM event');

      // Afternoon tea starting at 5:00 PM (17:00) ending at 6:30 PM (18:30) conflicts with 5:30 PM setup
      final afternoonTeaStart = DateTime(2026, 10, 20, 17, 0);
      final afternoonTeaEnd = DateTime(2026, 10, 20, 18, 30);
      expect(isConflict(afternoonTeaStart, afternoonTeaEnd), isTrue,
          reason: 'Dining overlapping into 90m pre-event setup buffer must be protected from double-booking');
    });
  });

  group('Tax, Service Fee & Financial Calculation Tests', () {
    test('Calculated total includes subtotal, tax, service fees, and discounts', () {
      const line1 = BulkOrderLineItem(
        menuItemId: 'm1',
        menuItemName: 'Lamb Mandi Platter',
        categoryName: 'Mains',
        quantity: 10,
        unitPrice: 100.0,
      ); // 1,000 QAR
      const line2 = BulkOrderLineItem(
        menuItemId: 'm2',
        menuItemName: 'Kunafa Tray',
        categoryName: 'Desserts',
        quantity: 5,
        unitPrice: 40.0,
      ); // 200 QAR

      final order = BulkOrder(
        id: 'bo_fin_1',
        branchId: 'branch_1',
        eventName: 'Corporate Dinner',
        customerName: 'QNB',
        partySize: 50,
        eventDate: DateTime(2026, 10, 25, 20, 0),
        status: BulkOrderStatus.confirmed,
        lineItems: const [line1, line2],
        ingredientReservations: const [],
        totalAmount: 1300.0,
        subtotalAmount: 1200.0,
        taxAmount: 60.0, // 5% VAT
        serviceFeeAmount: 90.0, // Event Service Fee
        discountAmount: 50.0, // Corporate discount
        advanceDeposit: 500.0,
        createdBy: 'admin',
        createdAt: DateTime(2026, 10, 1),
      );

      expect(order.effectiveSubtotal, 1200.0);
      // calculatedTotal = 1200 + 60 + 90 - 50 = 1300
      expect(order.calculatedTotal, 1300.0);
      expect(order.remainingBalance, 800.0);
    });

    test('Tender metadata and register session are safely preserved', () {
      final orderWithTender = BulkOrder(
        id: 'bo_tender_1',
        branchId: 'branch_1',
        eventName: 'Anniversary Dinner',
        customerName: 'Saeed',
        partySize: 20,
        eventDate: DateTime(2026, 10, 30, 19, 0),
        status: BulkOrderStatus.draft,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 800.0,
        advanceDeposit: 300.0,
        depositPaymentMethod: 'card_visa',
        depositRegisterSessionId: 'sess_reg_04',
        depositReceiptNumber: 'RCP-2026-9921',
        createdBy: 'cashier_1',
        createdAt: DateTime(2026, 10, 1),
      );

      final map = orderWithTender.toMap();
      expect(map['depositPaymentMethod'], 'card_visa');
      expect(map['depositRegisterSessionId'], 'sess_reg_04');
      expect(map['depositReceiptNumber'], 'RCP-2026-9921');
    });
  });

  group('Cancellation Refund Sliding Scale Policy Engine Tests', () {
    test('> 48 hours before event: 100% refund, 0% cancellation fee', () {
      final now = DateTime(2026, 10, 10, 10, 0);
      final eventDate = DateTime(2026, 10, 15, 18, 0); // ~128 hours away (> 48h)

      final order = BulkOrder(
        id: 'bo_refund_1',
        branchId: 'branch_1',
        eventName: 'Gala',
        customerName: 'Hassan',
        partySize: 100,
        eventDate: eventDate,
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 5000.0,
        advanceDeposit: 2000.0,
        createdBy: 'admin',
        createdAt: DateTime(2026, 10, 1),
      );

      final calc = order.calculateCancellationRefund(referenceTime: now);
      expect(calc.feePercentage, 0.0);
      expect(calc.cancellationFeeAmount, 0.0);
      expect(calc.refundableAmount, 2000.0);
      expect(calc.policyTier, 'Full Refund (>48h notice)');
    });

    test('24 to 48 hours before event: 20% fee, 80% refundable', () {
      final now = DateTime(2026, 10, 10, 10, 0);
      final eventDate = DateTime(2026, 10, 11, 18, 0); // 32 hours away (24h - 48h)

      final order = BulkOrder(
        id: 'bo_refund_2',
        branchId: 'branch_1',
        eventName: 'Gala',
        customerName: 'Hassan',
        partySize: 100,
        eventDate: eventDate,
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 5000.0,
        advanceDeposit: 2000.0,
        createdBy: 'admin',
        createdAt: DateTime(2026, 10, 1),
      );

      final calc = order.calculateCancellationRefund(referenceTime: now);
      expect(calc.feePercentage, 0.20);
      expect(calc.cancellationFeeAmount, 400.0);
      expect(calc.refundableAmount, 1600.0);
      expect(calc.policyTier, 'Partial Refund with 20% Prep/Reservation Fee (24h-48h notice)');
    });

    test('< 24 hours before event: 50% fee, 50% refundable', () {
      final now = DateTime(2026, 10, 10, 10, 0);
      final eventDate = DateTime(2026, 10, 10, 20, 0); // 10 hours away (< 24h)

      final order = BulkOrder(
        id: 'bo_refund_3',
        branchId: 'branch_1',
        eventName: 'Gala',
        customerName: 'Hassan',
        partySize: 100,
        eventDate: eventDate,
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 5000.0,
        advanceDeposit: 2000.0,
        createdBy: 'admin',
        createdAt: DateTime(2026, 10, 1),
      );

      final calc = order.calculateCancellationRefund(referenceTime: now);
      expect(calc.feePercentage, 0.50);
      expect(calc.cancellationFeeAmount, 1000.0);
      expect(calc.refundableAmount, 1000.0);
      expect(calc.policyTier, 'Late Cancellation with 50% Retained Deposit (<24h notice)');
    });

    test('Post-event or no-show: 100% forfeiture, 0% refund', () {
      final now = DateTime(2026, 10, 10, 22, 0);
      final eventDate = DateTime(2026, 10, 10, 18, 0); // 4 hours in past

      final order = BulkOrder(
        id: 'bo_refund_4',
        branchId: 'branch_1',
        eventName: 'Gala',
        customerName: 'Hassan',
        partySize: 100,
        eventDate: eventDate,
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 5000.0,
        advanceDeposit: 2000.0,
        createdBy: 'admin',
        createdAt: DateTime(2026, 10, 1),
      );

      final calc = order.calculateCancellationRefund(referenceTime: now);
      expect(calc.feePercentage, 1.0);
      expect(calc.cancellationFeeAmount, 2000.0);
      expect(calc.refundableAmount, 0.0);
      expect(calc.policyTier, '100% Forfeited Deposit (Post-Event / No-Show)');
    });

    test('Cancellation ledger serialization and deserialization roundtrip', () {
      final refundTime = DateTime(2026, 10, 10, 14, 0);
      final cancelledOrder = BulkOrder(
        id: 'bo_can_1',
        branchId: 'branch_1',
        eventName: 'Conference Luncheon',
        customerName: 'Ooredoo',
        partySize: 80,
        eventDate: DateTime(2026, 10, 12, 12, 0),
        status: BulkOrderStatus.cancelled,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 4000.0,
        advanceDeposit: 1500.0,
        cancellationFeeAmount: 300.0,
        refundedAmount: 1200.0,
        refundMethod: 'original_card',
        refundProcessedAt: refundTime,
        refundProcessedBy: 'supervisor_salim',
        refundTxId: 'RFND-TX-88319',
        createdBy: 'admin',
        createdAt: DateTime(2026, 10, 1),
      );

      final map = cancelledOrder.toMap();
      expect(map['cancellationFeeAmount'], 300.0);
      expect(map['refundedAmount'], 1200.0);
      expect(map['refundMethod'], 'original_card');
      expect(map['refundProcessedBy'], 'supervisor_salim');
      expect(map['refundTxId'], 'RFND-TX-88319');

      final restored = BulkOrder.fromMap(map, 'bo_can_1');
      expect(restored.cancellationFeeAmount, 300.0);
      expect(restored.refundedAmount, 1200.0);
      expect(restored.refundMethod, 'original_card');
      expect(restored.refundProcessedBy, 'supervisor_salim');
      expect(restored.refundTxId, 'RFND-TX-88319');
    });
  });
}
