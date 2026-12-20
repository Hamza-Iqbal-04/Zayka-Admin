import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/TimeUtils.dart';
import 'package:mdd/services/pos/bulk_order_model.dart';
import 'package:mdd/services/pos/bulk_order_service.dart';
import 'package:mdd/services/pos/reservation_model.dart';
import 'package:mdd/services/pos/reservation_service.dart';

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

  group('Bulk Order Timing Window & Multi-Table Overlap Guards', () {
    setUpAll(() {
      TimeUtils.initialize('Asia/Qatar');
    });

    test('BulkOrder normalizes event time to restaurant timezone and formats full window', () {
      // 16:00 UTC == 19:00 Asia/Qatar (UTC+3)
      final utcStart = DateTime.utc(2026, 12, 20, 16, 0);
      final order = BulkOrder(
        id: 'bo_tz_1',
        branchId: 'b1',
        eventName: 'Gala Dinner',
        customerName: 'Nadia',
        partySize: 14,
        eventDate: utcStart,
        eventDurationMinutes: 180,
        setupBufferMinutes: 0,
        tableIds: const ['t1'],
        tableNames: const ['Table 1'],
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 1000,
        createdBy: 'cashier',
        createdAt: utcStart,
      );

      expect(order.restaurantEventDate.hour, 19);
      expect(order.eventTimeWindowDisplay, '7:00 PM – 10:00 PM');
      expect(order.eventDateDisplay, 'Dec 20, 2026 · 7:00 PM – 10:00 PM');

      final map = order.toMap();
      final restored = BulkOrder.fromMap(map, 'bo_tz_1');
      expect(restored.eventDurationMinutes, 180);
      expect(restored.setupBufferMinutes, 0);
      expect(restored.restaurantEventDate.hour, 19);
      expect(restored.eventTimeWindowDisplay, '7:00 PM – 10:00 PM');
    });

    test('TableReservation keeps displayed event start time accurate even with setup buffer', () {
      final eventStart = TimeUtils.restaurantDateTime(2026, 12, 20, 19, 0);
      final blockStart = eventStart.subtract(const Duration(minutes: 30));
      final res = TableReservation(
        id: 'bo_res_1',
        tableId: 't1',
        tableName: 'Table 1',
        tableIds: const ['t1', 't2'],
        tableNames: const ['Table 1', 'Table 2'],
        customerName: 'Nadia',
        partySize: 16,
        dateTime: blockStart,
        durationMinutes: 210,
        eventStartTime: eventStart,
        setupBufferMinutes: 30,
        bookingType: 'bulk_order',
        status: ReservationStatus.upcoming,
        createdBy: 'cashier',
        createdAt: blockStart,
      );

      expect(res.timeDisplay, '7:00 PM');
      expect(res.windowDisplay, '7:00 PM – 10:00 PM');
      // Secondary table t2 is also detected in overlap check
      final conflict = ReservationService.firstConflictForWindow(
        reservations: [res],
        tableId: 't2',
        dateTime: TimeUtils.restaurantDateTime(2026, 12, 20, 20, 0),
        durationMinutes: 90,
      );
      expect(conflict?.id, 'bo_res_1');

      // Excluding the booking itself returns null
      final selfCheck = ReservationService.firstConflictForWindow(
        reservations: [res],
        tableId: 't2',
        dateTime: TimeUtils.restaurantDateTime(2026, 12, 20, 20, 0),
        durationMinutes: 90,
        excludeReservationId: 'bo_res_1',
      );
      expect(selfCheck, isNull);
    });

    test('evaluateTableConflicts detects overlapping reservations, drafts, and suggests free combos', () {
      final tables = <String, dynamic>{
        't1': {'name': 'Table 1', 'seats': 6, 'status': 'available'},
        't2': {'name': 'Table 2', 'seats': 8, 'status': 'available'},
        't3': {'name': 'Table 3', 'seats': 6, 'status': 'available'},
        't4': {'name': 'Table 4', 'seats': 8, 'status': 'available'},
      };

      final existingReservation = TableReservation(
        id: 'res_existing',
        tableId: 't1',
        tableName: 'Table 1',
        tableIds: const ['t1'],
        tableNames: const ['Table 1'],
        customerName: 'Ali',
        partySize: 4,
        dateTime: TimeUtils.restaurantDateTime(2026, 12, 22, 18, 0),
        durationMinutes: 90,
        status: ReservationStatus.upcoming,
        createdBy: 'staff',
        createdAt: TimeUtils.nowQatar(),
      );

      final draftBulkOrder = BulkOrder(
        id: 'bo_draft_other',
        branchId: 'b1',
        eventName: 'Team Dinner',
        customerName: 'Sara',
        partySize: 8,
        eventDate: TimeUtils.restaurantDateTime(2026, 12, 22, 19, 30),
        eventDurationMinutes: 120,
        tableId: 't2',
        tableName: 'Table 2',
        tableIds: const ['t2'],
        tableNames: const ['Table 2'],
        status: BulkOrderStatus.draft,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 400,
        createdBy: 'cashier',
        createdAt: TimeUtils.nowQatar(),
      );

      // Try booking t1 & t2 from 7:00 PM – 10:00 PM for 12 guests:
      // t1 overlaps existingReservation (6:00–7:30 PM), t2 overlaps draftBulkOrder (7:30–9:30 PM)
      final report = BulkOrderService.evaluateTableConflicts(
        branchTables: tables,
        reservations: [existingReservation],
        bulkOrders: [draftBulkOrder],
        selectedTableIds: const ['t1', 't2'],
        eventDate: TimeUtils.restaurantDateTime(2026, 12, 22, 19, 0),
        eventDurationMinutes: 180,
        partySize: 12,
        now: TimeUtils.restaurantDateTime(2026, 12, 22, 12, 0),
      );

      expect(report.hasConflict, isTrue);
      expect(report.conflicts.length, 2);
      expect(report.conflictsByTableId.containsKey('t1'), isTrue);
      expect(report.conflictsByTableId.containsKey('t2'), isTrue);
      expect(report.conflictsByTableId.containsKey('t3'), isFalse);
      expect(report.conflictsByTableId.containsKey('t4'), isFalse);

      // No single free table fits 12 guests (t3=6, t4=8), so combinedSuggestion merges t4 + t3 (14 seats)
      expect(report.freeTableSuggestions.map((s) => s.tableIds.first).toSet(),
          {'t3', 't4'});
      expect(report.combinedSuggestion, isNotNull);
      expect(report.combinedSuggestion!.totalSeats, 14);
      expect(report.combinedSuggestion!.tableIds.toSet(), {'t3', 't4'});

      // Editing draftBulkOrder itself excludes its own ID cleanly
      final editReport = BulkOrderService.evaluateTableConflicts(
        branchTables: tables,
        reservations: [existingReservation],
        bulkOrders: [draftBulkOrder],
        selectedTableIds: const ['t2'],
        eventDate: TimeUtils.restaurantDateTime(2026, 12, 22, 19, 30),
        eventDurationMinutes: 120,
        partySize: 8,
        excludeOrderId: 'bo_draft_other',
        now: TimeUtils.restaurantDateTime(2026, 12, 22, 12, 0),
      );
      expect(editReport.hasConflict, isFalse);
    });

    test('Catering/delivery booking preserves dispatch time and skips dining table locks', () {
      final eventDate = TimeUtils.restaurantDateTime(2026, 12, 23, 18, 0);
      final dispatch = TimeUtils.restaurantDateTime(2026, 12, 23, 17, 15);
      final order = BulkOrder(
        id: 'bo_cat_1',
        branchId: 'b1',
        eventName: 'Office Iftar',
        customerName: 'Zainab',
        partySize: 30,
        eventDate: eventDate,
        fulfillmentType: BulkOrderFulfillmentType.cateringDelivery,
        deliveryAddress: 'West Bay Tower 4, Floor 12',
        deliveryPhone: '+97455001122',
        dispatchTime: dispatch,
        driverNotes: 'Use service elevator',
        status: BulkOrderStatus.confirmed,
        lineItems: const [],
        ingredientReservations: const [],
        totalAmount: 1800,
        createdBy: 'cashier',
        createdAt: eventDate,
      );

      final map = order.toMap();
      final restored = BulkOrder.fromMap(map, 'bo_cat_1');
      expect(restored.fulfillmentType, BulkOrderFulfillmentType.cateringDelivery);
      expect(restored.deliveryAddress, 'West Bay Tower 4, Floor 12');
      expect(restored.deliveryPhone, '+97455001122');
      expect(restored.driverNotes, 'Use service elevator');
      expect(restored.dispatchTime?.hour, 17);
      expect(restored.dispatchTime?.minute, 15);
      expect(restored.effectiveTableIds, isEmpty);
    });

    test('ReservationService.buildReleasedTableUpdates frees single and combined bulk order tables cleanly', () {
      const del = '__DELETE__';
      const ts = '__TS__';
      final tables = <String, dynamic>{
        't1': {
          'name': 'T1',
          'status': 'reserved',
          'reservationId': 'bo_cancel_1',
          'reservationCustomer': 'Sara',
          'reservationTime': 'ts1',
        },
        't2': {
          'name': 'T2',
          'status': 'reserved',
          'reservationId': 'bo_cancel_1',
          'reservationCustomer': 'Sara',
          'reservationTime': 'ts1',
        },
        't3': {
          'name': 'T3',
          'status': 'occupied',
          'occupiedSource': 'reservation',
          'occupiedReservationId': 'bo_cancel_1',
        },
        't4': {
          'name': 'T4',
          'status': 'reserved',
          'currentOrderId': 'ord_active',
          'reservationId': 'bo_cancel_1',
          'reservationCustomer': 'Sara',
        },
        't5': {
          'name': 'T5',
          'status': 'reserved',
          'reservationId': 'other_res',
          'reservationCustomer': 'Omar',
        },
      };

      final cancelUpdates = ReservationService.buildReleasedTableUpdates(
        tableRoot: 'Tables',
        tables: tables,
        reservationId: 'bo_cancel_1',
        releaseSeatedReservation: true,
        seatedReleaseStatus: 'available',
        deleteValue: del,
        timestampValue: ts,
      );

      expect(cancelUpdates['Tables.t1.status'], 'available');
      expect(cancelUpdates['Tables.t1.reservationId'], del);
      expect(cancelUpdates['Tables.t2.status'], 'available');
      expect(cancelUpdates['Tables.t2.reservationId'], del);
      expect(cancelUpdates['Tables.t3.status'], 'available');
      expect(cancelUpdates['Tables.t3.occupiedReservationId'], del);
      expect(cancelUpdates['Tables.t3.occupiedSource'], del);
      // t4 has an active POS order, so it stays occupied while releasing reservation fields
      expect(cancelUpdates['Tables.t4.status'], 'occupied');
      expect(cancelUpdates['Tables.t4.reservationId'], del);
      // t5 belongs to another reservation and must remain untouched
      expect(cancelUpdates.containsKey('Tables.t5.status'), isFalse);

      // Editing combined tables from ['t1', 't2'] to ['t1'] only frees 't2'
      final editUpdates = ReservationService.buildReleasedTableUpdates(
        tableRoot: 'Tables',
        tables: tables,
        reservationId: 'bo_cancel_1',
        keepTableIds: const {'t1', 't3', 't4'},
        deleteValue: del,
      );
      expect(editUpdates.containsKey('Tables.t1.status'), isFalse);
      expect(editUpdates['Tables.t2.status'], 'available');
      expect(editUpdates['Tables.t2.reservationId'], del);
    });

    test('BulkOrderService.hasV2FulfillmentPlan identifies draft vs migrated V2 orders', () {
      expect(
        BulkOrderService.hasV2FulfillmentPlan({
          'status': 'draft',
          'fulfillmentV2': {
            'lines': [
              {'menuItemId': 'm1', 'qty': 2}
            ],
          },
        }),
        isFalse,
      );
      expect(
        BulkOrderService.hasV2FulfillmentPlan({'status': 'confirmed'}),
        isFalse,
      );
      expect(
        BulkOrderService.hasV2FulfillmentPlan({
          'status': 'confirmed',
          'fulfillmentV2': {'lines': []},
        }),
        isFalse,
      );
      expect(
        BulkOrderService.hasV2FulfillmentPlan({
          'status': 'confirmed',
          'fulfillmentV2': {
            'lines': [
              {'menuItemId': 'm1', 'qty': 2}
            ],
          },
        }),
        isTrue,
      );
    });
  });
}
