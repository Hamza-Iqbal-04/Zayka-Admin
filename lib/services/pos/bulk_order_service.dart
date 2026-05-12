// lib/services/pos/bulk_order_service.dart
// Industry-grade Firestore service for Event / Bulk Order management.
// Handles ingredient pre-reservation so event stock is locked before the event date.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../ingredients/ingredient_service.dart';
import 'bulk_order_model.dart';

class BulkOrderService {
  static const String _bulkOrdersSubcollection = 'bulkOrders';
  static const String _branchCollection = AppConstants.collectionBranch;
  static const String _menuItemsCollection = AppConstants.collectionMenuItems;
  static const String _recipesCollection = AppConstants.collectionRecipes;
  static const String _ingredientsCollection =
      AppConstants.collectionIngredients;

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // ── Collection Refs ─────────────────────────────────────────────────────────

  CollectionReference<Map<String, dynamic>> _bulkOrdersRef(String branchId) =>
      _db
          .collection(_branchCollection)
          .doc(branchId)
          .collection(_bulkOrdersSubcollection);

  DocumentReference<Map<String, dynamic>> _branchRef(String branchId) =>
      _db.collection(_branchCollection).doc(branchId);

  // ── Streams ─────────────────────────────────────────────────────────────────

  /// Stream all bulk orders for a branch, newest first.
  Stream<List<BulkOrder>> streamBulkOrders(String branchId) {
    return _bulkOrdersRef(branchId)
        .orderBy('eventDate', descending: false)
        .snapshots()
        .map((snap) =>
            snap.docs.map((d) => BulkOrder.fromFirestore(d)).toList());
  }

