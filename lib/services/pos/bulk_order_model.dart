// lib/services/pos/bulk_order_model.dart
// Industry-grade data model for the Bulk / Event Ordering System
// Bulk orders allow staff to pre-book menu items for future events (birthdays,
// banquets, corporate) and automatically lock the required ingredient stock.

import 'package:cloud_firestore/cloud_firestore.dart';
import '../../Widgets/TimeUtils.dart';

// ─── Status ───────────────────────────────────────────────────────────────────

enum BulkOrderStatus { draft, confirmed, fulfilled, cancelled }

extension BulkOrderStatusX on BulkOrderStatus {
  String get firestoreValue {
    switch (this) {
      case BulkOrderStatus.draft:
        return 'draft';
      case BulkOrderStatus.confirmed:
        return 'confirmed';
      case BulkOrderStatus.fulfilled:
        return 'fulfilled';
      case BulkOrderStatus.cancelled:
        return 'cancelled';
    }
  }

  String get displayLabel {
    switch (this) {
      case BulkOrderStatus.draft:
        return 'Draft';
      case BulkOrderStatus.confirmed:
        return 'Confirmed';
      case BulkOrderStatus.fulfilled:
        return 'Fulfilled';
      case BulkOrderStatus.cancelled:
        return 'Cancelled';
    }
  }

  static BulkOrderStatus fromString(String? value) {
    switch ((value ?? '').toLowerCase()) {
      case 'confirmed':
        return BulkOrderStatus.confirmed;
      case 'fulfilled':
        return BulkOrderStatus.fulfilled;
      case 'cancelled':
        return BulkOrderStatus.cancelled;
      default:
        return BulkOrderStatus.draft;
    }
  }
}

// ─── Fulfillment Type ────────────────────────────────────────────────────────

enum BulkOrderFulfillmentType {
  dineInEvent,
  pickup,
  cateringDelivery,
}

extension BulkOrderFulfillmentTypeX on BulkOrderFulfillmentType {
  String get firestoreValue {
    switch (this) {
      case BulkOrderFulfillmentType.dineInEvent:
        return 'dine_in_event';
      case BulkOrderFulfillmentType.pickup:
        return 'pickup';
      case BulkOrderFulfillmentType.cateringDelivery:
        return 'catering_delivery';
    }
  }

  String get displayLabel {
    switch (this) {
      case BulkOrderFulfillmentType.dineInEvent:
        return 'Dine-In Event';
      case BulkOrderFulfillmentType.pickup:
        return 'Self-Pickup';
      case BulkOrderFulfillmentType.cateringDelivery:
        return 'Catering / Delivery';
    }
  }

  String get displayName => displayLabel;

  static BulkOrderFulfillmentType fromString(String? value) => fromValue(value);

  static BulkOrderFulfillmentType fromValue(String? value) {
    final normalized = (value ?? '').toLowerCase().replaceAll('_', '').replaceAll('-', '').replaceAll(' ', '');
    switch (normalized) {
      case 'pickup':
      case 'selfpickup':
        return BulkOrderFulfillmentType.pickup;
      case 'cateringdelivery':
      case 'delivery':
      case 'catering':
        return BulkOrderFulfillmentType.cateringDelivery;
      default:
        return BulkOrderFulfillmentType.dineInEvent;
    }
  }
}

// ─── Kitchen Prep Status ──────────────────────────────────────────────────────

enum BulkOrderPrepStatus {
  scheduled,
  prepInProgress,
  readyForEvent,
  dispatched,
}

extension BulkOrderPrepStatusX on BulkOrderPrepStatus {
  String get firestoreValue {
    switch (this) {
      case BulkOrderPrepStatus.scheduled:
        return 'scheduled';
      case BulkOrderPrepStatus.prepInProgress:
        return 'prep_in_progress';
      case BulkOrderPrepStatus.readyForEvent:
        return 'ready_for_event';
      case BulkOrderPrepStatus.dispatched:
        return 'dispatched';
    }
  }

  String get displayLabel {
    switch (this) {
      case BulkOrderPrepStatus.scheduled:
        return 'Scheduled';
      case BulkOrderPrepStatus.prepInProgress:
        return 'Prep In Progress';
      case BulkOrderPrepStatus.readyForEvent:
        return 'Ready for Event';
      case BulkOrderPrepStatus.dispatched:
        return 'Dispatched';
    }
  }

  String get displayName => displayLabel;

  static BulkOrderPrepStatus fromString(String? value) => fromValue(value);

  static BulkOrderPrepStatus fromValue(String? value) {
    final normalized = (value ?? '').toLowerCase().replaceAll('_', '').replaceAll('-', '').replaceAll(' ', '');
    switch (normalized) {
      case 'prepinprogress':
      case 'inprep':
        return BulkOrderPrepStatus.prepInProgress;
      case 'readyforevent':
      case 'ready':
        return BulkOrderPrepStatus.readyForEvent;
      case 'dispatched':
        return BulkOrderPrepStatus.dispatched;
      default:
        return BulkOrderPrepStatus.scheduled;
    }
  }
}

// ─── Cancellation & Refund Calculation ────────────────────────────────────────

class BulkOrderRefundCalculation {
  final double advanceDeposit;
  final double cancellationFeePercentage;
  final double cancellationFeeAmount;
  final double refundableAmount;
  final String policyExplanation;

  const BulkOrderRefundCalculation({
    required this.advanceDeposit,
    required this.cancellationFeePercentage,
    required this.cancellationFeeAmount,
    required this.refundableAmount,
    required this.policyExplanation,
  });

