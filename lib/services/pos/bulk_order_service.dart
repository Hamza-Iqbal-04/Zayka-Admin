// lib/services/pos/bulk_order_service.dart
// Industry-grade Firestore service for Event / Bulk Order management.
// Handles ingredient pre-reservation so event stock is locked before the event date.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../ingredients/IngredientService.dart';
import 'bulk_order_model.dart';

class BulkOrderService {
  static const String _bulkOrdersSubcollection = 'bulkOrders';
  static const String _branchCollection = AppConstants.collectionBranch;
  static const String _menuItemsCollection = AppConstants.collectionMenuItems;
  static const String _recipesCollection = AppConstants.collectionRecipes;
  static const String _ingredientsCollection = AppConstants.collectionIngredients;

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // ── Collection Refs ─────────────────────────────────────────────────────────

  CollectionReference<Map<String, dynamic>> _bulkOrdersRef(String branchId) =>
      _db.collection(_branchCollection).doc(branchId).collection(_bulkOrdersSubcollection);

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
            .where((order) => order.eventDate.isAfter(today) || order.eventDate.isAtSameMomentAs(today))
            .toList()
              ..sort((a, b) => a.eventDate.compareTo(b.eventDate)));
  }

  // ── Ingredient BOM Computation ───────────────────────────────────────────────

  /// Resolve ingredient reservations for a list of line items.
  /// Looks up each menu item → recipe → ingredients and accumulates totals.
  /// Returns both the reservations list and a flat map {ingredientId: totalQty}.
  Future<_BomResult> _computeIngredientBom(
    List<BulkOrderLineItem> lineItems,
    String branchId,
  ) async {
    // accum[ingredientId] = {name, qty, unit}
    final Map<String, _IngAccum> accum = {};

    for (final item in lineItems) {
      if (item.menuItemId.isEmpty || item.quantity <= 0) continue;

      // 1. Fetch menu item to get recipeId
      final menuSnap = await _db
          .collection(_menuItemsCollection)
          .doc(item.menuItemId)
          .get();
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
        final line = Map<String, dynamic>.from(ri as Map);
        final ingId = (line['ingredientId'] ?? '').toString().trim();
        if (ingId.isEmpty) continue;

        final double recipeQty =
            (line['quantity'] as num?)?.toDouble() ?? 0.0;
        if (recipeQty <= 0) continue;

        final String recipeUnit = (line['unit'] ?? '').toString().trim();
        final String ingName =
            (line['ingredientName'] ?? '').toString().trim();

        // Fetch ingredient to get canonical unit
        final ingSnap = await _db
            .collection(_ingredientsCollection)
            .doc(ingId)
            .get();
        final ingData = ingSnap.data() ?? {};
        final String canonicalUnit =
            (ingData['unit'] ?? recipeUnit).toString().trim();

        // Convert to canonical unit if necessary
        double convertedQty = recipeQty * item.quantity;
        if (recipeUnit.isNotEmpty &&
            canonicalUnit.isNotEmpty &&
            recipeUnit != canonicalUnit) {
          final conv = IngredientService.convertUnit(
              convertedQty, recipeUnit, canonicalUnit);
          if (conv == null) {
            // Cannot convert — carry original
          } else {
            convertedQty = conv;
          }
        }

        final resolvedName =
            ingName.isNotEmpty ? ingName : (ingData['name']?.toString() ?? ingId);

        if (accum.containsKey(ingId)) {
          accum[ingId]!.qty += convertedQty;
        } else {
          accum[ingId] = _IngAccum(
            name: resolvedName,
            qty: convertedQty,
            unit: canonicalUnit,
          );
        }
      }
    }

    final reservations = accum.entries
        .map((e) => BulkIngredientReservation(
              ingredientId: e.key,
              ingredientName: e.value.name,
              totalQty: double.parse(e.value.qty.toStringAsFixed(4)),
              unit: e.value.unit,
            ))
        .toList()
      ..sort((a, b) => a.ingredientName.compareTo(b.ingredientName));

    // Flat map for Branch-level summary
    final Map<String, double> flatMap = {
      for (final r in reservations) r.ingredientId: r.totalQty,
    };

    return _BomResult(reservations: reservations, flatMap: flatMap);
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
  /// Uses a batched write for atomicity across the order + branch reservation map.
  Future<List<BulkIngredientReservation>> confirmBulkOrder({
    required String branchId,
    required String orderId,
    required List<BulkOrderLineItem> lineItems,
  }) async {
    final bomResult = await _computeIngredientBom(lineItems, branchId);
    final reservations = bomResult.reservations;
    final flatMap = bomResult.flatMap;

    final batch = _db.batch();
    final orderRef = _bulkOrdersRef(branchId).doc(orderId);

    // Update order: status = confirmed, attach ingredient reservations
    batch.update(orderRef, {
      'status': BulkOrderStatus.confirmed.firestoreValue,
      'confirmedAt': FieldValue.serverTimestamp(),
      'ingredientReservations':
          reservations.map((e) => e.toMap()).toList(),
    });

    // Merge reserved quantities into Branch.bulkIngredientReservations map
    // Each key is ingredientId, value is total needed for all confirmed bulk orders.
    // We use FieldValue.increment to ensure concurrent orders accumulate correctly.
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
    // Use a transaction to ensure reservation counters never go negative
    await _db.runTransaction((txn) async {
      final orderRef = _bulkOrdersRef(branchId).doc(orderId);
      final branchRef = _branchRef(branchId);

      // Read current branch doc inside transaction for atomic update
      final branchSnap = await txn.get(branchRef);
      final branchData = branchSnap.data() ?? {};
      final rawRes = branchData['bulkIngredientReservations'];
      final currentRes = (rawRes is Map)
          ? rawRes.cast<String, dynamic>().map((k, v) => MapEntry(k, (v as num?)?.toDouble() ?? 0.0))
          : <String, double>{};

      // Build updated map clamping each value to 0
      final updates = <String, dynamic>{};
      for (final res in ingredientReservations) {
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
  }) async {
    // Use a transaction to ensure reservation counters never go negative
    await _db.runTransaction((txn) async {
      final orderRef = _bulkOrdersRef(branchId).doc(orderId);
      final branchRef = _branchRef(branchId);

      final branchSnap = await txn.get(branchRef);
      final branchData = branchSnap.data() ?? {};
      final rawRes = branchData['bulkIngredientReservations'];
      final currentRes = (rawRes is Map)
          ? rawRes.cast<String, dynamic>().map((k, v) => MapEntry(k, (v as num?)?.toDouble() ?? 0.0))
          : <String, double>{};

      final updates = <String, dynamic>{};
      for (final res in ingredientReservations) {
        if (res.totalQty <= 0) continue;
        final current = currentRes[res.ingredientId] ?? 0.0;
        final newValue = (current - res.totalQty).clamp(0.0, double.infinity);
        updates['bulkIngredientReservations.${res.ingredientId}'] = newValue;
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
    final totalAmount =
        lineItems.fold<double>(0.0, (acc, item) => acc + item.subtotal);

    // Pre-compute new BOM outside the transaction (needs async Firestore reads)
    List<BulkIngredientReservation> newReservations = [];
    Map<String, double> newFlatMap = {};
    if (isConfirmed) {
      final bomResult = await _computeIngredientBom(lineItems, branchId);
      newReservations = bomResult.reservations;
      newFlatMap = bomResult.flatMap;
    }

    // Atomically: release old reservations (clamped) + apply new ones
    await _db.runTransaction((txn) async {
      final orderRef = _bulkOrdersRef(branchId).doc(orderId);
      final branchRef = _branchRef(branchId);
      final reservationUpdates = <String, dynamic>{};

      if (isConfirmed) {
        final branchSnap = await txn.get(branchRef);
        final branchData = branchSnap.data() ?? {};
        final rawRes = branchData['bulkIngredientReservations'];
        final currentRes = (rawRes is Map)
            ? rawRes.cast<String, dynamic>().map((k, v) => MapEntry(k, (v as num?)?.toDouble() ?? 0.0))
            : <String, double>{};

        // Decrement old reservations first (clamped to 0)
        for (final res in oldReservations) {
          if (res.totalQty <= 0) continue;
          final current = currentRes[res.ingredientId] ?? 0.0;
          reservationUpdates['bulkIngredientReservations.${res.ingredientId}'] =
              (current - res.totalQty).clamp(0.0, double.infinity);
        }

        // Apply new reservations on top of already-computed values
        for (final entry in newFlatMap.entries) {
          final afterRelease = (reservationUpdates[
                  'bulkIngredientReservations.${entry.key}'] as double?) ??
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
        'ingredientReservations': newReservations.map((e) => e.toMap()).toList(),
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
            (k, v) => MapEntry(k, ((v as num?)?.toDouble() ?? 0.0).clamp(0.0, double.infinity)),
          );
    } catch (e) {
      debugPrint('BulkOrderService: getIngredientReservationMap error: $e');
      return {};
    }
  }

  /// Real-time stream of ingredient reservation map for the POS stock stream.
  Stream<Map<String, double>> streamIngredientReservationMap(
      String branchId) {
    return _db
        .collection(_branchCollection)
        .doc(branchId)
        .snapshots()
        .map((snap) {
      final data = snap.data() ?? {};
      final raw = data['bulkIngredientReservations'];
      if (raw is! Map) return <String, double>{};
      return raw.cast<String, dynamic>().map(
            (k, v) => MapEntry(k, ((v as num?)?.toDouble() ?? 0.0).clamp(0.0, double.infinity)),
          );
    });
  }

  // ── Preview BOM (for UI ingredient summary before confirming) ────────────────

  Future<List<BulkIngredientReservation>> previewIngredientReservations({
    required String branchId,
    required List<BulkOrderLineItem> lineItems,
  }) async {
    final result = await _computeIngredientBom(lineItems, branchId);
    return result.reservations;
  }
}

// ── Internal helpers ──────────────────────────────────────────────────────────

class _IngAccum {
  String name;
  double qty;
  String unit;
  _IngAccum({required this.name, required this.qty, required this.unit});
}

class _BomResult {
  final List<BulkIngredientReservation> reservations;
  final Map<String, double> flatMap;
  const _BomResult({required this.reservations, required this.flatMap});
}
