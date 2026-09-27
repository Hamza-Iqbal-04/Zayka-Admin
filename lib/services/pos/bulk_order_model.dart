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
        quantity: _safeInt(m['quantity'], fallback: 1).clamp(1, 99999),
        unitPrice: _safeDouble(m['unitPrice']),
        notes: m['notes']?.toString(),
      );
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
  final String? notes;
  final BulkOrderStatus status;
  final List<BulkOrderLineItem> lineItems;
  final List<BulkIngredientReservation> ingredientReservations;
  final List<BulkProcurementItem> procurementSchedule;
  final double totalAmount;
  final double advanceDeposit;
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
    this.procurementSchedule = const [],
    required this.totalAmount,
    this.advanceDeposit = 0.0,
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
  });

  bool get isDraft => status == BulkOrderStatus.draft;
  bool get isConfirmed => status == BulkOrderStatus.confirmed;
  bool get isFulfilled => status == BulkOrderStatus.fulfilled;
  bool get isCancelled => status == BulkOrderStatus.cancelled;
  bool get isConfirmationFailed => confirmationStatus == 'failed';
  bool get needsManagerReview {
    if (!isConfirmed) return false;
    final now = TimeUtils.nowQatar();
    final today = DateTime(now.year, now.month, now.day);
    final eventDay = DateTime(eventDate.year, eventDate.month, eventDate.day);
    return eventDay.isBefore(today);
  }

  bool get hasIngredientReservations => ingredientReservations.isNotEmpty;
  bool get hasProcurementSchedule => procurementSchedule.isNotEmpty;
  bool get hasOverdueProcurement => procurementSchedule.any((p) => p.isOverdue);
  bool get hasDueSoonProcurement => procurementSchedule.any((p) => p.isDueSoon);
  int get pendingProcurementCount =>
      procurementSchedule.where((p) => !p.isProcured).length;

  /// All immediate (non-deferred) reservations.
  List<BulkIngredientReservation> get immediateReservations =>
      ingredientReservations.where((r) => !r.isDeferred).toList();

  /// All deferred (perishable, far-event) reservations.
  List<BulkIngredientReservation> get deferredReservations =>
      ingredientReservations.where((r) => r.isDeferred).toList();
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
    final balance = totalAmount - paidAmount;
    return balance <= 0 ? 0 : double.parse(balance.toStringAsFixed(2));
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

    final rawItems = m['lineItems'];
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

    return BulkOrder(
      id: doc.id,
      branchId: (() {
        if (m['branchIds'] is List && (m['branchIds'] as List).isNotEmpty) {
          final id = (m['branchIds'] as List).first.toString().trim();
          if (id.isNotEmpty) return id;
        }
        if (m['branchId'] != null) {
          final id = m['branchId'].toString().trim();
          if (id.isNotEmpty) return id;
        }
        final parentBranchId = doc.reference.parent.parent?.id.trim() ?? '';
        if (parentBranchId.isNotEmpty) return parentBranchId;
        return '';
      })(),
      eventName: m['eventName']?.toString() ?? 'Event',
      customerName: m['customerName']?.toString() ?? 'Guest',
      customerPhone: m['customerPhone']?.toString(),
      partySize: _safeInt(m['partySize'], fallback: 1).clamp(1, 99999),
      eventDate: _parseTs(m['eventDate']),
      tableId: m['tableId']?.toString(),
      tableName: m['tableName']?.toString(),
      notes: m['notes']?.toString(),
      status: BulkOrderStatusX.fromString(m['status']?.toString()),
      lineItems: lineItems,
      ingredientReservations: reservations,
      procurementSchedule: procurement,
      totalAmount: _safeDouble(m['totalAmount']),
      advanceDeposit: _safeDouble(m['advanceDeposit']),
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
        if (notes != null && notes!.isNotEmpty) 'notes': notes,
        'status': status.firestoreValue,
        'lineItems': lineItems.map((e) => e.toMap()).toList(),
        'ingredientReservations':
            ingredientReservations.map((e) => e.toMap()).toList(),
        'procurementSchedule':
            procurementSchedule.map((e) => e.toMap()).toList(),
        'totalAmount': totalAmount,
        'advanceDeposit': advanceDeposit,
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
        'paymentHistory':
            paymentHistory.map((e) => Map<String, dynamic>.from(e)).toList(),
        'createdBy': createdBy,
        'createdAt': FieldValue.serverTimestamp(),
      };

  /// Human-readable event date (e.g. "Apr 25, 2026 · 7:30 PM")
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
    final h = eventDate.hour;
    final m = eventDate.minute.toString().padLeft(2, '0');
    final period = h < 12 ? 'AM' : 'PM';
    final dh = h == 0
        ? 12
        : h > 12
            ? h - 12
            : h;
    return '${months[eventDate.month]} ${eventDate.day}, ${eventDate.year} · $dh:$m $period';
  }

  int get daysUntilEvent {
    final today = TimeUtils.nowQatar();
    final d = DateTime(eventDate.year, eventDate.month, eventDate.day)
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
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}