  double get feePercentage => cancellationFeePercentage;
  String get policyTier => policyExplanation;
}

// ─── Line Item ─────────────────────────────────────────────────────────────────

class BulkOrderLineItem {
  /// Stable V2 fulfillment key. It survives quantity edits and lets transfers
  /// target an exact event line instead of a free-text dish/order reference.
  final String? lineId;
  final String menuItemId;
  final String menuItemName;
  final String categoryName;
  final String? recipeId;
  final int quantity;
  final double unitPrice;
  final String? notes;

  const BulkOrderLineItem({
    this.lineId,
    required this.menuItemId,
    required this.menuItemName,
    this.categoryName = '',
    this.recipeId,
    required this.quantity,
    required this.unitPrice,
    this.notes,
  });

  BulkOrderLineItem copyWith({
    String? lineId,
    String? menuItemId,
    String? menuItemName,
    String? categoryName,
    String? recipeId,
    int? quantity,
    double? unitPrice,
    String? notes,
  }) =>
      BulkOrderLineItem(
        lineId: lineId ?? this.lineId,
        menuItemId: menuItemId ?? this.menuItemId,
        menuItemName: menuItemName ?? this.menuItemName,
        categoryName: categoryName ?? this.categoryName,
        recipeId: recipeId ?? this.recipeId,
        quantity: quantity ?? this.quantity,
        unitPrice: unitPrice ?? this.unitPrice,
        notes: notes ?? this.notes,
      );

  double get subtotal => quantity * unitPrice;

  Map<String, dynamic> toMap() => {
        if (lineId != null && lineId!.trim().isNotEmpty) 'lineId': lineId,
        'menuItemId': menuItemId,
        'menuItemName': menuItemName,
        'categoryName': categoryName,
        if (recipeId != null && recipeId!.isNotEmpty) 'recipeId': recipeId,
        'quantity': quantity,
        'unitPrice': unitPrice,
        if (notes != null && notes!.isNotEmpty) 'notes': notes,
      };

  factory BulkOrderLineItem.fromMap(Map<String, dynamic> m) {
    final rawLineId = m['lineId']?.toString().trim();
    final menuItemId = m['menuItemId']?.toString() ?? '';
    final fallbackLineId =
        menuItemId.isNotEmpty ? 'line_$menuItemId' : 'line_item';
    return BulkOrderLineItem(
      lineId: (rawLineId != null && rawLineId.isNotEmpty)
          ? rawLineId
          : fallbackLineId,
      menuItemId: menuItemId,
      menuItemName: m['menuItemName']?.toString() ?? '',
      categoryName: m['categoryName']?.toString() ?? '',
      recipeId: m['recipeId']?.toString(),
      quantity: _safeInt(m['quantity'], fallback: 1).clamp(1, 99999),
      unitPrice: _safeDouble(m['unitPrice']),
      notes: m['notes']?.toString(),
    );
  }
}

// ─── Ingredient Reservation ────────────────────────────────────────────────────

class BulkIngredientReservation {
  final String ingredientId;
  final String ingredientName;
  final double totalQty; // in the ingredient's own unit
  final String unit;
  final bool isPerishable; // whether this ingredient is perishable
  final bool
      isDeferred; // deferred = not locked in branch yet (perishable + far event)
  final DateTime? procureByDate; // when to buy perishable ingredient
  final int? shelfLifeDays; // shelf life from ingredient record

  const BulkIngredientReservation({
    required this.ingredientId,
    required this.ingredientName,
    required this.totalQty,
    required this.unit,
    this.isPerishable = false,
    this.isDeferred = false,
    this.procureByDate,
    this.shelfLifeDays,
  });

  Map<String, dynamic> toMap() => {
        'ingredientId': ingredientId,
        'ingredientName': ingredientName,
        'totalQty': totalQty,
        'unit': unit,
        'isPerishable': isPerishable,
        'isDeferred': isDeferred,
        if (procureByDate != null)
          'procureByDate': Timestamp.fromDate(procureByDate!),
        if (shelfLifeDays != null) 'shelfLifeDays': shelfLifeDays,
      };

  factory BulkIngredientReservation.fromMap(Map<String, dynamic> m) =>
      BulkIngredientReservation(
        ingredientId: m['ingredientId']?.toString() ?? '',
        ingredientName: m['ingredientName']?.toString() ?? '',
        totalQty: _safeDouble(m['totalQty']),
        unit: m['unit']?.toString() ?? '',
        isPerishable: _safeBool(m['isPerishable']),
        isDeferred: _safeBool(m['isDeferred']),
        procureByDate: _safeDate(m['procureByDate']),
        shelfLifeDays: _safeNullableInt(m['shelfLifeDays']),
      );

  /// Whether procurement is due now or overdue.
  bool get isProcurementDue {
    if (!isDeferred || procureByDate == null) return false;
    return TimeUtils.nowQatar().isAfter(
      procureByDate!.subtract(const Duration(days: 1)),
    );
  }

  /// Human-readable procurement schedule label.
  String get procurementLabel {
    if (!isDeferred || procureByDate == null) return 'Reserved';
    final daysUntil = procureByDate!
        .difference(DateTime(TimeUtils.nowQatar().year,
            TimeUtils.nowQatar().month, TimeUtils.nowQatar().day))
        .inDays;
    if (daysUntil <= 0) return 'Procure NOW';
    if (daysUntil == 1) return 'Procure tomorrow';
    return 'Procure in $daysUntil days';
  }
}