  /// Stream only upcoming confirmed bulk orders (for ingredient reservation display).
  Stream<List<BulkOrder>> streamConfirmedUpcoming(String branchId) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return _bulkOrdersRef(branchId)
        .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
        .snapshots()
        .map((snap) => snap.docs
            .map((d) => BulkOrder.fromFirestore(d))
            .where((order) =>
                order.eventDate.isAfter(today) ||
                order.eventDate.isAtSameMomentAs(today))
            .toList()
          ..sort((a, b) => a.eventDate.compareTo(b.eventDate)));
  }

  // ── Ingredient BOM Computation ───────────────────────────────────────────────

  /// Resolve ingredient reservations for a list of line items.
  /// Looks up each menu item → recipe → ingredients and accumulates totals.
  /// Classifies perishable ingredients: if shelf life < days-to-event, the
  /// reservation is deferred (not locked) and a procurement schedule is created.
  Future<_BomResult> _computeIngredientBom(
    List<BulkOrderLineItem> lineItems,
    String branchId, {
    DateTime? eventDate,
    List<BulkIngredientReservation>? oldReservations,
  }) async {
    final Map<String, _IngAccum> accum = {};
    final int daysUntilEvent = eventDate != null
        ? DateTime(eventDate.year, eventDate.month, eventDate.day)
            .difference(DateTime(
                DateTime.now().year, DateTime.now().month, DateTime.now().day))
            .inDays
        : 0;

    for (final item in lineItems) {
      if (item.menuItemId.isEmpty || item.quantity <= 0) continue;

      // 1. Fetch menu item to get recipeId
      final menuSnap =
          await _db.collection(_menuItemsCollection).doc(item.menuItemId).get();
      if (!menuSnap.exists) continue;

      final menuData = menuSnap.data()!;
      var recipeId = (item.recipeId?.trim().isNotEmpty == true)
          ? item.recipeId!
          : (menuData['recipeId']?.toString().trim() ?? '');

      // 2. Fetch recipe
      DocumentSnapshot<Map<String, dynamic>>? recipeSnap;
      if (recipeId.isNotEmpty) {
        recipeSnap =
            await _db.collection(_recipesCollection).doc(recipeId).get();
        if (!recipeSnap.exists) recipeSnap = null;
      }

      // Fallback: look up recipe by linkedMenuItemId
      if (recipeSnap == null) {
        final fallback = await _db
            .collection(_recipesCollection)
            .where('linkedMenuItemId', isEqualTo: item.menuItemId)
            .where('isActive', isEqualTo: true)
            .limit(1)
            .get();
        if (fallback.docs.isNotEmpty) recipeSnap = fallback.docs.first;
      }

      if (recipeSnap == null) continue;

      final recipeData = recipeSnap.data()!;
      final rawIngredients = recipeData['ingredients'];
      if (rawIngredients is! List) continue;

      for (final ri in rawIngredients) {
        if (ri is! Map) continue;
        final line = Map<String, dynamic>.from(ri);
        final ingId = (line['ingredientId'] ?? '').toString().trim();
        if (ingId.isEmpty) continue;

        final double recipeQty = _safeDouble(line['quantity']);
        if (recipeQty <= 0) continue;

        final String recipeUnit = (line['unit'] ?? '').toString().trim();
        final String ingName = (line['ingredientName'] ?? '').toString().trim();

        // Fetch ingredient to get canonical unit + perishable info
        final ingSnap =
            await _db.collection(_ingredientsCollection).doc(ingId).get();
        final ingData = ingSnap.data() ?? {};
        final String canonicalUnit =
            (ingData['unit'] ?? recipeUnit).toString().trim();
        final bool isPerishable = ingData['isPerishable'] as bool? ?? false;
        final int? shelfLifeDays = _safeIntOrNull(ingData['shelfLifeDays']);

        // Convert to canonical unit if necessary
        double convertedQty = recipeQty * item.quantity;
        if (recipeUnit.isNotEmpty &&
            canonicalUnit.isNotEmpty &&
            recipeUnit != canonicalUnit) {
          final conv = IngredientService.convertUnit(
              convertedQty, recipeUnit, canonicalUnit);
          if (conv != null) convertedQty = conv;
        }

        final resolvedName = ingName.isNotEmpty
            ? ingName
            : (ingData['name']?.toString() ?? ingId);

        if (accum.containsKey(ingId)) {
          accum[ingId]!.qty += convertedQty;
        } else {
          accum[ingId] = _IngAccum(
            name: resolvedName,
            qty: convertedQty,
            unit: canonicalUnit,
            isPerishable: isPerishable,
            shelfLifeDays: shelfLifeDays,
          );
        }
      }
    }

    // Classify each ingredient as immediate or deferred
    final reservations = <BulkIngredientReservation>[];
    final procurement = <BulkProcurementItem>[];
    final Map<String, double> immediateFlatMap = {};

    for (final e in accum.entries) {
      final ing = e.value;
      final qty = double.parse(ing.qty.toStringAsFixed(4));
      final wasImmediate = oldReservations != null &&
          oldReservations.any((r) => r.ingredientId == e.key && !r.isDeferred);

      final shouldDefer = !wasImmediate &&
          ing.isPerishable &&
          ing.shelfLifeDays != null &&
          ing.shelfLifeDays! > 0 &&
          daysUntilEvent > ing.shelfLifeDays!;

      DateTime? procureByDate;
      if (shouldDefer && eventDate != null) {
        // Procure 1 day before the shelf-life cutoff for safety
        procureByDate = eventDate.subtract(
          Duration(days: (ing.shelfLifeDays! - 1).clamp(0, 365)),
        );
        // Ensure procureByDate is not in the past
        final today = DateTime.now();
        if (procureByDate.isBefore(today)) {
          procureByDate = today;
        }
      }

      reservations.add(BulkIngredientReservation(
        ingredientId: e.key,
        ingredientName: ing.name,
        totalQty: qty,
        unit: ing.unit,
        isPerishable: ing.isPerishable,
        isDeferred: shouldDefer,
        procureByDate: procureByDate,
        shelfLifeDays: ing.shelfLifeDays,
      ));

      if (shouldDefer) {
        // Deferred: add to procurement schedule, NOT to branch lock
        procurement.add(BulkProcurementItem(
          ingredientId: e.key,
          ingredientName: ing.name,
          totalQty: qty,
          unit: ing.unit,
          procureByDate: procureByDate!,
          shelfLifeDays: ing.shelfLifeDays!,
        ));
      } else {
        // Immediate: lock in branch
        immediateFlatMap[e.key] = qty;
      }
    }

    reservations.sort((a, b) => a.ingredientName.compareTo(b.ingredientName));
    procurement.sort((a, b) => a.procureByDate.compareTo(b.procureByDate));

    return _BomResult(
      reservations: reservations,
      flatMap: immediateFlatMap,
      procurement: procurement,
    );
  }

  // ── Create Bulk Order (Draft) ────────────────────────────────────────────────

  Future<String> createBulkOrder({
    required String branchId,
    required String eventName,
    required String customerName,
    String? customerPhone,
    required int partySize,
    required DateTime eventDate,
    String? tableId,
    String? tableName,
    String? notes,
    required List<BulkOrderLineItem> lineItems,
    double advanceDeposit = 0.0,
    required String createdBy,
  }) async {
    _validateBulkInput(
      branchId: branchId,
      eventName: eventName,
      customerName: customerName,
      partySize: partySize,
      eventDate: eventDate,
      lineItems: lineItems,
      advanceDeposit: advanceDeposit,
    );
    final totalAmount =
        lineItems.fold<double>(0.0, (acc, item) => acc + item.subtotal);

    final order = BulkOrder(
      id: '',
      branchId: branchId,
      eventName: eventName,
      customerName: customerName,
      customerPhone: customerPhone,
      partySize: partySize,
      eventDate: eventDate,
      tableId: tableId,
      tableName: tableName,
      notes: notes,
      status: BulkOrderStatus.draft,
      lineItems: lineItems,
      ingredientReservations: const [],
      totalAmount: totalAmount,
      advanceDeposit: advanceDeposit,
      createdBy: createdBy,
      createdAt: DateTime.now(),
    );

    final docRef = _bulkOrdersRef(branchId).doc();
    await docRef.set(order.toMap());
    return docRef.id;
  }

  // ── Confirm Bulk Order (Locks Ingredient Stock) ──────────────────────────────

  /// Confirms a bulk order and reserves ingredient quantities on the Branch doc.
  /// Perishable ingredients with shelf life shorter than days-to-event are
  /// deferred to a procurement schedule instead of being locked immediately.
  Future<List<BulkIngredientReservation>> confirmBulkOrder({
    required String branchId,
    required String orderId,
    required List<BulkOrderLineItem> lineItems,
    required DateTime eventDate,
  }) async {
    if (branchId.trim().isEmpty) {
      throw ArgumentError('Branch is required.');
    }
    if (orderId.trim().isEmpty) {
      throw ArgumentError('Bulk order ID is required.');
    }
    if (eventDate.isBefore(DateTime(
        DateTime.now().year, DateTime.now().month, DateTime.now().day))) {
      throw ArgumentError('Past event orders cannot be confirmed.');
    }
    final bomResult = await _computeIngredientBom(
      lineItems,
      branchId,
      eventDate: eventDate,
    );
    final reservations = bomResult.reservations;
    final flatMap = bomResult.flatMap; // Only immediate (non-deferred) items
    final procurement = bomResult.procurement;

    final batch = _db.batch();
    final orderRef = _bulkOrdersRef(branchId).doc(orderId);

    // Update order: status = confirmed, attach ingredient reservations + procurement
    batch.update(orderRef, {
      'status': BulkOrderStatus.confirmed.firestoreValue,
      'confirmedAt': FieldValue.serverTimestamp(),
      'ingredientReservations': reservations.map((e) => e.toMap()).toList(),
      'procurementSchedule': procurement.map((e) => e.toMap()).toList(),
    });

    // Merge ONLY immediate reserved quantities into Branch.bulkIngredientReservations
    // Deferred (perishable far-event) items are NOT locked — they go to procurement schedule
    final branchRef = _branchRef(branchId);
    for (final entry in flatMap.entries) {
      batch.update(branchRef, {
        'bulkIngredientReservations.${entry.key}':
            FieldValue.increment(entry.value),
      });
    }

    await batch.commit();
    return reservations;
  }

  // ── Cancel Bulk Order (Releases Ingredient Stock) ────────────────────────────

  Future<void> cancelBulkOrder({
    required String branchId,
    required String orderId,
    required List<BulkIngredientReservation> ingredientReservations,
  }) async {
    // Only release immediate (non-deferred) reservations — deferred items
    // were never locked in branch stock.
    final immediateReservations =
        ingredientReservations.where((r) => !r.isDeferred).toList();

    await _db.runTransaction((txn) async {
      final orderRef = _bulkOrdersRef(branchId).doc(orderId);
      final branchRef = _branchRef(branchId);

      final branchSnap = await txn.get(branchRef);
      final branchData = branchSnap.data() ?? {};
      final rawRes = branchData['bulkIngredientReservations'];
      final currentRes = (rawRes is Map)
          ? rawRes
              .cast<String, dynamic>()
              .map((k, v) => MapEntry(k, _safeDouble(v)))
          : <String, double>{};

      final updates = <String, dynamic>{};
      for (final res in immediateReservations) {
        if (res.totalQty <= 0) continue;
        final current = currentRes[res.ingredientId] ?? 0.0;
        final newValue = (current - res.totalQty).clamp(0.0, double.infinity);
        updates['bulkIngredientReservations.${res.ingredientId}'] = newValue;
      }

      txn.update(orderRef, {
        'status': BulkOrderStatus.cancelled.firestoreValue,
        'cancelledAt': FieldValue.serverTimestamp(),
      });

      if (updates.isNotEmpty) {
        txn.update(branchRef, updates);
      }
    });
  }

  // ── Fulfill Bulk Order (Convert to POS Order) ────────────────────────────────

  /// Marks a confirmed bulk order as fulfilled and links it to the POS order.
  /// Ingredient quantities will be deducted by InventoryService when the POS
  /// order completes — so we only release the reservation here.
  Future<void> fulfillBulkOrder({
    required String branchId,
    required String orderId,
    required String posOrderId,
    required List<BulkIngredientReservation> ingredientReservations,
    Future<void> Function(Transaction txn)? onDeductStock,
  }) async {
    final immediateReservations =
        ingredientReservations.where((r) => !r.isDeferred).toList();

    await _db.runTransaction((txn) async {
      final orderRef = _bulkOrdersRef(branchId).doc(orderId);
      final branchRef = _branchRef(branchId);

      final branchSnap = await txn.get(branchRef);
      final branchData = branchSnap.data() ?? {};
      final rawRes = branchData['bulkIngredientReservations'];
      final currentRes = (rawRes is Map)
          ? rawRes
              .cast<String, dynamic>()
              .map((k, v) => MapEntry(k, _safeDouble(v)))
          : <String, double>{};

      final updates = <String, dynamic>{};
      for (final res in immediateReservations) {
        if (res.totalQty <= 0) continue;
        final current = currentRes[res.ingredientId] ?? 0.0;
        final newValue = (current - res.totalQty).clamp(0.0, double.infinity);
        updates['bulkIngredientReservations.${res.ingredientId}'] = newValue;
      }

      // Execute external reads/writes from onDeductStock BEFORE local writes
      // Firestore requires all reads to be done before any writes in a transaction
      if (onDeductStock != null) {
        await onDeductStock(txn);
      }

      txn.update(orderRef, {
        'status': BulkOrderStatus.fulfilled.firestoreValue,
        'fulfilledAt': FieldValue.serverTimestamp(),
        'fulfilledOrderId': posOrderId,
      });

      if (updates.isNotEmpty) {
        txn.update(branchRef, updates);
      }
    });
  }

  // ── Update Bulk Order (Handles confirmed & draft) ──────────────────────────

  Future<List<BulkIngredientReservation>> updateBulkOrder({
    required String branchId,
    required String orderId,
    required String eventName,
    required String customerName,
    String? customerPhone,
    required int partySize,
    required DateTime eventDate,
    String? tableId,
    String? tableName,
    String? notes,
    required List<BulkOrderLineItem> lineItems,
    required double advanceDeposit,
    required List<BulkIngredientReservation> oldReservations,
    required bool isConfirmed,
  }) async {
    _validateBulkInput(
      branchId: branchId,
      eventName: eventName,
      customerName: customerName,
      partySize: partySize,
      eventDate: eventDate,
      lineItems: lineItems,
      advanceDeposit: advanceDeposit,
    );
    final totalAmount =
        lineItems.fold<double>(0.0, (acc, item) => acc + item.subtotal);

    // Pre-compute new BOM outside the transaction (needs async Firestore reads)
    List<BulkIngredientReservation> newReservations = [];
    Map<String, double> newFlatMap = {};
    List<BulkProcurementItem> newProcurement = [];
    if (isConfirmed) {
      final bomResult = await _computeIngredientBom(
        lineItems,
        branchId,
        eventDate: eventDate,
        oldReservations: oldReservations,
      );
      newReservations = bomResult.reservations;
      newFlatMap = bomResult.flatMap; // Only immediate
      newProcurement = bomResult.procurement;
    }

    // Only old IMMEDIATE reservations need to be released from branch
    final oldImmediate = oldReservations.where((r) => !r.isDeferred).toList();

    // Atomically: release old immediate reservations + apply new immediate ones
    await _db.runTransaction((txn) async {
      final orderRef = _bulkOrdersRef(branchId).doc(orderId);
      final branchRef = _branchRef(branchId);
      final reservationUpdates = <String, dynamic>{};

      if (isConfirmed) {
        final branchSnap = await txn.get(branchRef);
        final branchData = branchSnap.data() ?? {};
        final rawRes = branchData['bulkIngredientReservations'];
        final currentRes = (rawRes is Map)
            ? rawRes
                .cast<String, dynamic>()
                .map((k, v) => MapEntry(k, _safeDouble(v)))
            : <String, double>{};

        // Decrement old immediate reservations first (clamped to 0)
        for (final res in oldImmediate) {
          if (res.totalQty <= 0) continue;
          final current = currentRes[res.ingredientId] ?? 0.0;
          reservationUpdates['bulkIngredientReservations.${res.ingredientId}'] =
              (current - res.totalQty).clamp(0.0, double.infinity);
        }

        // Apply new immediate reservations on top
        for (final entry in newFlatMap.entries) {
          final afterRelease =
              (reservationUpdates['bulkIngredientReservations.${entry.key}']
                      as double?) ??
                  (currentRes[entry.key] ?? 0.0);
          reservationUpdates['bulkIngredientReservations.${entry.key}'] =
              afterRelease + entry.value;
        }
      }

      txn.update(orderRef, {
        'eventName': eventName,
        'customerName': customerName,
        'customerPhone': customerPhone,
        'partySize': partySize,
        'eventDate': Timestamp.fromDate(eventDate),
        'tableId': tableId,
        'tableName': tableName,
        'notes': notes,
        'lineItems': lineItems.map((e) => e.toMap()).toList(),
        'totalAmount': totalAmount,
        'advanceDeposit': advanceDeposit,
        'ingredientReservations':
            newReservations.map((e) => e.toMap()).toList(),
        'procurementSchedule': newProcurement.map((e) => e.toMap()).toList(),
      });

      if (reservationUpdates.isNotEmpty) {
        txn.update(branchRef, reservationUpdates);
      }
    });

    return newReservations;
  }

  // ── Update Advance Deposit ───────────────────────────────────────────────────

  Future<void> updateAdvanceDeposit({
    required String branchId,
    required String orderId,
    required double amount,
  }) async {
    await _bulkOrdersRef(branchId).doc(orderId).update({
      'advanceDeposit': amount,
    });
  }

  // ── Get Ingredient Reservation Map ───────────────────────────────────────────

  /// Returns {ingredientId: totalReservedQty} for all confirmed bulk orders.
  /// Used by stock assessment to subtract reserved quantities from available stock.
  /// Values are clamped to >= 0 to guard against stale negative data in Firestore.
  Future<Map<String, double>> getIngredientReservationMap(
      String branchId) async {
    try {
      final snap = await _db.collection(_branchCollection).doc(branchId).get();
      final data = snap.data() ?? {};
      final raw = data['bulkIngredientReservations'];
      if (raw is! Map) return {};
      return raw.cast<String, dynamic>().map(
            (k, v) => MapEntry(k, _safeDouble(v)),
          );
    } catch (e) {
      debugPrint('BulkOrderService: getIngredientReservationMap error: $e');
      return {};
    }
  }

  /// Real-time stream of ingredient reservation map for the POS stock stream.
  Stream<Map<String, double>> streamIngredientReservationMap(String branchId) {
    return _db
        .collection(_branchCollection)
        .doc(branchId)
        .snapshots()
        .map((snap) {
      final data = snap.data() ?? {};
      final raw = data['bulkIngredientReservations'];
      if (raw is! Map) return <String, double>{};
      return raw.cast<String, dynamic>().map(
            (k, v) => MapEntry(k, _safeDouble(v)),
          );
    });
  }

  // ── Preview BOM (for UI ingredient summary before confirming) ────────────────

  Future<List<BulkIngredientReservation>> previewIngredientReservations({
    required String branchId,
    required List<BulkOrderLineItem> lineItems,
    DateTime? eventDate,
  }) async {
    final result = await _computeIngredientBom(
      lineItems,
      branchId,
      eventDate: eventDate,
    );
    return result.reservations;
  }

  // ── Auto-Release Past-Due Reservations ──────────────────────────────────────

  /// Finds confirmed bulk orders where eventDate < yesterday and auto-cancels
  /// them, releasing their ingredient reservations. Returns count released.
  Future<int> releaseExpiredReservations(String branchId) async {
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day)
        .subtract(const Duration(days: 1));

    try {
      final snap = await _bulkOrdersRef(branchId)
          .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
          .get();

      int released = 0;
      for (final doc in snap.docs) {
        final order = BulkOrder.fromFirestore(doc);
        final eventDay = DateTime(
          order.eventDate.year,
          order.eventDate.month,
          order.eventDate.day,
        );
        if (eventDay.isBefore(yesterday)) {
          await cancelBulkOrder(
            branchId: branchId,
            orderId: order.id,
            ingredientReservations: order.ingredientReservations,
          );
          released++;
          debugPrint(
              'BulkOrderService: Auto-released expired order ${order.id} '
              '(${order.eventName}, event: ${order.eventDateDisplay})');
        }
      }
      return released;
    } catch (e) {
      debugPrint('BulkOrderService: releaseExpiredReservations error: $e');
      return 0;
    }
  }

  // ── Mark Procurement Item as Procured ────────────────────────────────────────

  /// Marks a deferred perishable ingredient as procured and locks its
  /// reservation in branch stock.
  Future<void> markProcured({
    required String branchId,
    required String orderId,
    required String ingredientId,
    required String procuredBy,
  }) async {
    await _db.runTransaction((txn) async {
      final orderRef = _bulkOrdersRef(branchId).doc(orderId);
      final branchRef = _branchRef(branchId);

      final orderSnap = await txn.get(orderRef);
      if (!orderSnap.exists) return;
      final branchSnap = await txn.get(branchRef);

      final order = BulkOrder.fromFirestore(orderSnap);

      // Find the procurement item
      final procIdx = order.procurementSchedule
          .indexWhere((p) => p.ingredientId == ingredientId && !p.isProcured);
      if (procIdx < 0) return;

      final procItem = order.procurementSchedule[procIdx];

      // Update procurement schedule
      final updatedSchedule = order.procurementSchedule.map((p) {
        if (p.ingredientId == ingredientId && !p.isProcured) {
          return BulkProcurementItem(
            ingredientId: p.ingredientId,
            ingredientName: p.ingredientName,
            totalQty: p.totalQty,
            unit: p.unit,
            procureByDate: p.procureByDate,
            shelfLifeDays: p.shelfLifeDays,
            isProcured: true,
            procuredAt: DateTime.now(),
            procuredBy: procuredBy,
          );
        }
        return p;
      }).toList();

      // Update reservation to mark as no longer deferred
      final updatedReservations = order.ingredientReservations.map((r) {
        if (r.ingredientId == ingredientId && r.isDeferred) {
          return BulkIngredientReservation(
            ingredientId: r.ingredientId,
            ingredientName: r.ingredientName,
            totalQty: r.totalQty,
            unit: r.unit,
            isPerishable: r.isPerishable,
            isDeferred: false, // No longer deferred — now locked
            procureByDate: r.procureByDate,
            shelfLifeDays: r.shelfLifeDays,
          );
        }
        return r;
      }).toList();

      // Lock this ingredient's reservation in branch stock
      final branchData = branchSnap.data() ?? {};
      final rawRes = branchData['bulkIngredientReservations'];
      final currentVal =
          (rawRes is Map) ? _safeDouble(rawRes[ingredientId]) : 0.0;
      txn.update(orderRef, {
        'procurementSchedule': updatedSchedule.map((e) => e.toMap()).toList(),
        'ingredientReservations':
            updatedReservations.map((e) => e.toMap()).toList(),
      });
      txn.update(branchRef, {
        'bulkIngredientReservations.$ingredientId':
            currentVal + procItem.totalQty,
      });
    });
  }
}

