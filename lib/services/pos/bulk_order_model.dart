// lib/services/pos/bulk_order_model.dart
// Industry-grade data model for the Bulk / Event Ordering System
// Bulk orders allow staff to pre-book menu items for future events (birthdays,
// banquets, corporate) and automatically lock the required ingredient stock.

import 'package:cloud_firestore/cloud_firestore.dart';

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

// ─── Line Item ─────────────────────────────────────────────────────────────────

class BulkOrderLineItem {
  final String menuItemId;
  final String menuItemName;
  final String categoryName;
  final String? recipeId;
  final int quantity;
  final double unitPrice;
  final String? notes;

  const BulkOrderLineItem({
    required this.menuItemId,
    required this.menuItemName,
    this.categoryName = '',
    this.recipeId,
    required this.quantity,
    required this.unitPrice,
    this.notes,
  });

  double get subtotal => quantity * unitPrice;

  Map<String, dynamic> toMap() => {
        'menuItemId': menuItemId,
        'menuItemName': menuItemName,
        'categoryName': categoryName,
        if (recipeId != null && recipeId!.isNotEmpty) 'recipeId': recipeId,
        'quantity': quantity,
        'unitPrice': unitPrice,
        if (notes != null && notes!.isNotEmpty) 'notes': notes,
      };

  factory BulkOrderLineItem.fromMap(Map<String, dynamic> m) =>
      BulkOrderLineItem(
        menuItemId: m['menuItemId']?.toString() ?? '',
        menuItemName: m['menuItemName']?.toString() ?? '',
        categoryName: m['categoryName']?.toString() ?? '',
        recipeId: m['recipeId']?.toString(),
        quantity: (m['quantity'] as num?)?.toInt() ?? 1,
        unitPrice: (m['unitPrice'] as num?)?.toDouble() ?? 0.0,
        notes: m['notes']?.toString(),
      );
}

// ─── Ingredient Reservation ────────────────────────────────────────────────────

class BulkIngredientReservation {
  final String ingredientId;
  final String ingredientName;
  final double totalQty;       // in the ingredient's own unit
  final String unit;

  const BulkIngredientReservation({
    required this.ingredientId,
    required this.ingredientName,
    required this.totalQty,
    required this.unit,
  });

  Map<String, dynamic> toMap() => {
        'ingredientId': ingredientId,
        'ingredientName': ingredientName,
        'totalQty': totalQty,
        'unit': unit,
      };