// ─── Procurement Schedule Item ─────────────────────────────────────────────────

/// Tracks deferred perishable procurement tasks for a bulk order.
class BulkProcurementItem {
  final String ingredientId;
  final String ingredientName;
  final double totalQty;
  final String unit;
  final DateTime procureByDate;
  final int shelfLifeDays;
  final bool isProcured; // staff marks this done
  final DateTime? procuredAt; // when staff marked it procured
  final String? procuredBy; // who procured it

  const BulkProcurementItem({
    required this.ingredientId,
    required this.ingredientName,
    required this.totalQty,
    required this.unit,
    required this.procureByDate,
    required this.shelfLifeDays,
    this.isProcured = false,
    this.procuredAt,
    this.procuredBy,
  });

  Map<String, dynamic> toMap() => {
        'ingredientId': ingredientId,
        'ingredientName': ingredientName,
        'totalQty': totalQty,
        'unit': unit,
        'procureByDate': Timestamp.fromDate(procureByDate),
        'shelfLifeDays': shelfLifeDays,
        'isProcured': isProcured,
        if (procuredAt != null) 'procuredAt': Timestamp.fromDate(procuredAt!),
        if (procuredBy != null) 'procuredBy': procuredBy,
      };

  factory BulkProcurementItem.fromMap(Map<String, dynamic> m) =>
      BulkProcurementItem(
        ingredientId: m['ingredientId']?.toString() ?? '',
        ingredientName: m['ingredientName']?.toString() ?? '',
        totalQty: _safeDouble(m['totalQty']),
        unit: m['unit']?.toString() ?? '',
        procureByDate: _safeDate(m['procureByDate']) ?? TimeUtils.nowQatar(),
        shelfLifeDays: _safeInt(m['shelfLifeDays']),
        isProcured: _safeBool(m['isProcured']),
        procuredAt: _safeDate(m['procuredAt']),
        procuredBy: m['procuredBy']?.toString(),
      );

  /// Whether this procurement is overdue.
  bool get isOverdue =>
      !isProcured && TimeUtils.nowQatar().isAfter(procureByDate);

  /// Whether this procurement is due within 1 day.
  bool get isDueSoon =>
      !isProcured &&
      procureByDate
              .difference(DateTime(TimeUtils.nowQatar().year,
                  TimeUtils.nowQatar().month, TimeUtils.nowQatar().day))
              .inDays <=
          1;
}

// ─── Bulk Order ────────────────────────────────────────────────────────────────

class BulkOrder {
  final String id;
  final String branchId;
  final String eventName;
  final String customerName;
  final String? customerPhone;
  final int partySize;
  final DateTime eventDate;
  final String? tableId;
  final String? tableName;
  final List<String> tableIds;
  final List<String> tableNames;
  final BulkOrderFulfillmentType fulfillmentType;
  final String? deliveryAddress;
  final String? deliveryPhone;
  final DateTime? dispatchTime;
  final String? driverNotes;
  final String? notes;
  final BulkOrderStatus status;
  final List<BulkOrderLineItem> lineItems;
  final List<BulkIngredientReservation> ingredientReservations;
  final List<BulkProcurementItem> procurementSchedule;
  final double totalAmount;
  final double subtotalAmount;
  final double taxAmount;
  final double serviceFeeAmount;
  final double discountAmount;
  final double advanceDeposit;
  final String? depositPaymentMethod;
  final String? depositRegisterSessionId;
  final String? depositReceiptNumber;
  final String createdBy;
  final DateTime createdAt;
  final DateTime? confirmedAt;
  final DateTime? cancelledAt;
  final DateTime? fulfilledAt;
  final String? fulfilledOrderId;
  final String? confirmationStatus;
  final String? confirmationError;
  final List<Map<String, dynamic>> paymentHistory;
  final String? cancellationReason;
  final String? cancelledBy;
  final String? cancellationSource;
  final bool refundRequired;
  final String? refundStatus;
  final double cancellationFeeAmount;
  final double refundedAmount;
  final String? refundMethod;
  final DateTime? refundProcessedAt;
  final String? refundProcessedBy;
  final String? refundTxId;
  final Map<String, double> transferredPortions;
  final List<String> receivedTransferIds;
  final String? cancellationDisposition;
  final String? cancellationDispositionBy;
  final DateTime? cancellationDispositionAt;
  final int prepLeadTimeHours;
  final BulkOrderPrepStatus kitchenPrepStatus;
  final int eventDurationMinutes;
  final int setupBufferMinutes;