// ── Internal helpers ──────────────────────────────────────────────────────────

class _IngAccum {
  String name;
  double qty;
  String unit;
  bool isPerishable;
  int? shelfLifeDays;
  _IngAccum({
    required this.name,
    required this.qty,
    required this.unit,
    this.isPerishable = false,
    this.shelfLifeDays,
  });
}

class _BomResult {
  final List<BulkIngredientReservation> reservations;
  final Map<String, double> flatMap; // Only immediate (non-deferred) items
  final List<BulkProcurementItem> procurement;
  const _BomResult({
    required this.reservations,
    required this.flatMap,
    this.procurement = const [],
  });
}

void _validateBulkInput({
  required String branchId,
  required String eventName,
  required String customerName,
  required int partySize,
  required DateTime eventDate,
  required List<BulkOrderLineItem> lineItems,
  required double advanceDeposit,
}) {
  if (branchId.trim().isEmpty) {
    throw ArgumentError('Branch is required.');
  }
  if (eventName.trim().isEmpty) {
    throw ArgumentError('Event name is required.');
  }
  if (customerName.trim().isEmpty) {
    throw ArgumentError('Customer name is required.');
  }
  if (partySize <= 0) {
    throw ArgumentError('Party size must be greater than zero.');
  }
  final today =
      DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);
  final eventDay = DateTime(eventDate.year, eventDate.month, eventDate.day);
  if (eventDay.isBefore(today)) {
    throw ArgumentError('Event date cannot be in the past.');
  }
  if (lineItems.isEmpty) {
    throw ArgumentError('Add at least one menu item.');
  }
  if (lineItems
      .any((item) => item.menuItemId.trim().isEmpty || item.quantity <= 0)) {
    throw ArgumentError(
        'Every bulk order line must have a valid item and quantity.');
  }
  if (advanceDeposit < 0) {
    throw ArgumentError('Advance deposit cannot be negative.');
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

int? _safeIntOrNull(dynamic value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}