  factory BulkIngredientReservation.fromMap(Map<String, dynamic> m) =>
      BulkIngredientReservation(
        ingredientId: m['ingredientId']?.toString() ?? '',
        ingredientName: m['ingredientName']?.toString() ?? '',
        totalQty: (m['totalQty'] as num?)?.toDouble() ?? 0.0,
        unit: m['unit']?.toString() ?? '',
      );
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
  final String? notes;
  final BulkOrderStatus status;
  final List<BulkOrderLineItem> lineItems;
  final List<BulkIngredientReservation> ingredientReservations;
  final double totalAmount;
  final double advanceDeposit;
  final String createdBy;
  final DateTime createdAt;
  final DateTime? confirmedAt;
  final DateTime? cancelledAt;
  final DateTime? fulfilledAt;
  final String? fulfilledOrderId;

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
    this.notes,
    required this.status,
    required this.lineItems,
    required this.ingredientReservations,
    required this.totalAmount,
    this.advanceDeposit = 0.0,
    required this.createdBy,
    required this.createdAt,
    this.confirmedAt,
    this.cancelledAt,
    this.fulfilledAt,
    this.fulfilledOrderId,
  });

  bool get isDraft => status == BulkOrderStatus.draft;
  bool get isConfirmed => status == BulkOrderStatus.confirmed;
  bool get isFulfilled => status == BulkOrderStatus.fulfilled;
  bool get isCancelled => status == BulkOrderStatus.cancelled;
  bool get hasIngredientReservations => ingredientReservations.isNotEmpty;
  double get remainingBalance => totalAmount - advanceDeposit;

  static DateTime _parseTs(dynamic v) {
    if (v is Timestamp) return v.toDate();
    return DateTime.now();
  }

  factory BulkOrder.fromFirestore(DocumentSnapshot doc) {
    final m = (doc.data() as Map<String, dynamic>?) ?? {};

    final rawItems = m['lineItems'];
    final lineItems = rawItems is List
        ? rawItems
            .map((e) => BulkOrderLineItem.fromMap(
                Map<String, dynamic>.from(e as Map)))
            .toList()
        : <BulkOrderLineItem>[];

    final rawRes = m['ingredientReservations'];
    final reservations = rawRes is List
        ? rawRes
            .map((e) => BulkIngredientReservation.fromMap(
                Map<String, dynamic>.from(e as Map)))
            .toList()
        : <BulkIngredientReservation>[];

    return BulkOrder(
      id: doc.id,
      branchId: m['branchId']?.toString() ?? '',
      eventName: m['eventName']?.toString() ?? 'Event',
      customerName: m['customerName']?.toString() ?? 'Guest',
      customerPhone: m['customerPhone']?.toString(),
      partySize: (m['partySize'] as num?)?.toInt() ?? 1,
      eventDate: _parseTs(m['eventDate']),
      tableId: m['tableId']?.toString(),
      tableName: m['tableName']?.toString(),
      notes: m['notes']?.toString(),
      status: BulkOrderStatusX.fromString(m['status']?.toString()),
      lineItems: lineItems,
      ingredientReservations: reservations,
      totalAmount: (m['totalAmount'] as num?)?.toDouble() ?? 0.0,
      advanceDeposit: (m['advanceDeposit'] as num?)?.toDouble() ?? 0.0,
      createdBy: m['createdBy']?.toString() ?? 'Staff',
      createdAt: _parseTs(m['createdAt']),
      confirmedAt: m['confirmedAt'] is Timestamp
          ? (m['confirmedAt'] as Timestamp).toDate()
          : null,
      cancelledAt: m['cancelledAt'] is Timestamp
          ? (m['cancelledAt'] as Timestamp).toDate()
          : null,
      fulfilledAt: m['fulfilledAt'] is Timestamp
          ? (m['fulfilledAt'] as Timestamp).toDate()
          : null,
      fulfilledOrderId: m['fulfilledOrderId']?.toString(),
    );
  }

  Map<String, dynamic> toMap() => {
        'branchId': branchId,
        'eventName': eventName,
        'customerName': customerName,
        if (customerPhone != null && customerPhone!.isNotEmpty)
          'customerPhone': customerPhone,
        'partySize': partySize,
        'eventDate': Timestamp.fromDate(eventDate),
        if (tableId != null && tableId!.isNotEmpty) 'tableId': tableId,
        if (tableName != null && tableName!.isNotEmpty) 'tableName': tableName,
        if (notes != null && notes!.isNotEmpty) 'notes': notes,
        'status': status.firestoreValue,
        'lineItems': lineItems.map((e) => e.toMap()).toList(),
        'ingredientReservations':
            ingredientReservations.map((e) => e.toMap()).toList(),
        'totalAmount': totalAmount,
        'advanceDeposit': advanceDeposit,
        'createdBy': createdBy,
        'createdAt': FieldValue.serverTimestamp(),
      };

  /// Human-readable event date (e.g. "Apr 25, 2026 · 7:30 PM")
  String get eventDateDisplay {
    const months = [
      '', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final h = eventDate.hour;
    final m = eventDate.minute.toString().padLeft(2, '0');
    final period = h < 12 ? 'AM' : 'PM';
    final dh = h == 0 ? 12 : h > 12 ? h - 12 : h;
    return '${months[eventDate.month]} ${eventDate.day}, ${eventDate.year} · $dh:$m $period';
  }

  int get daysUntilEvent {
    final today = DateTime.now();
    final d = DateTime(eventDate.year, eventDate.month, eventDate.day)
        .difference(DateTime(today.year, today.month, today.day))
        .inDays;
    return d;
  }
}