  const BulkOrder({
    required this.id,
    required this.branchId,
    required this.eventName,
    required this.customerName,
    this.customerPhone,
    required this.partySize,
    required this.eventDate,
    this.tableId,
    this.tableName,
    this.tableIds = const [],
    this.tableNames = const [],
    this.fulfillmentType = BulkOrderFulfillmentType.dineInEvent,
    this.deliveryAddress,
    this.deliveryPhone,
    this.dispatchTime,
    this.driverNotes,
    this.notes,
    required this.status,
    required this.lineItems,
    required this.ingredientReservations,
    this.procurementSchedule = const [],
    required this.totalAmount,
    this.subtotalAmount = 0.0,
    this.taxAmount = 0.0,
    this.serviceFeeAmount = 0.0,
    this.discountAmount = 0.0,
    this.advanceDeposit = 0.0,
    this.depositPaymentMethod,
    this.depositRegisterSessionId,
    this.depositReceiptNumber,
    required this.createdBy,
    required this.createdAt,
    this.confirmedAt,
    this.cancelledAt,
    this.fulfilledAt,
    this.fulfilledOrderId,
    this.confirmationStatus,
    this.confirmationError,
    this.paymentHistory = const [],
    this.cancellationReason,
    this.cancelledBy,
    this.cancellationSource,
    this.refundRequired = false,
    this.refundStatus,
    this.cancellationFeeAmount = 0.0,
    this.refundedAmount = 0.0,
    this.refundMethod,
    this.refundProcessedAt,
    this.refundProcessedBy,
    this.refundTxId,
    this.transferredPortions = const {},
    this.receivedTransferIds = const [],
    this.cancellationDisposition,
    this.cancellationDispositionBy,
    this.cancellationDispositionAt,
    this.prepLeadTimeHours = 4,
    this.kitchenPrepStatus = BulkOrderPrepStatus.scheduled,
    this.eventDurationMinutes = 180,
    this.setupBufferMinutes = 0,
  });

  /// Event start timestamp normalized into the branch's restaurant timezone.
  DateTime get restaurantEventDate => TimeUtils.getRestaurantTime(eventDate);

  /// Event end timestamp in the branch's restaurant timezone.
  DateTime get eventEndDate => restaurantEventDate
      .add(Duration(minutes: eventDurationMinutes.clamp(15, 720)));

  /// Effective start of the table block including any pre-event setup buffer.
  DateTime get effectiveBlockStartDate => restaurantEventDate
      .subtract(Duration(minutes: setupBufferMinutes.clamp(0, 360)));

  /// Total blocked minutes for table reservation & overlap checks.
  int get effectiveBlockDurationMinutes =>
      (setupBufferMinutes.clamp(0, 360) + eventDurationMinutes.clamp(15, 720))
          .clamp(15, 1440);

  List<String> get effectiveTableIds {
    if (tableIds.isNotEmpty) return tableIds;
    if (tableId != null && tableId!.trim().isNotEmpty) return [tableId!.trim()];
    return const [];
  }

  List<String> get effectiveTableNames {
    if (tableNames.isNotEmpty) return tableNames;
    if (tableName != null && tableName!.trim().isNotEmpty) return [tableName!.trim()];
    return const [];
  }

  bool get isMultiTable => effectiveTableIds.length > 1;

  String get tableDisplayLabel {
    if (effectiveTableNames.isNotEmpty) {
      if (effectiveTableNames.length > 1) {
        return '${effectiveTableNames.join(' + ')} (${effectiveTableNames.length} tables)';
      }
      return effectiveTableNames.first;
    }
    if (tableName != null && tableName!.trim().isNotEmpty) return tableName!;
    return 'Unassigned';
  }

  double getTransferredPortions(String menuItemId) =>
      transferredPortions[menuItemId] ?? 0.0;
  bool get hasTransferredPortions =>
      transferredPortions.values.any((q) => q > 0);
  bool get needsCancellationDisposition =>
      isCancelled &&
      hasTransferredPortions &&
      (cancellationDisposition == null || cancellationDisposition!.isEmpty);

  bool get isDraft => status == BulkOrderStatus.draft;
  bool get isConfirmed => status == BulkOrderStatus.confirmed;
  bool get isFulfilled => status == BulkOrderStatus.fulfilled;
  bool get isCancelled => status == BulkOrderStatus.cancelled;
  bool get isConfirmationFailed => confirmationStatus == 'failed';
  bool get needsManagerReview {
    if (!isConfirmed) return false;
    final now = TimeUtils.nowQatar();
    final today = DateTime(now.year, now.month, now.day);
    final localEvent = restaurantEventDate;
    final eventDay = DateTime(localEvent.year, localEvent.month, localEvent.day);
    return eventDay.isBefore(today);
  }

  bool isPrepDue([DateTime? now]) {
    if (!isConfirmed) return false;
    final currentTime = now ?? TimeUtils.nowQatar();
    final prepStartTime = restaurantEventDate
        .subtract(Duration(hours: prepLeadTimeHours.clamp(1, 168)));
    return currentTime.isAfter(prepStartTime);
  }

  BulkOrderRefundCalculation calculateCancellationRefund({
    DateTime? cancelTime,
    DateTime? referenceTime,
    double defaultFeePercent = 0.20,
  }) {
    if (advanceDeposit <= 0) {
      return const BulkOrderRefundCalculation(
        advanceDeposit: 0.0,
        cancellationFeePercentage: 0.0,
        cancellationFeeAmount: 0.0,
        refundableAmount: 0.0,
        policyExplanation: 'No advance deposit was collected.',
      );
    }

    final now = referenceTime ?? cancelTime ?? TimeUtils.nowQatar();
    final eventInQatar = restaurantEventDate;
    final minutesUntilEvent = eventInQatar.difference(now).inMinutes;

    double feePct;
    String policy;

    if (minutesUntilEvent > 48 * 60) {
      feePct = 0.0; // Free cancellation > 48h
      policy = 'Full Refund (>48h notice)';
    } else if (minutesUntilEvent >= 24 * 60) {
      feePct = defaultFeePercent; // Standard partial fee 24-48h
      policy = 'Partial Refund with 20% Prep/Reservation Fee (24h-48h notice)';
    } else if (minutesUntilEvent > 0) {
      feePct = 0.50; // Same-day / < 24h cancellation
      policy = 'Late Cancellation with 50% Retained Deposit (<24h notice)';
    } else {
      feePct = 1.0; // Post-event or no-show
      policy = '100% Forfeited Deposit (Post-Event / No-Show)';
    }

    final feeAmount = double.parse((advanceDeposit * feePct).toStringAsFixed(2));
    final refundable = double.parse((advanceDeposit - feeAmount).clamp(0.0, double.infinity).toStringAsFixed(2));

    return BulkOrderRefundCalculation(
      advanceDeposit: advanceDeposit,
      cancellationFeePercentage: feePct,
      cancellationFeeAmount: feeAmount,
      refundableAmount: refundable,
      policyExplanation: policy,
    );
  }

  bool get hasIngredientReservations => ingredientReservations.isNotEmpty;
  bool get hasProcurementSchedule => procurementSchedule.isNotEmpty;
  bool get hasOverdueProcurement => procurementSchedule.any((p) => p.isOverdue);
  bool get hasDueSoonProcurement => procurementSchedule.any((p) => p.isDueSoon);
  int get pendingProcurementCount =>
      procurementSchedule.where((p) => !p.isProcured).length;

  List<BulkIngredientReservation> get immediateReservations =>
      ingredientReservations.where((r) => !r.isDeferred).toList();

  List<BulkIngredientReservation> get deferredReservations =>
      ingredientReservations.where((r) => r.isDeferred).toList();

  double get effectiveSubtotal {
    if (subtotalAmount > 0) return subtotalAmount;
    return lineItems.fold<double>(0.0, (acc, item) => acc + item.subtotal);
  }

  double get calculatedTotal {
    final sub = effectiveSubtotal;
    return double.parse((sub + taxAmount + serviceFeeAmount - discountAmount)
        .clamp(0.0, double.infinity)
        .toStringAsFixed(2));
  }

  double get paidAmount {
    final historyTotal = paymentHistory.fold<double>(
      0,
      (runningTotal, payment) =>
          runningTotal +
          _safeDouble(
            payment['appliedAmount'] ?? payment['amount'] ?? payment['total'],
          ),
    );
    return historyTotal > advanceDeposit ? historyTotal : advanceDeposit;
  }

  double get remainingBalance {
    final effectiveTotal = totalAmount > 0 ? totalAmount : calculatedTotal;
    final balance = effectiveTotal - paidAmount;
    return balance <= 0 ? 0 : double.parse(balance.toStringAsFixed(2));
  }

  BulkOrder copyWith({
    String? id,
    String? branchId,
    String? eventName,
    String? customerName,
    String? customerPhone,
    int? partySize,
    DateTime? eventDate,
    String? tableId,
    String? tableName,
    List<String>? tableIds,
    List<String>? tableNames,
    BulkOrderFulfillmentType? fulfillmentType,
    String? deliveryAddress,
    String? deliveryPhone,
    DateTime? dispatchTime,
    String? driverNotes,
    String? notes,
    BulkOrderStatus? status,
    List<BulkOrderLineItem>? lineItems,
    List<BulkIngredientReservation>? ingredientReservations,
    List<BulkProcurementItem>? procurementSchedule,
    double? totalAmount,
    double? subtotalAmount,
    double? taxAmount,
    double? serviceFeeAmount,
    double? discountAmount,
    double? advanceDeposit,
    String? depositPaymentMethod,
    String? depositRegisterSessionId,
    String? depositReceiptNumber,
    String? createdBy,
    DateTime? createdAt,
    DateTime? confirmedAt,
    DateTime? cancelledAt,
    DateTime? fulfilledAt,
    String? fulfilledOrderId,
    String? confirmationStatus,
    String? confirmationError,
    List<Map<String, dynamic>>? paymentHistory,
    String? cancellationReason,
    String? cancelledBy,
    String? cancellationSource,
    bool? refundRequired,
    String? refundStatus,
    double? cancellationFeeAmount,
    double? refundedAmount,
    String? refundMethod,
    DateTime? refundProcessedAt,
    String? refundProcessedBy,
    String? refundTxId,
    Map<String, double>? transferredPortions,
    List<String>? receivedTransferIds,
    String? cancellationDisposition,
    String? cancellationDispositionBy,
    DateTime? cancellationDispositionAt,
    int? prepLeadTimeHours,
    BulkOrderPrepStatus? kitchenPrepStatus,
    int? eventDurationMinutes,
    int? setupBufferMinutes,
  }) {
    return BulkOrder(
      id: id ?? this.id,
      branchId: branchId ?? this.branchId,
      eventName: eventName ?? this.eventName,
      customerName: customerName ?? this.customerName,
      customerPhone: customerPhone ?? this.customerPhone,
      partySize: partySize ?? this.partySize,
      eventDate: eventDate ?? this.eventDate,
      tableId: tableId ?? this.tableId,
      tableName: tableName ?? this.tableName,
      tableIds: tableIds ?? this.tableIds,
      tableNames: tableNames ?? this.tableNames,
      fulfillmentType: fulfillmentType ?? this.fulfillmentType,
      deliveryAddress: deliveryAddress ?? this.deliveryAddress,
      deliveryPhone: deliveryPhone ?? this.deliveryPhone,
      dispatchTime: dispatchTime ?? this.dispatchTime,
      driverNotes: driverNotes ?? this.driverNotes,
      notes: notes ?? this.notes,
      status: status ?? this.status,
      lineItems: lineItems ?? this.lineItems,
      ingredientReservations:
          ingredientReservations ?? this.ingredientReservations,
      procurementSchedule: procurementSchedule ?? this.procurementSchedule,
      totalAmount: totalAmount ?? this.totalAmount,
      subtotalAmount: subtotalAmount ?? this.subtotalAmount,
      taxAmount: taxAmount ?? this.taxAmount,
      serviceFeeAmount: serviceFeeAmount ?? this.serviceFeeAmount,
      discountAmount: discountAmount ?? this.discountAmount,
      advanceDeposit: advanceDeposit ?? this.advanceDeposit,
      depositPaymentMethod: depositPaymentMethod ?? this.depositPaymentMethod,
      depositRegisterSessionId:
          depositRegisterSessionId ?? this.depositRegisterSessionId,
      depositReceiptNumber: depositReceiptNumber ?? this.depositReceiptNumber,
      createdBy: createdBy ?? this.createdBy,
      createdAt: createdAt ?? this.createdAt,
      confirmedAt: confirmedAt ?? this.confirmedAt,
      cancelledAt: cancelledAt ?? this.cancelledAt,
      fulfilledAt: fulfilledAt ?? this.fulfilledAt,
      fulfilledOrderId: fulfilledOrderId ?? this.fulfilledOrderId,
      confirmationStatus: confirmationStatus ?? this.confirmationStatus,
      confirmationError: confirmationError ?? this.confirmationError,
      paymentHistory: paymentHistory ?? this.paymentHistory,
      cancellationReason: cancellationReason ?? this.cancellationReason,
      cancelledBy: cancelledBy ?? this.cancelledBy,
      cancellationSource: cancellationSource ?? this.cancellationSource,
      refundRequired: refundRequired ?? this.refundRequired,
      refundStatus: refundStatus ?? this.refundStatus,
      cancellationFeeAmount: cancellationFeeAmount ?? this.cancellationFeeAmount,
      refundedAmount: refundedAmount ?? this.refundedAmount,
      refundMethod: refundMethod ?? this.refundMethod,
      refundProcessedAt: refundProcessedAt ?? this.refundProcessedAt,
      refundProcessedBy: refundProcessedBy ?? this.refundProcessedBy,
      refundTxId: refundTxId ?? this.refundTxId,
      transferredPortions: transferredPortions ?? this.transferredPortions,
      receivedTransferIds: receivedTransferIds ?? this.receivedTransferIds,
      cancellationDisposition:
          cancellationDisposition ?? this.cancellationDisposition,
      cancellationDispositionBy:
          cancellationDispositionBy ?? this.cancellationDispositionBy,
      cancellationDispositionAt:
          cancellationDispositionAt ?? this.cancellationDispositionAt,
      prepLeadTimeHours: prepLeadTimeHours ?? this.prepLeadTimeHours,
      kitchenPrepStatus: kitchenPrepStatus ?? this.kitchenPrepStatus,
      eventDurationMinutes: eventDurationMinutes ?? this.eventDurationMinutes,
      setupBufferMinutes: setupBufferMinutes ?? this.setupBufferMinutes,
    );
  }

  static DateTime _parseTs(dynamic v) {
    return _safeDate(v) ?? TimeUtils.nowQatar();
  }

  factory BulkOrder.fromFirestore(DocumentSnapshot doc) {
    final raw = doc.data();
    final m = raw is Map<String, dynamic>
        ? raw
        : raw is Map
            ? Map<String, dynamic>.from(raw)
            : <String, dynamic>{};
    return BulkOrder.fromMap(
      m,
      doc.id,
      doc.reference.parent.parent?.id,
    );
  }

  factory BulkOrder.fromMap(
    Map<String, dynamic> m, [
    String id = '',
    String? parentBranchId,
  ]) {
    final rawItems = m['lineItems'] ?? m['items'];
    final lineItems = rawItems is List
        ? rawItems
            .whereType<Map>()
            .map((e) => BulkOrderLineItem.fromMap(Map<String, dynamic>.from(e)))
            .toList()
        : <BulkOrderLineItem>[];

    final rawRes = m['ingredientReservations'];
    final reservations = rawRes is List
        ? rawRes
            .map((e) => BulkIngredientReservation.fromMap(
                e is Map ? Map<String, dynamic>.from(e) : <String, dynamic>{}))
            .toList()
        : <BulkIngredientReservation>[];

    final rawProc = m['procurementSchedule'];
    final procurement = rawProc is List
        ? rawProc
            .map((e) => BulkProcurementItem.fromMap(
                e is Map ? Map<String, dynamic>.from(e) : <String, dynamic>{}))
            .toList()
        : <BulkProcurementItem>[];
    final rawPayments = m['paymentHistory'];
    final payments = rawPayments is List
        ? rawPayments
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(growable: false)
        : <Map<String, dynamic>>[];

    final rawTableIds = m['tableIds'];
    final parsedTableIds = rawTableIds is List
        ? rawTableIds
            .map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty)
            .toList()
        : <String>[];

    final rawTableNames = m['tableNames'];
    final parsedTableNames = rawTableNames is List
        ? rawTableNames
            .map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty)
            .toList()
        : <String>[];

    final effectiveId = id.isNotEmpty ? id : (m['id']?.toString() ?? '');

    return BulkOrder(
      id: effectiveId,
      branchId: (() {
        if (m['branchIds'] is List && (m['branchIds'] as List).isNotEmpty) {
          final bId = (m['branchIds'] as List).first.toString().trim();
          if (bId.isNotEmpty) return bId;
        }
        if (m['branchId'] != null) {
          final bId = m['branchId'].toString().trim();
          if (bId.isNotEmpty) return bId;
        }
        if (parentBranchId != null && parentBranchId.trim().isNotEmpty) {
          return parentBranchId.trim();
        }
        return '';
      })(),
      eventName: m['eventName']?.toString() ?? 'Event',
      customerName: m['customerName']?.toString() ?? 'Guest',
      customerPhone: m['customerPhone']?.toString(),
      partySize: _safeInt(m['partySize'], fallback: 1).clamp(1, 99999),
      eventDate: _parseTs(m['eventDate']),
      tableId: m['tableId']?.toString(),
      tableName: m['tableName']?.toString(),
      tableIds: parsedTableIds,
      tableNames: parsedTableNames,
      fulfillmentType:
          BulkOrderFulfillmentTypeX.fromString(m['fulfillmentType']?.toString()),
      deliveryAddress: m['deliveryAddress']?.toString(),
      deliveryPhone: m['deliveryPhone']?.toString(),
      dispatchTime: _safeDate(m['dispatchTime']),
      driverNotes: m['driverNotes']?.toString(),
      notes: m['notes']?.toString(),
      status: BulkOrderStatusX.fromString(m['status']?.toString()),
      lineItems: lineItems,
      ingredientReservations: reservations,
      procurementSchedule: procurement,
      totalAmount: _safeDouble(m['totalAmount']),
      subtotalAmount: _safeDouble(m['subtotalAmount'] ?? m['subtotal']),
      taxAmount: _safeDouble(m['taxAmount'] ?? m['tax']),
      serviceFeeAmount: _safeDouble(m['serviceFeeAmount'] ?? m['serviceFee']),
      discountAmount: _safeDouble(m['discountAmount'] ?? m['discount']),
      advanceDeposit: _safeDouble(m['advanceDeposit']),
      depositPaymentMethod: m['depositPaymentMethod']?.toString(),
      depositRegisterSessionId: m['depositRegisterSessionId']?.toString(),
      depositReceiptNumber: m['depositReceiptNumber']?.toString(),
      createdBy: m['createdBy']?.toString() ?? 'Staff',
      createdAt: _parseTs(m['createdAt']),
      confirmedAt: _safeDate(m['confirmedAt']),
      cancelledAt: _safeDate(m['cancelledAt']),
      fulfilledAt: _safeDate(m['fulfilledAt']),
      fulfilledOrderId: m['fulfilledOrderId']?.toString(),
      confirmationStatus: m['confirmationStatus']?.toString(),
      confirmationError: m['confirmationError']?.toString(),
      paymentHistory: payments,
      cancellationReason: m['cancellationReason']?.toString(),
      cancelledBy: m['cancelledBy']?.toString(),
      cancellationSource: m['cancellationSource']?.toString(),
      refundRequired: m['refundRequired'] == true,
      refundStatus: m['refundStatus']?.toString(),
      cancellationFeeAmount: _safeDouble(m['cancellationFeeAmount']),
      refundedAmount: _safeDouble(m['refundedAmount']),
      refundMethod: m['refundMethod']?.toString(),
      refundProcessedAt: _safeDate(m['refundProcessedAt']),
      refundProcessedBy: m['refundProcessedBy']?.toString(),
      refundTxId: m['refundTxId']?.toString(),
      transferredPortions: (m['transferredPortions'] as Map?)
              ?.map((k, v) => MapEntry(k.toString(), _safeDouble(v))) ??
          const {},
      receivedTransferIds: (m['receivedTransferIds'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      cancellationDisposition: m['cancellationDisposition']?.toString(),
      cancellationDispositionBy: m['cancellationDispositionBy']?.toString(),
      cancellationDispositionAt: _safeDate(m['cancellationDispositionAt']),
      prepLeadTimeHours: _safeInt(m['prepLeadTimeHours'], fallback: 4),
      kitchenPrepStatus:
          BulkOrderPrepStatusX.fromString(m['kitchenPrepStatus']?.toString()),
      eventDurationMinutes:
          _safeInt(m['eventDurationMinutes'], fallback: 180).clamp(15, 720),
      setupBufferMinutes:
          _safeInt(m['setupBufferMinutes'], fallback: 0).clamp(0, 360),
    );
  }

  Map<String, dynamic> toMap() => {
        'branchIds': branchId.isEmpty ? <String>[] : [branchId],
        'eventName': eventName,
        'customerName': customerName,
        if (customerPhone != null && customerPhone!.isNotEmpty)
          'customerPhone': customerPhone,
        'partySize': partySize,
        'eventDate': Timestamp.fromDate(eventDate),
        if (tableId != null && tableId!.isNotEmpty) 'tableId': tableId,
        if (tableName != null && tableName!.isNotEmpty) 'tableName': tableName,
        'tableIds': effectiveTableIds,
        'tableNames': effectiveTableNames,
        'fulfillmentType': fulfillmentType.firestoreValue,
        if (deliveryAddress != null && deliveryAddress!.isNotEmpty)
          'deliveryAddress': deliveryAddress,
        if (deliveryPhone != null && deliveryPhone!.isNotEmpty)
          'deliveryPhone': deliveryPhone,
        if (dispatchTime != null)
          'dispatchTime': Timestamp.fromDate(dispatchTime!),
        if (driverNotes != null && driverNotes!.isNotEmpty)
          'driverNotes': driverNotes,
        if (notes != null && notes!.isNotEmpty) 'notes': notes,
        'status': status.firestoreValue,
        'lineItems': lineItems.map((e) => e.toMap()).toList(),
        'ingredientReservations':
            ingredientReservations.map((e) => e.toMap()).toList(),
        'procurementSchedule':
            procurementSchedule.map((e) => e.toMap()).toList(),
        'totalAmount': totalAmount,
        'subtotalAmount': subtotalAmount > 0 ? subtotalAmount : effectiveSubtotal,
        'taxAmount': taxAmount,
        'serviceFeeAmount': serviceFeeAmount,
        'discountAmount': discountAmount,
        'advanceDeposit': advanceDeposit,
        if (depositPaymentMethod != null)
          'depositPaymentMethod': depositPaymentMethod,
        if (depositRegisterSessionId != null)
          'depositRegisterSessionId': depositRegisterSessionId,
        if (depositReceiptNumber != null)
          'depositReceiptNumber': depositReceiptNumber,
        'paidAmount': paidAmount,
        'balanceDue': remainingBalance,
        'paymentStatus': remainingBalance <= 0
            ? 'paid'
            : paidAmount > 0
                ? 'partial'
                : 'unpaid',
        if (confirmationStatus != null) 'confirmationStatus': confirmationStatus,
        if (confirmationError != null) 'confirmationError': confirmationError,
        if (cancellationReason != null) 'cancellationReason': cancellationReason,
        if (cancelledBy != null) 'cancelledBy': cancelledBy,
        if (cancellationSource != null) 'cancellationSource': cancellationSource,
        if (refundRequired) 'refundRequired': true,
        if (refundStatus != null) 'refundStatus': refundStatus,
        'cancellationFeeAmount': cancellationFeeAmount,
        'refundedAmount': refundedAmount,
        if (refundMethod != null) 'refundMethod': refundMethod,
        if (refundProcessedAt != null)
          'refundProcessedAt': Timestamp.fromDate(refundProcessedAt!),
        if (refundProcessedBy != null)
          'refundProcessedBy': refundProcessedBy,
        if (refundTxId != null) 'refundTxId': refundTxId,
        if (transferredPortions.isNotEmpty)
          'transferredPortions': transferredPortions,
        if (receivedTransferIds.isNotEmpty)
          'receivedTransferIds': receivedTransferIds,
        'paymentHistory':
            paymentHistory.map((e) => Map<String, dynamic>.from(e)).toList(),
        'prepLeadTimeHours': prepLeadTimeHours,
        'kitchenPrepStatus': kitchenPrepStatus.firestoreValue,
        'eventDurationMinutes': eventDurationMinutes.clamp(15, 720),
        'setupBufferMinutes': setupBufferMinutes.clamp(0, 360),
        'createdBy': createdBy,
        'createdAt': FieldValue.serverTimestamp(),
      };

  static String formatClockTime(DateTime d) {
    final h = d.hour;
    final m = d.minute.toString().padLeft(2, '0');
    final period = h < 12 ? 'AM' : 'PM';
    final dh = h == 0
        ? 12
        : h > 12
            ? h - 12
            : h;
    return '$dh:$m $period';
  }

  /// Human-readable event time window (e.g. "7:30 PM – 10:30 PM")
  String get eventTimeWindowDisplay {
    final start = restaurantEventDate;
    final end = eventEndDate;
    return '${formatClockTime(start)} – ${formatClockTime(end)}';
  }

  /// Human-readable event date & time window in restaurant timezone
  /// (e.g. "Apr 25, 2026 · 7:30 PM – 10:30 PM")
  String get eventDateDisplay {
    const months = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final start = restaurantEventDate;
    return '${months[start.month]} ${start.day}, ${start.year} · $eventTimeWindowDisplay';
  }

  int get daysUntilEvent {
    final today = TimeUtils.nowQatar();
    final start = restaurantEventDate;
    final d = DateTime(start.year, start.month, start.day)
        .difference(DateTime(today.year, today.month, today.day))
        .inDays;
    return d;
  }
}

double _safeDouble(dynamic value) {
  if (value is num) {
    return value.toDouble().clamp(0.0, double.infinity).toDouble();
  }
  if (value is String) {
    final parsed = double.tryParse(value.replaceAll(',', '').trim());
    if (parsed != null && parsed.isFinite) {
      return parsed.clamp(0.0, double.infinity).toDouble();
    }
  }
  return 0.0;
}

int _safeInt(dynamic value, {int fallback = 0}) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

int? _safeNullableInt(dynamic value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

bool _safeBool(dynamic value) {
  if (value is bool) return value;
  if (value is String) {
    final normalized = value.trim().toLowerCase();
    return normalized == 'true' || normalized == 'yes' || normalized == '1';
  }
  if (value is num) return value != 0;
  return false;
}

DateTime? _safeDate(dynamic value) {
  if (value is Timestamp) return TimeUtils.getRestaurantTime(value.toDate());
  if (value is DateTime) return TimeUtils.getRestaurantTime(value);
  if (value is num) {
    return TimeUtils.getRestaurantTime(
      DateTime.fromMillisecondsSinceEpoch(value.toInt()),
    );
  }
  if (value is String && value.trim().isNotEmpty) {
    final parsed = DateTime.tryParse(value.trim());
    return parsed == null ? null : TimeUtils.getRestaurantTime(parsed);
  }
  return null;
}
