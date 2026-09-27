// lib/services/pos/bulk_order_service.dart
// Industry-grade Firestore service for Event / Bulk Order management.
// Handles ingredient pre-reservation so event stock is locked before the event date.

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import '../inventory/inventory_service.dart';
import '../../constants.dart';
import '../../Widgets/TimeUtils.dart';
import '../ingredients/ingredient_service.dart';
import 'bulk_order_model.dart';
import '../inventory/dish_stock_service.dart';
import 'pos_firestore_mutation_service.dart';
import 'pos_models.dart';
import 'reservation_service.dart';

class BulkOrderService {
  static const String _bulkOrdersSubcollection = 'bulkOrders';
  static const String _branchCollection = AppConstants.collectionBranch;
  static const String _menuItemsCollection = AppConstants.collectionMenuItems;
  static const String _recipesCollection = AppConstants.collectionRecipes;
  static const String _ingredientsCollection =
      AppConstants.collectionIngredients;

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // ── Operation Locks (Prevents concurrent duplicate requests on network lag) ──
  final Set<String> _activeOperationKeys = <String>{};

  bool _tryAcquireLock(String key) {
    if (_activeOperationKeys.contains(key)) return false;
    _activeOperationKeys.add(key);
    return true;
  }

  void _releaseLock(String key) {
    _activeOperationKeys.remove(key);
  }

  // ── Audit Logs Subcollection ────────────────────────────────────────────────
  Future<void> _logReservationAuditRecord({
    required String branchId,
    required String action,
    required String actor,
    required Map<String, dynamic> details,
  }) async {
    try {
      final cleanBranchId = branchId.trim();
      if (cleanBranchId.isEmpty) return;
      await _db
          .collection(_branchCollection)
          .doc(cleanBranchId)
          .collection('reservation_audit_logs')
          .add({
        'action': action,
        'actor': actor,
        'timestamp': FieldValue.serverTimestamp(),
        'details': details,
      });
    } catch (e) {
      debugPrint('BulkOrderService: Failed to log reservation audit record: $e');
    }
  }

  /// Commits batched writes in chunks of at most [chunkSize] operations (default 400),
  /// strictly honoring Cloud Firestore's 500-operation limit per WriteBatch.
  Future<void> _commitBatchChunks(List<void Function(WriteBatch batch)> operations) async {
    const chunkSize = 400;
    for (var i = 0; i < operations.length; i += chunkSize) {
      final batch = _db.batch();
      final end = (i + chunkSize < operations.length) ? i + chunkSize : operations.length;
      for (var j = i; j < end; j++) {
        operations[j](batch);
      }
      await batch.commit();
    }
  }

  /// Stream recent reservation audit logs for a branch (newest first).
  Stream<List<Map<String, dynamic>>> streamReservationAuditLogs(String branchId) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return Stream.value([]);
    return _db
        .collection(_branchCollection)
        .doc(cleanBranchId)
        .collection('reservation_audit_logs')
        .orderBy('timestamp', descending: true)
        .limit(20)
        .snapshots()
        .map((snap) => snap.docs.map((doc) => {'id': doc.id, ...doc.data()}).toList());
  }

  static DateTime? _safeDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  /// Background Auto-Sanitize Job:
  /// Periodically auto-reconciles stock locks for a branch if not sanitized within [cooldownHours].
  /// Silently cleans orphan locks and past-due confirmed reservations without blocking UI.
  Future<bool> autoSanitizeBranchReservations(String branchId, {int cooldownHours = 6}) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return false;

    try {
      final branchSnap = await _branchRef(cleanBranchId).get();
      final data = branchSnap.data() ?? {};
      final lastSanitize = _safeDate(data['lastAutoSanitizeAt']);

      if (lastSanitize != null) {
        final hoursSince = TimeUtils.nowQatar().difference(lastSanitize).inHours;
        if (hoursSince < cooldownHours) {
          return false; // Skip, recently sanitized
        }
      }

      // 1. Release past-due confirmed orders
      final releasedPastDue = await releaseAllStalePastDueReservations(
        branchId: cleanBranchId,
        actor: 'AutoSanitizeJob',
      );

      // 2. Recalculate ground-truth locks
      final result = await recalculateBranchReservations(cleanBranchId);

      // 3. Mark lastAutoSanitizeAt
      await _branchRef(cleanBranchId).set({
        'lastAutoSanitizeAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      final cleanedDocs = (result['cleanedIngredientDocsCount'] as int?) ?? 0;
      if (releasedPastDue > 0 || cleanedDocs > 0) {
        await _logReservationAuditRecord(
          branchId: cleanBranchId,
          action: 'auto_sanitize_rebuild',
          actor: 'System AutoSanitizeJob',
          details: {
            'releasedPastDueOrders': releasedPastDue,
            'cleanedIngredientDocsCount': cleanedDocs,
            'reservedIngredientsCount': result['reservedIngredientsCount'],
          },
        );
      }
      return true;
    } catch (e) {
      debugPrint('BulkOrderService: autoSanitizeBranchReservations error: $e');
      return false;
    }
  }

  // ── Collection Refs ─────────────────────────────────────────────────────────

  CollectionReference<Map<String, dynamic>> _bulkOrdersRef(String branchId) =>
      _db
          .collection(_branchCollection)
          .doc(branchId)
          .collection(_bulkOrdersSubcollection);

  DocumentReference<Map<String, dynamic>> _branchRef(String branchId) =>
      _db.collection(_branchCollection).doc(branchId);

  Map<String, dynamic> _depositPaymentRecord({
    required double amount,
    required String recordedBy,
  }) {
    return {
      'type': 'advance_deposit',
      'method': 'advance_deposit',
      'amount': double.parse(amount.toStringAsFixed(2)),
      'appliedAmount': double.parse(amount.toStringAsFixed(2)),
      'change': 0,
      'recordedBy': recordedBy,
      'timestamp': Timestamp.now(),
      'createdAt': Timestamp.now(),
    };
  }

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
    return _bulkOrdersRef(branchId)
        .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
        .snapshots()
        .map((snap) => snap.docs.map((d) => BulkOrder.fromFirestore(d)).toList()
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
    String? orderId,
    DateTime? eventDate,
    List<BulkIngredientReservation>? oldReservations,
  }) async {
    final Map<String, _IngAccum> accum = {};
    final int daysUntilEvent = eventDate != null
        ? DateTime(eventDate.year, eventDate.month, eventDate.day)
            .difference(DateTime(
              TimeUtils.nowQatar().year,
              TimeUtils.nowQatar().month,
              TimeUtils.nowQatar().day,
            ))
            .inDays
        : 0;

    for (final item in lineItems) {
      if (item.menuItemId.isEmpty || item.quantity <= 0) continue;

      // 1. Fetch menu item to get recipeId
      final menuSnap =
          await _db.collection(_menuItemsCollection).doc(item.menuItemId).get();
      if (!menuSnap.exists) {
        throw StateError('Menu item "${item.menuItemName}" no longer exists.');
      }

      final menuData = menuSnap.data()!;
      final activeRaw = menuData['isActive'] ?? menuData['isAvailable'];
      final isActive = activeRaw is bool
          ? activeRaw
          : activeRaw == null ||
              activeRaw.toString().trim().toLowerCase() != 'false';
      if (!isActive) {
        throw StateError(
          'Menu item "${item.menuItemName}" is inactive and cannot be used for a bulk order.',
        );
      }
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

      if (recipeSnap == null) {
        throw StateError(
          'Menu item "${item.menuItemName}" has no active recipe. Add a recipe before confirming a bulk order.',
        );
      }

      final double existingPremadeStock = orderId != null 
          ? DishStockService.getBulkOrderStockFromData(menuData, branchId, orderId)
          : 0.0;
      final double effectiveQuantity = (item.quantity - existingPremadeStock).clamp(0.0, double.infinity);

      if (effectiveQuantity <= 0) continue; // Pre-made portions fulfill this completely!

      final recipeData = recipeSnap.data()!;
      final rawIngredients = recipeData['ingredients'];
      if (rawIngredients is! List || rawIngredients.isEmpty) {
        throw StateError(
          'Recipe for "${item.menuItemName}" has no ingredients.',
        );
      }

      final List<Future<void>> futures = [];

      for (final ri in rawIngredients) {
        if (ri is! Map) continue;
        final line = Map<String, dynamic>.from(ri);
        final ingId = (line['ingredientId'] ?? '').toString().trim();
        if (ingId.isEmpty) continue;

        final double recipeQty = _safeDouble(line['quantity']);
        if (recipeQty <= 0) continue;

        final String recipeUnit = (line['unit'] ?? '').toString().trim();
        final String ingName = (line['ingredientName'] ?? '').toString().trim();

        futures.add(() async {
          // Fetch ingredient to get canonical unit + perishable info
          final ingSnap =
              await _db.collection(_ingredientsCollection).doc(ingId).get();
          if (!ingSnap.exists) {
            throw StateError(
              'Recipe for "${item.menuItemName}" references a deleted ingredient ($ingId).',
            );
          }
          final ingData = ingSnap.data() ?? {};
          final String canonicalUnit =
              (ingData['unit'] ?? recipeUnit).toString().trim();
          final bool isPerishable = ingData['isPerishable'] as bool? ?? false;
          final int? shelfLifeDays = _safeIntOrNull(ingData['shelfLifeDays']);

          // Convert to canonical unit if necessary
          double convertedQty = recipeQty * effectiveQuantity;
          if (recipeUnit.isNotEmpty &&
              canonicalUnit.isNotEmpty &&
              recipeUnit != canonicalUnit) {
            final conv = IngredientService.convertUnit(
                convertedQty, recipeUnit, canonicalUnit);
            if (conv == null) {
              throw StateError(
                'Cannot reserve ${ingName.isNotEmpty ? ingName : ingId}: recipe unit "$recipeUnit" is not compatible with stock unit "$canonicalUnit".',
              );
            }
            convertedQty = conv;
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
        }());
      }
      await Future.wait(futures);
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
        final today = TimeUtils.nowQatar();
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

  Future<void> _assertImmediateReservationsAvailable({
    required String branchId,
    required Map<String, double> requested,
    List<BulkIngredientReservation> oldReservations = const [],
  }) async {
    if (requested.isEmpty) return;
    final branchSnap = await _branchRef(branchId).get();
    final rawReserved = branchSnap.data()?['bulkIngredientReservations'];
    final reservedMap = rawReserved is Map
        ? rawReserved
            .cast<String, dynamic>()
            .map((key, value) => MapEntry(key, _safeDouble(value)))
        : <String, double>{};
    final oldImmediate = <String, double>{};
    for (final reservation in oldReservations.where((r) => !r.isDeferred)) {
      oldImmediate.update(
        reservation.ingredientId,
        (value) => value + reservation.totalQty,
        ifAbsent: () => reservation.totalQty,
      );
    }

    final shortages = <String>[];
    for (final entry in requested.entries) {
      final ingSnap =
          await _db.collection(_ingredientsCollection).doc(entry.key).get();
      final ingData = ingSnap.data() ?? <String, dynamic>{};
      final branchStocks = ingData['branchStocks'];
      final stock = branchStocks is Map
          ? _safeDouble(branchStocks[branchId])
          : _safeDouble(
              ingData['currentStock'] ??
                  ingData['stock'] ??
                  ingData['quantity'] ??
                  ingData['currentQuantity'],
            );
      final alreadyReserved =
          (reservedMap[entry.key] ?? 0) - (oldImmediate[entry.key] ?? 0);
      final available = stock - (alreadyReserved < 0 ? 0 : alreadyReserved);
      if (entry.value > available + 0.0001) {
        final name = (ingData['name'] ?? entry.key).toString();
        final unit = (ingData['unit'] ?? '').toString();
        shortages.add(
          '$name needs ${entry.value.toStringAsFixed(2)} $unit, available ${available.clamp(0.0, double.infinity).toStringAsFixed(2)} $unit',
        );
      }
    }

    if (shortages.isNotEmpty) {
      throw StateError(
        'Insufficient stock for bulk reservation: ${shortages.join('; ')}',
      );
    }
  }

  Future<void> _assertImmediateReservationsAvailableInTransaction({
    required Transaction txn,
    required String branchId,
    required DocumentSnapshot<Map<String, dynamic>> branchSnap,
    required Map<String, double> requested,
    List<BulkIngredientReservation> oldReservations = const [],
  }) async {
    if (requested.isEmpty) return;
    final rawReserved = branchSnap.data()?['bulkIngredientReservations'];
    final reservedMap = rawReserved is Map
        ? rawReserved
            .cast<String, dynamic>()
            .map((key, value) => MapEntry(key, _safeDouble(value)))
        : <String, double>{};
    final oldImmediate = <String, double>{};
    for (final reservation in oldReservations.where((r) => !r.isDeferred)) {
      oldImmediate.update(
        reservation.ingredientId,
        (value) => value + reservation.totalQty,
        ifAbsent: () => reservation.totalQty,
      );
    }

    final shortages = <String>[];
    for (final entry in requested.entries) {
      final ingRef = _db.collection(_ingredientsCollection).doc(entry.key);
      final ingSnap = await txn.get(ingRef);
      final ingData = ingSnap.data() ?? <String, dynamic>{};
      final branchStocks = ingData['branchStocks'];
      final stock = branchStocks is Map
          ? _safeDouble(branchStocks[branchId])
          : _safeDouble(
              ingData['currentStock'] ??
                  ingData['stock'] ??
                  ingData['quantity'] ??
                  ingData['currentQuantity'],
            );
      final alreadyReserved =
          (reservedMap[entry.key] ?? 0) - (oldImmediate[entry.key] ?? 0);
      final available = stock - (alreadyReserved < 0 ? 0 : alreadyReserved);
      if (entry.value > available + 0.0001) {
        final name = (ingData['name'] ?? entry.key).toString();
        final unit = (ingData['unit'] ?? '').toString();
        shortages.add(
          '$name needs ${entry.value.toStringAsFixed(2)} $unit, available ${available.clamp(0.0, double.infinity).toStringAsFixed(2)} $unit',
        );
      }
    }

    if (shortages.isNotEmpty) {
      throw StateError(
        'Insufficient stock for bulk reservation: ${shortages.join('; ')}',
      );
    }
  }

  String _reservationFingerprint(List<BulkIngredientReservation> reservations) {
    final parts = reservations
        .map((reservation) =>
            '${reservation.ingredientId}:${reservation.totalQty.toStringAsFixed(4)}:${reservation.isDeferred}')
        .toList()
      ..sort();
    return parts.join('|');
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
    if (advanceDeposit > totalAmount + 0.01) {
      throw ArgumentError('Advance deposit cannot exceed the event total.');
    }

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
      createdAt: TimeUtils.nowQatar(),
    );

    final docRef = _bulkOrdersRef(branchId).doc();
    final data = order.toMap();
    final initialPaymentHistory = advanceDeposit > 0
        ? [
            _depositPaymentRecord(
              amount: advanceDeposit,
              recordedBy: createdBy,
            ),
          ]
        : <Map<String, dynamic>>[];
    data.addAll({
      'paymentHistory': initialPaymentHistory,
      'paidAmount': double.parse(advanceDeposit.toStringAsFixed(2)),
      'balanceDue': double.parse(
        (totalAmount - advanceDeposit)
            .clamp(0.0, double.infinity)
            .toStringAsFixed(2),
      ),
      'paymentStatus': advanceDeposit <= 0
          ? 'unpaid'
          : advanceDeposit >= totalAmount
              ? 'paid'
              : 'partial',
      'confirmationStatus': 'draft',
      'lastUpdated': FieldValue.serverTimestamp(),
    });
    await docRef.set(data);
    if (tableId != null && tableId.isNotEmpty) {
      try {
        await ReservationService().syncBulkOrderReservation(
          branchId: branchId,
          bulkOrderId: docRef.id,
          tableId: tableId,
          tableName: tableName,
          customerName: customerName,
          customerPhone: customerPhone,
          partySize: partySize,
          eventDate: eventDate,
          bulkOrderStatus: BulkOrderStatus.draft,
          createdBy: createdBy,
        );
      } catch (e) {
        debugPrint('Failed to sync reservation for bulk order ${docRef.id} on creation: $e');
      }
    }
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
    final opKey = 'confirm_${branchId}_$orderId';
    if (!_tryAcquireLock(opKey)) {
      throw StateError('An operation is already in progress for this order. Please wait.');
    }
    try {
      if (branchId.trim().isEmpty) {
        throw ArgumentError('Branch is required.');
      }
      if (orderId.trim().isEmpty) {
        throw ArgumentError('Bulk order ID is required.');
      }
      final now = TimeUtils.nowQatar();
      if (eventDate.isBefore(DateTime(now.year, now.month, now.day))) {
        throw ArgumentError('Past event orders cannot be confirmed.');
      }
      final bomResult = await _computeIngredientBom(
        lineItems,
        branchId,
        orderId: orderId,
        eventDate: eventDate,
      );
      final reservations = bomResult.reservations;
      final flatMap = bomResult.flatMap; // Only immediate (non-deferred) items
      final procurement = bomResult.procurement;

      final orderRef = _bulkOrdersRef(branchId).doc(orderId);
      final branchRef = _branchRef(branchId);

      await _db.runTransaction<void>((txn) async {
        final orderSnap = await txn.get(orderRef);
        if (!orderSnap.exists) {
          throw StateError('Bulk order no longer exists.');
        }
        final order = BulkOrder.fromFirestore(orderSnap);
        if (order.isConfirmed) return;
        if (order.isFulfilled) {
          throw StateError('This bulk order is already fulfilled.');
        }
        if (order.isCancelled) {
          throw StateError('Cancelled bulk orders cannot be confirmed.');
        }
        final branchSnap = await txn.get(branchRef);
        await _assertImmediateReservationsAvailableInTransaction(
          txn: txn,
          branchId: branchId,
          branchSnap: branchSnap,
          requested: flatMap,
        );

        final totalAmount =
            lineItems.fold<double>(0.0, (acc, item) => acc + item.subtotal);
        txn.update(orderRef, {
          'lineItems': lineItems.map((e) => e.toMap()).toList(),
          'totalAmount': totalAmount,
          'status': BulkOrderStatus.confirmed.firestoreValue,
          'confirmedAt': FieldValue.serverTimestamp(),
          'ingredientReservations': reservations.map((e) => e.toMap()).toList(),
          'procurementSchedule': procurement.map((e) => e.toMap()).toList(),
          'confirmationStatus': 'confirmed',
          'confirmationError': FieldValue.delete(),
          'lastUpdated': FieldValue.serverTimestamp(),
        });

        for (final entry in flatMap.entries) {
          txn.update(branchRef, {
            'bulkIngredientReservations.${entry.key}':
                FieldValue.increment(entry.value),
          });
        }
      });

      try {
        final snap = await _bulkOrdersRef(branchId).doc(orderId).get();
        if (snap.exists) {
          final updatedOrder = BulkOrder.fromFirestore(snap);
          await ReservationService().syncBulkOrderReservation(
            branchId: branchId,
            bulkOrderId: orderId,
            tableId: updatedOrder.tableId,
            tableName: updatedOrder.tableName,
            customerName: updatedOrder.customerName,
            customerPhone: updatedOrder.customerPhone,
            partySize: updatedOrder.partySize,
            eventDate: updatedOrder.eventDate,
            bulkOrderStatus: updatedOrder.status,
            createdBy: updatedOrder.createdBy,
          );
        }
      } catch (e) {
        debugPrint('Failed to sync reservation for bulk order $orderId on confirmation: $e');
      }

      return reservations;
    } finally {
      _releaseLock(opKey);
    }
  }

  Future<void> markConfirmationFailed({
    required String branchId,
    required String orderId,
    required Object error,
  }) async {
    if (branchId.trim().isEmpty || orderId.trim().isEmpty) return;
    await _bulkOrdersRef(branchId).doc(orderId).set({
      'confirmationStatus': 'failed',
      'confirmationError': error.toString(),
      'confirmationFailedAt': FieldValue.serverTimestamp(),
      'lastUpdated': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  // ── Cancel Bulk Order (Releases Ingredient Stock) ────────────────────────────

  Future<void> cancelBulkOrder({
    required String branchId,
    required String orderId,
    required List<BulkIngredientReservation> ingredientReservations,
    String? cancelledBy,
    String? reason,
  }) async {
    await _db.runTransaction((txn) async {
      final orderRef = _bulkOrdersRef(branchId).doc(orderId);
      final branchRef = _branchRef(branchId);

      final orderSnap = await txn.get(orderRef);
      final branchSnap = await txn.get(branchRef);
      if (!orderSnap.exists) {
        throw StateError('Bulk order no longer exists.');
      }
      final order = BulkOrder.fromFirestore(orderSnap);
      if (order.isCancelled) return;
      if (order.isFulfilled) {
        throw StateError('Fulfilled bulk orders cannot be cancelled directly from the event panel. Cancel the associated kitchen/POS ticket instead.');
      }

      // PRE-READ all menu items referenced in line items before ANY writes
      // to strictly satisfy Firestore requirement: all reads must precede writes.
      final menuItemSnaps = <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final line in order.lineItems) {
        if (line.menuItemId.isNotEmpty && !menuItemSnaps.containsKey(line.menuItemId)) {
          menuItemSnaps[line.menuItemId] = await txn.get(
            _db.collection(_menuItemsCollection).doc(line.menuItemId),
          );
        }
      }

      // Only release immediate (non-deferred) reservations — deferred items
      // were never locked in branch stock. Prefer the live document value so
      // stale UI snapshots cannot double-release the wrong quantities.
      final liveReservations = order.ingredientReservations.isNotEmpty
          ? order.ingredientReservations
          : ingredientReservations;
      final immediateReservations =
          liveReservations.where((r) => !r.isDeferred).toList();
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
        final newValue = double.parse((current - res.totalQty).clamp(0.0, double.infinity).toStringAsFixed(4));
        updates['bulkIngredientReservations.${res.ingredientId}'] = newValue;
      }

      if (updates.isNotEmpty) {
        txn.update(branchRef, updates);
      }

      final now = TimeUtils.nowQatar();
      final actor = cancelledBy?.trim().isNotEmpty == true ? cancelledBy!.trim() : 'Staff';
      final cancelReason = reason?.trim().isNotEmpty == true ? reason!.trim() : 'Cancelled from Bulk Order Panel';
      final hasDeposit = order.paidAmount > 0 || order.advanceDeposit > 0;

      txn.update(orderRef, {
        'status': BulkOrderStatus.cancelled.firestoreValue,
        'cancelledAt': FieldValue.serverTimestamp(),
        'cancelledBy': actor,
        'cancellationReason': cancelReason,
        'cancellationSource': 'bulk_panel',
        if (hasDeposit) ...{
          'refundRequired': true,
          'refundStatus': 'pending_refund',
        },
        'lastUpdated': FieldValue.serverTimestamp(),
        'auditTrail': FieldValue.arrayUnion([
          {
            'action': 'cancelled_from_bulk_panel',
            'by': actor,
            'reason': cancelReason,
            'at': Timestamp.fromDate(now),
          }
        ]),
      });

      // Release pre-made dish portions linked to this bulk order using preloaded snapshots
      for (final line in order.lineItems) {
        if (line.menuItemId.isNotEmpty) {
          await DishStockService.releaseBulkOrderPortions(
            txn,
            menuItemId: line.menuItemId,
            branchId: branchId,
            bulkOrderId: orderId,
            preloadedSnap: menuItemSnaps[line.menuItemId],
          );
        }
      }
    });

    try {
      final snap = await _bulkOrdersRef(branchId).doc(orderId).get();
      if (snap.exists) {
        final updatedOrder = BulkOrder.fromFirestore(snap);
        await ReservationService().syncBulkOrderReservation(
          branchId: branchId,
          bulkOrderId: orderId,
          tableId: updatedOrder.tableId,
          tableName: updatedOrder.tableName,
          customerName: updatedOrder.customerName,
          customerPhone: updatedOrder.customerPhone,
          partySize: updatedOrder.partySize,
          eventDate: updatedOrder.eventDate,
          bulkOrderStatus: updatedOrder.status,
          createdBy: updatedOrder.createdBy,
        );

        if (updatedOrder.tableId != null && updatedOrder.tableId!.isNotEmpty) {
          await ReservationService().completeSeatedReservationForTable(
            branchId: branchId,
            tableId: updatedOrder.tableId!,
            reservationId: orderId,
            actor: cancelledBy ?? 'Staff',
            reason: 'Bulk order cancelled: $reason',
          );
        }
      }
    } catch (e) {
      debugPrint('Failed to sync reservation for bulk order $orderId on cancellation: $e');
    }
  }

  /// Automatically called when a POS / KDS order linked to a bulk order is cancelled.
  /// Cascades cancellation to the parent bulk order document, releases any pre-made
  /// portions, ingredient reservations, frees reservation slot locks, and flags deposits for refund.
  Future<void> handleLinkedPosOrderCancellation({
    required String branchId,
    required String bulkOrderId,
    required String posOrderId,
    String? actor,
    String? reason,
    String source = 'kds',
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanBulkOrderId = bulkOrderId.trim();
    if (cleanBranchId.isEmpty || cleanBulkOrderId.isEmpty) return;

    try {
      final orderRef = _bulkOrdersRef(cleanBranchId).doc(cleanBulkOrderId);
      final branchRef = _branchRef(cleanBranchId);

      await _db.runTransaction((txn) async {
        final orderSnap = await txn.get(orderRef);
        final branchSnap = await txn.get(branchRef);
        if (!orderSnap.exists) return;

        final order = BulkOrder.fromFirestore(orderSnap);
        if (order.isCancelled) return;

        // PRE-READ all menu items referenced in line items before ANY writes
        // to strictly satisfy Firestore requirement: all reads must precede writes.
        final menuItemSnaps = <String, DocumentSnapshot<Map<String, dynamic>>>{};
        for (final line in order.lineItems) {
          if (line.menuItemId.isNotEmpty && !menuItemSnaps.containsKey(line.menuItemId)) {
            menuItemSnaps[line.menuItemId] = await txn.get(
              _db.collection(_menuItemsCollection).doc(line.menuItemId),
            );
          }
        }

        // Only release immediate ingredient reservations if NOT already fulfilled!
        // When an order was fulfilled into a POS order, its reservations were already released.
        if (!order.isFulfilled) {
          final immediateReservations =
              order.ingredientReservations.where((r) => !r.isDeferred).toList();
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
            final newValue = double.parse((current - res.totalQty).clamp(0.0, double.infinity).toStringAsFixed(4));
            updates['bulkIngredientReservations.${res.ingredientId}'] = newValue;
          }

          if (updates.isNotEmpty) {
            txn.update(branchRef, updates);
          }
        }

        final now = TimeUtils.nowQatar();
        final effectiveActor =
            actor?.trim().isNotEmpty == true ? actor!.trim() : 'Kitchen Staff';
        final effectiveReason = reason?.trim().isNotEmpty == true
            ? reason!.trim()
            : 'Cancelled from Kitchen Display';
        final hasDeposit = order.paidAmount > 0 || order.advanceDeposit > 0;

        txn.update(orderRef, {
          'status': BulkOrderStatus.cancelled.firestoreValue,
          'cancelledAt': FieldValue.serverTimestamp(),
          'cancelledBy': effectiveActor,
          'cancellationReason': effectiveReason,
          'cancellationSource': source,
          if (hasDeposit) ...{
            'refundRequired': true,
            'refundStatus': 'pending_refund',
          },
          'lastUpdated': FieldValue.serverTimestamp(),
          'auditTrail': FieldValue.arrayUnion([
            {
              'action': 'cancelled_from_$source',
              'by': effectiveActor,
              'reason': effectiveReason,
              'posOrderId': posOrderId,
              'at': Timestamp.fromDate(now),
            }
          ]),
        });

        // Release any pre-made dish portions linked to this bulk order using preloaded snapshots
        for (final line in order.lineItems) {
          if (line.menuItemId.isNotEmpty) {
            await DishStockService.releaseBulkOrderPortions(
              txn,
              menuItemId: line.menuItemId,
              branchId: cleanBranchId,
              bulkOrderId: cleanBulkOrderId,
              preloadedSnap: menuItemSnaps[line.menuItemId],
            );
          }
        }
      });

      // Synchronize linked table reservation document and release 24h slot locks
      final snap =
          await _bulkOrdersRef(cleanBranchId).doc(cleanBulkOrderId).get();
      if (snap.exists) {
        final updatedOrder = BulkOrder.fromFirestore(snap);
        await ReservationService().syncBulkOrderReservation(
          branchId: cleanBranchId,
          bulkOrderId: cleanBulkOrderId,
          tableId: updatedOrder.tableId,
          tableName: updatedOrder.tableName,
          customerName: updatedOrder.customerName,
          customerPhone: updatedOrder.customerPhone,
          partySize: updatedOrder.partySize,
          eventDate: updatedOrder.eventDate,
          bulkOrderStatus: BulkOrderStatus.cancelled,
          createdBy: updatedOrder.createdBy,
        );

        if (updatedOrder.tableId != null &&
            updatedOrder.tableId!.isNotEmpty) {
          await ReservationService().completeSeatedReservationForTable(
            branchId: cleanBranchId,
            tableId: updatedOrder.tableId!,
            reservationId: cleanBulkOrderId,
            actor: actor ?? 'Kitchen Staff',
            reason: 'Bulk order cancelled from $source: $reason',
          );
        }
      }
    } catch (e, stackTrace) {
      debugPrint(
          'BulkOrderService: handleLinkedPosOrderCancellation failed non-fatally: $e');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  // ── Fulfill Bulk Order (Convert to POS Order) ────────────────────────────────

  /// Marks a confirmed bulk order as fulfilled and links it to the POS order.
  /// Ingredient quantities will be deducted by InventoryService when the POS
  /// order completes — so we only release the reservation here.
  Future<Map<String, dynamic>> fulfillBulkOrder({
    required String branchId,
    required String orderId,
    Map<String, dynamic>? payment,
    Map<String, dynamic>? provider,
  }) async {
    if (branchId.trim().isEmpty) {
      throw ArgumentError('Branch is required.');
    }
    if (orderId.trim().isEmpty) {
      throw ArgumentError('Bulk order ID is required.');
    }
    if (provider != null && provider.isNotEmpty) {
      debugPrint(
          'BulkOrderService: provider data ignored for POS tender flow.');
    }

    final orderRef = _bulkOrdersRef(branchId).doc(orderId);
    final snap = await orderRef.get();
    if (!snap.exists) {
      throw StateError('Bulk order no longer exists.');
    }
    final bulkOrder = BulkOrder.fromFirestore(snap);
    if (bulkOrder.isFulfilled) {
      return {
        'orderId': bulkOrder.fulfilledOrderId,
        'alreadyHandled': true,
      };
    }
    if (bulkOrder.isCancelled) {
      throw StateError('Cancelled bulk orders cannot be fulfilled.');
    }
    if (!bulkOrder.isConfirmed) {
      throw StateError('Only confirmed bulk orders can be fulfilled.');
    }

    final items = bulkOrder.lineItems
        .map((line) => {
              'productId': line.menuItemId,
              'menuItemId': line.menuItemId,
              'itemId': line.menuItemId,
              'name': line.menuItemName,
              'categoryName': line.categoryName,
              'price': line.unitPrice,
              'quantity': line.quantity,
              'total': line.subtotal,
              if (line.notes != null && line.notes!.isNotEmpty)
                'notes': line.notes,
            })
        .toList(growable: false);
    final alreadyPaid = double.parse(bulkOrder.paidAmount.toStringAsFixed(2));
    final balanceDue = double.parse(
      (bulkOrder.totalAmount - alreadyPaid)
          .clamp(0.0, double.infinity)
          .toStringAsFixed(2),
    );
    final operationId =
        'bulk_fulfill_${branchId}_${orderId}_${DateTime.now().microsecondsSinceEpoch}';
    final actor = PosMutationActor.current(fallbackId: bulkOrder.createdBy);
    final isDineIn = bulkOrder.tableId != null && bulkOrder.tableId!.isNotEmpty;
    final orderTypeValue = isDineIn ? AppConstants.orderTypeDineIn : AppConstants.orderTypeTakeaway;
    final posResult = await PosFirestoreMutationService.instance.submitOrder(
      orderData: {
        'branchIds': <String>[branchId],
        'Order_type': orderTypeValue,
        'orderType': orderTypeValue,
        if (isDineIn) ...{
          'tableId': bulkOrder.tableId,
          'tableName': bulkOrder.tableName ?? '',
        },
        'source': AppConstants.orderSourcePos,
        'orderSource': AppConstants.orderSourcePos,
        'status': AppConstants.statusPending,
        'items': items,
        'customerName': bulkOrder.customerName,
        if (bulkOrder.customerPhone != null)
          'customerPhone': bulkOrder.customerPhone,
        if (bulkOrder.notes != null) 'notes': bulkOrder.notes,
        'subtotal': bulkOrder.totalAmount,
        'discount': 0,
        'discountPercent': 0,
        'totalAmount': bulkOrder.totalAmount,
        'advanceDeposit': bulkOrder.advanceDeposit,
        'paidAmount': alreadyPaid,
        'amountPaid': alreadyPaid,
        'balanceDue': balanceDue,
        'paymentStatus': _paymentStatusFor(
          totalAmount: bulkOrder.totalAmount,
          paidAmount: alreadyPaid,
        ),
        'paymentHistory': bulkOrder.paymentHistory
            .map((payment) => Map<String, dynamic>.from(payment))
            .toList(growable: false),
        if (alreadyPaid >= bulkOrder.totalAmount - 0.01) 'isPaid': true,
        'itemCount': items.fold<int>(
          0,
          (runningCount, item) =>
              runningCount + ((item['quantity'] as num?)?.toInt() ?? 1),
        ),
        'bulkOrderId': orderId,
        'eventName': bulkOrder.eventName,
        'eventDate': Timestamp.fromDate(bulkOrder.eventDate),
        'scheduledFor': Timestamp.fromDate(bulkOrder.eventDate),
      },
      branchId: branchId,
      operationId: operationId,
      actor: actor,
      existingOrderIds: ['bulk_$orderId'],
    );

    if (payment != null && payment.isNotEmpty) {
      final tender = _paymentFromMap(payment);
      if (tender.appliedAmount > 0) {
        await PosFirestoreMutationService.instance.finalizePayment(
          orderIds: <String>[posResult.orderId],
          payment: tender,
          operationId:
              'bulkpay_${branchId}_${orderId}_${DateTime.now().microsecondsSinceEpoch}',
          actor: actor,
        );
      }
    }

    final branchRef = _db.collection(_branchCollection).doc(branchId);
    await _db.runTransaction((txn) async {
      final liveSnap = await txn.get(orderRef);
      final branchSnap = await txn.get(branchRef);
      if (!liveSnap.exists) return;
      final live = BulkOrder.fromFirestore(liveSnap);
      if (live.isFulfilled) return;

      final branchData = branchSnap.data() ?? <String, dynamic>{};
      final rawRes = branchData['bulkIngredientReservations'];
      final currentRes = (rawRes is Map)
          ? rawRes
              .cast<String, dynamic>()
              .map((k, v) => MapEntry(k, _safeDouble(v)))
          : <String, double>{};

      final branchUpdates = <String, dynamic>{};
      for (final reservation in live.immediateReservations) {
        if (reservation.totalQty <= 0) continue;
        final current = currentRes[reservation.ingredientId] ?? 0.0;
        final newVal = double.parse(
          (current - reservation.totalQty).clamp(0.0, double.infinity).toStringAsFixed(4),
        );
        branchUpdates['bulkIngredientReservations.${reservation.ingredientId}'] = newVal;
      }

      final updates = <String, dynamic>{
        'status': BulkOrderStatus.fulfilled.firestoreValue,
        'fulfilledAt': FieldValue.serverTimestamp(),
        'fulfilledOrderId': posResult.orderId,
        'lastUpdated': FieldValue.serverTimestamp(),
      };
      txn.update(orderRef, updates);
      if (branchUpdates.isNotEmpty) {
        txn.update(branchRef, branchUpdates);
      }
    });

    // Deduct ingredient stock for the POS order
    unawaited(
      InventoryService().deductForOrder(
        orderId: posResult.orderId,
        branchIds: [branchId],
        recordedBy: bulkOrder.createdBy,
      ).catchError((e, stack) {
        debugPrint('❌ BulkOrder fulfillment inventory deduction failed: $e\n$stack');
      }),
    );

    try {
      final snap = await _bulkOrdersRef(branchId).doc(orderId).get();
      if (snap.exists) {
        final updatedOrder = BulkOrder.fromFirestore(snap);
        await ReservationService().syncBulkOrderReservation(
          branchId: branchId,
          bulkOrderId: orderId,
          tableId: updatedOrder.tableId,
          tableName: updatedOrder.tableName,
          customerName: updatedOrder.customerName,
          customerPhone: updatedOrder.customerPhone,
          partySize: updatedOrder.partySize,
          eventDate: updatedOrder.eventDate,
          bulkOrderStatus: updatedOrder.status,
          createdBy: updatedOrder.createdBy,
        );
      }
    } catch (e) {
      debugPrint('Failed to sync reservation for bulk order $orderId on fulfillment: $e');
    }

    return {
      'orderId': posResult.orderId,
      'bulkOrderId': orderId,
    };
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
    final opKey = 'update_${branchId}_$orderId';
    if (!_tryAcquireLock(opKey)) {
      throw StateError(
          'An update operation is already in progress for this order. Please wait.');
    }
    try {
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
      if (advanceDeposit > totalAmount + 0.01) {
        throw ArgumentError('Advance deposit cannot exceed the event total.');
      }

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
        await _assertImmediateReservationsAvailable(
          branchId: branchId,
          requested: newFlatMap,
          oldReservations: oldReservations,
        );
      }

      // Atomically: release old immediate reservations + apply new immediate ones
      await _db.runTransaction((txn) async {
        final orderRef = _bulkOrdersRef(branchId).doc(orderId);
        final branchRef = _branchRef(branchId);
        final reservationUpdates = <String, dynamic>{};
        final orderSnap = await txn.get(orderRef);
        if (!orderSnap.exists) {
          throw StateError('Bulk order no longer exists.');
        }
        final liveOrder = BulkOrder.fromFirestore(orderSnap);
        if (liveOrder.isFulfilled || liveOrder.isCancelled) {
          throw StateError(
              'Fulfilled or cancelled bulk orders cannot be edited.');
        }

        if (isConfirmed) {
          final branchSnap = await txn.get(branchRef);
          if (_reservationFingerprint(liveOrder.ingredientReservations) !=
              _reservationFingerprint(oldReservations)) {
            throw StateError(
              'This bulk order changed on another device. Refresh and try again.',
            );
          }
          await _assertImmediateReservationsAvailableInTransaction(
            txn: txn,
            branchId: branchId,
            branchSnap: branchSnap,
            requested: newFlatMap,
            oldReservations: liveOrder.ingredientReservations,
          );
          final branchData = branchSnap.data() ?? {};
          final rawRes = branchData['bulkIngredientReservations'];
          final currentRes = (rawRes is Map)
              ? rawRes
                  .cast<String, dynamic>()
                  .map((k, v) => MapEntry(k, _safeDouble(v)))
              : <String, double>{};

          // Decrement live old immediate reservations first (clamped to 0).
          for (final res
              in liveOrder.ingredientReservations.where((r) => !r.isDeferred)) {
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
          'advanceDeposit':
              liveOrder.isConfirmed ? liveOrder.advanceDeposit : advanceDeposit,
          'paidAmount':
              liveOrder.isConfirmed ? liveOrder.paidAmount : advanceDeposit,
          'balanceDue': double.parse(
            (totalAmount -
                    (liveOrder.isConfirmed
                        ? liveOrder.paidAmount
                        : advanceDeposit))
                .clamp(0.0, double.infinity)
                .toStringAsFixed(2),
          ),
          'paymentStatus': _paymentStatusFor(
            totalAmount: totalAmount,
            paidAmount:
                liveOrder.isConfirmed ? liveOrder.paidAmount : advanceDeposit,
          ),
          'ingredientReservations':
              newReservations.map((e) => e.toMap()).toList(),
          'procurementSchedule': newProcurement.map((e) => e.toMap()).toList(),
          'lastUpdated': FieldValue.serverTimestamp(),
        });

        if (reservationUpdates.isNotEmpty) {
          txn.update(branchRef, reservationUpdates);
        }
      });

      try {
        final snap = await _bulkOrdersRef(branchId).doc(orderId).get();
        if (snap.exists) {
          final updatedOrder = BulkOrder.fromFirestore(snap);
          await ReservationService().syncBulkOrderReservation(
            branchId: branchId,
            bulkOrderId: orderId,
            tableId: updatedOrder.tableId,
            tableName: updatedOrder.tableName,
            customerName: updatedOrder.customerName,
            customerPhone: updatedOrder.customerPhone,
            partySize: updatedOrder.partySize,
            eventDate: updatedOrder.eventDate,
            bulkOrderStatus: updatedOrder.status,
            createdBy: updatedOrder.createdBy,
          );
        }
      } catch (e) {
        debugPrint('Failed to sync reservation for bulk order $orderId on update: $e');
      }

      return newReservations;
    } finally {
      _releaseLock(opKey);
    }
  }

  // ── Update Advance Deposit ───────────────────────────────────────────────────

  Future<void> updateAdvanceDeposit({
    required String branchId,
    required String orderId,
    required double amount,
  }) async {
    if (!amount.isFinite || amount < 0) {
      throw ArgumentError('Advance deposit must be a valid positive amount.');
    }
    await _db.runTransaction((txn) async {
      final ref = _bulkOrdersRef(branchId).doc(orderId);
      final snap = await txn.get(ref);
      if (!snap.exists) throw StateError('Bulk order no longer exists.');
      final order = BulkOrder.fromFirestore(snap);
      if (order.isCancelled || order.isFulfilled) {
        throw StateError(
            'Cannot edit deposit after cancellation or fulfillment.');
      }
      if (amount > order.totalAmount + 0.01) {
        throw ArgumentError('Advance deposit cannot exceed the event total.');
      }
      final newPaidAmount = order.paidAmount > amount ? order.paidAmount : amount;
      txn.update(ref, {
        'advanceDeposit': double.parse(amount.toStringAsFixed(2)),
        'paidAmount': double.parse(newPaidAmount.toStringAsFixed(2)),
        'balanceDue': double.parse(
          (order.totalAmount - newPaidAmount)
              .clamp(0.0, double.infinity)
              .toStringAsFixed(2),
        ),
        'paymentStatus': amount <= 0
            ? 'unpaid'
            : amount >= order.totalAmount
                ? 'paid'
                : 'partial',
        'depositAdjustedAt': FieldValue.serverTimestamp(),
        'lastUpdated': FieldValue.serverTimestamp(),
      });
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

  // ── Past-Due Reservation Review Count ───────────────────────────────────────

  /// Counts confirmed bulk orders whose event date has passed.
  /// Production orders are never auto-cancelled here; managers must explicitly
  /// fulfill or cancel them from the UI.
  Future<int> countExpiredReservations(String branchId) async {
    final now = TimeUtils.nowQatar();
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
          released++;
        }
      }
      return released;
    } catch (e) {
      debugPrint('BulkOrderService: countExpiredReservations error: $e');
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
      if (!order.isConfirmed) {
        throw StateError('Only confirmed bulk orders can be procured.');
      }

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
            procuredAt: TimeUtils.nowQatar(),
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

  // ── Reservation Audit & Unlock Recovery Engine ────────────────────────────────

  /// Audits branch ingredient reservations against true ground-truth derived
  /// from active confirmed bulk orders AND pending stock transfers.
  Future<Map<String, dynamic>> auditBranchReservations(String branchId) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) {
      throw ArgumentError('Branch ID is required.');
    }

    final branchSnap = await _branchRef(cleanBranchId).get();
    final rawBranchRes = branchSnap.data()?['bulkIngredientReservations'];
    final currentStored = (rawBranchRes is Map)
        ? rawBranchRes
            .cast<String, dynamic>()
            .map((k, v) => MapEntry(k, _safeDouble(v)))
        : <String, double>{};

    final confirmedOrdersSnap = await _bulkOrdersRef(cleanBranchId)
        .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
        .get();

    final calculatedGroundTruth = <String, double>{};
    final orderSummaries = <Map<String, dynamic>>[];

    for (final doc in confirmedOrdersSnap.docs) {
      final order = BulkOrder.fromFirestore(doc);
      if (!order.isConfirmed) continue;

      final immediateRes = order.immediateReservations;
      orderSummaries.add({
        'id': order.id,
        'eventName': order.eventName,
        'customerName': order.customerName,
        'eventDate': order.eventDate,
        'eventDateDisplay': order.eventDateDisplay,
        'daysUntilEvent': order.daysUntilEvent,
        'needsManagerReview': order.needsManagerReview,
        'advanceDeposit': order.advanceDeposit,
        'totalAmount': order.totalAmount,
        'reservations': immediateRes
            .map((r) => {
                  'ingredientId': r.ingredientId,
                  'ingredientName': r.ingredientName,
                  'qty': r.totalQty,
                  'unit': r.unit,
                })
            .toList(),
      });

      for (final r in immediateRes) {
        if (r.ingredientId.isEmpty || r.totalQty <= 0) continue;
        calculatedGroundTruth.update(
          r.ingredientId,
          (val) => double.parse((val + r.totalQty).toStringAsFixed(4)),
          ifAbsent: () => double.parse(r.totalQty.toStringAsFixed(4)),
        );
      }
    }

    // Ground-truth pending transfer reservations from canonical 'stock_transfers' collection
    final pendingTransfersSnap = await _db
        .collection(AppConstants.collectionStockTransfers)
        .where('sourceBranchId', isEqualTo: cleanBranchId)
        .where('status', isEqualTo: AppConstants.transferStatusPending)
        .get();

    final groundTruthTransferReservations = <String, double>{};
    for (final doc in pendingTransfersSnap.docs) {
      final data = doc.data();
      final items = data['items'];
      if (items is List) {
        for (final item in items) {
          if (item is! Map) continue;
          final itemType =
              (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
          if (itemType != AppConstants.transferItemTypeIngredient &&
              !item.containsKey('ingredientId')) {
            continue;
          }
          final ingId = (item['ingredientId'] ?? '').toString().trim();
          final qty = _safeDouble(item['quantity']);
          if (ingId.isNotEmpty && qty > 0) {
            groundTruthTransferReservations.update(
              ingId,
              (v) => double.parse((v + qty).toStringAsFixed(4)),
              ifAbsent: () => double.parse(qty.toStringAsFixed(4)),
            );
          }
        }
      }
    }

    // Audit Ingredient document-level branchReservedStocks against pending transfers
    final ingredientsSnap = await _db
        .collection(_ingredientsCollection)
        .where('branchIds', arrayContains: cleanBranchId)
        .get();

    final ingDocReservations = <String, Map<String, dynamic>>{};
    final ingDocDiscrepancies = <String, Map<String, dynamic>>{};
    for (final doc in ingredientsSnap.docs) {
      final data = doc.data();
      final name = (data['name'] ?? doc.id).toString();
      final unit = (data['unit'] ?? '').toString();
      final rawReserved = (data['branchReservedStocks'] as Map?) ?? {};
      final double val = _safeDouble(rawReserved[cleanBranchId]);
      final double targetTransfer = groundTruthTransferReservations[doc.id] ?? 0.0;

      if (val > 0) {
        ingDocReservations[doc.id] = {
          'id': doc.id,
          'name': name,
          'unit': unit,
          'reservedStock': val,
          'expectedTransferReserved': targetTransfer,
        };
      }

      if ((val - targetTransfer).abs() > 0.0001) {
        ingDocDiscrepancies[doc.id] = {
          'id': doc.id,
          'name': name,
          'unit': unit,
          'storedDocReserved': val,
          'expectedTransferReserved': targetTransfer,
          'discrepancy': val - targetTransfer,
          'isPhantom': val > targetTransfer,
        };
      }
    }

    final mismatches = <String, Map<String, dynamic>>{};
    final allKeys = {...currentStored.keys, ...calculatedGroundTruth.keys};
    for (final key in allKeys) {
      final stored = currentStored[key] ?? 0.0;
      final calculated = calculatedGroundTruth[key] ?? 0.0;
      if ((stored - calculated).abs() > 0.0001) {
        mismatches[key] = {
          'storedInBranch': stored,
          'trueGroundTruth': calculated,
          'discrepancy': stored - calculated,
          'isPhantomLock': stored > calculated,
        };
      }
    }

    final hasDiscrepancy = mismatches.isNotEmpty || ingDocDiscrepancies.isNotEmpty;

    return {
      'storedInBranch': currentStored,
      'calculatedGroundTruth': calculatedGroundTruth,
      'mismatches': mismatches,
      'hasDiscrepancy': hasDiscrepancy,
      'confirmedOrders': orderSummaries,
      'totalConfirmedOrders': orderSummaries.length,
      'ingDocReservations': ingDocReservations,
      'ingDocDiscrepancies': ingDocDiscrepancies,
    };
  }

  /// Transaction-safe master recalculation of all system ingredient reservations for a branch.
  /// 1. Scans active confirmed bulk orders and overwrites `Branch.bulkIngredientReservations`.
  /// 2. Scans pending transfers from `stock_transfers` and updates `Ingredients.branchReservedStocks.$branchId`.
  /// 3. Releases orphan pre-made dish portions on `menu_items`.
  /// 4. Cleans any orphan/phantom reserved numbers on ingredient documents via chunked batches.
  Future<Map<String, dynamic>> recalculateBranchReservations(String branchId) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) {
      throw ArgumentError('Branch ID is required.');
    }

    final opKey = 'recalculate_$cleanBranchId';
    if (!_tryAcquireLock(opKey)) {
      debugPrint('BulkOrderService: recalculateBranchReservations already running for $cleanBranchId');
      return {
        'scannedOrders': 0,
        'cleanedIngredientDocsCount': 0,
        'reservedIngredientsCount': 0,
        'skipped': true,
      };
    }

    try {
      // 1. Calculate ground-truth bulk order reservations
      final confirmedOrdersSnap = await _bulkOrdersRef(cleanBranchId)
          .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
          .get();

      final groundTruthBulkReservations = <String, double>{};
      final activeBulkOrderIds = <String>{};
      int scannedCount = 0;

      for (final doc in confirmedOrdersSnap.docs) {
        final order = BulkOrder.fromFirestore(doc);
        if (!order.isConfirmed) continue;
        scannedCount++;
        activeBulkOrderIds.add(order.id);

        for (final reservation in order.immediateReservations) {
          if (reservation.ingredientId.isEmpty || reservation.totalQty <= 0) continue;
          groundTruthBulkReservations.update(
            reservation.ingredientId,
            (val) => double.parse((val + reservation.totalQty).toStringAsFixed(4)),
            ifAbsent: () => double.parse(reservation.totalQty.toStringAsFixed(4)),
          );
        }
      }

      // 2. Calculate ground-truth pending transfer reservations from canonical 'stock_transfers'
      final pendingTransfersSnap = await _db
          .collection(AppConstants.collectionStockTransfers)
          .where('sourceBranchId', isEqualTo: cleanBranchId)
          .where('status', isEqualTo: AppConstants.transferStatusPending)
          .get();

      final groundTruthTransferReservations = <String, double>{};
      for (final doc in pendingTransfersSnap.docs) {
        final data = doc.data();
        final items = data['items'];
        if (items is List) {
          for (final item in items) {
            if (item is! Map) continue;
            final itemType =
                (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
            if (itemType != AppConstants.transferItemTypeIngredient &&
                !item.containsKey('ingredientId')) {
              continue;
            }
            final ingId = (item['ingredientId'] ?? '').toString().trim();
            final qty = _safeDouble(item['quantity']);
            if (ingId.isNotEmpty && qty > 0) {
              groundTruthTransferReservations.update(
                ingId,
                (v) => double.parse((v + qty).toStringAsFixed(4)),
                ifAbsent: () => double.parse(qty.toStringAsFixed(4)),
              );
            }
          }
        }
      }

      // 3. Release any orphan pre-made dish portions on menu_items
      await DishStockService.releaseBulkOrderPortionsForBranch(
        branchId: cleanBranchId,
        activeBulkOrderIds: activeBulkOrderIds,
      );

      // 4. Update Branch document bulkIngredientReservations
      final branchRef = _branchRef(cleanBranchId);
      await _db.runTransaction((txn) async {
        final branchSnap = await txn.get(branchRef);
        if (branchSnap.exists) {
          txn.update(branchRef, {
            'bulkIngredientReservations': groundTruthBulkReservations,
            'lastReservationSyncAt': FieldValue.serverTimestamp(),
          });
        }
      });

      // 5. Update Ingredients documents branchReservedStocks using chunked batch commits
      final ingredientsSnap = await _db
          .collection(_ingredientsCollection)
          .where('branchIds', arrayContains: cleanBranchId)
          .get();

      final updateOps = <void Function(WriteBatch batch)>[];
      for (final doc in ingredientsSnap.docs) {
        final data = doc.data();
        final Map rawReservedMap = (data['branchReservedStocks'] as Map?) ?? {};
        final double currentReserved = _safeDouble(rawReservedMap[cleanBranchId]);
        final double targetReserved = groundTruthTransferReservations[doc.id] ?? 0.0;

        if ((currentReserved - targetReserved).abs() > 0.0001) {
          updateOps.add((batch) {
            batch.update(doc.reference, {
              'branchReservedStocks.$cleanBranchId': targetReserved,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          });
        }
      }

      if (updateOps.isNotEmpty) {
        await _commitBatchChunks(updateOps);
      }

      await _logReservationAuditRecord(
        branchId: cleanBranchId,
        action: 'recalculate_and_sync',
        actor: 'Staff / Admin',
        details: {
          'scannedConfirmedOrders': scannedCount,
          'cleanedIngredientDocsCount': updateOps.length,
          'bulkReservationsCount': groundTruthBulkReservations.length,
          'transferReservationsCount': groundTruthTransferReservations.length,
        },
      );

      return {
        'scannedOrders': scannedCount,
        'pendingTransfersCount': pendingTransfersSnap.docs.length,
        'reservedIngredientsCount': groundTruthBulkReservations.length,
        'cleanedIngredientDocsCount': updateOps.length,
        'reservations': groundTruthBulkReservations,
        'transferReservations': groundTruthTransferReservations,
      };
    } finally {
      _releaseLock(opKey);
    }
  }

  /// Nuclear Option: Force clears ALL system bulk order ingredient and dish reservations for a branch to 0.0.
  /// 1. Cancels active confirmed bulk orders with audit reason so they do not immediately resurrect on next sync.
  /// 2. Releases all pre-made dish portions from menu_items.
  /// 3. Clears `Branch.bulkIngredientReservations` to `{}`.
  /// 4. Synchronizes `Ingredients.branchReservedStocks.$branchId` to pending transfers only (clearing orphan locks while preserving CK transfers).
  Future<int> forceClearAllSystemReservations(String branchId) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return 0;

    final opKey = 'force_clear_$cleanBranchId';
    if (!_tryAcquireLock(opKey)) {
      debugPrint('BulkOrderService: forceClearAllSystemReservations already running for $cleanBranchId');
      return 0;
    }

    try {
      // 1. Cancel active confirmed bulk orders to prevent them from immediately re-locking on next auto-sanitize
      final confirmedSnap = await _bulkOrdersRef(cleanBranchId)
          .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
          .get();

      for (final doc in confirmedSnap.docs) {
        try {
          final order = BulkOrder.fromFirestore(doc);
          await cancelBulkOrder(
            branchId: cleanBranchId,
            orderId: order.id,
            ingredientReservations: order.ingredientReservations,
            cancelledBy: 'Admin',
            reason: 'Emergency force reset of all branch reservations',
          );
        } catch (e) {
          debugPrint('BulkOrderService: forceClear error cancelling order ${doc.id}: $e');
        }
      }

      // 2. Release all pre-made dish portions across all menu items for this branch
      await DishStockService.releaseBulkOrderPortionsForBranch(
        branchId: cleanBranchId,
      );

      // 3. Reset Branch doc bulkIngredientReservations
      final branchRef = _branchRef(cleanBranchId);
      await _db.runTransaction((txn) async {
        final snap = await txn.get(branchRef);
        if (snap.exists) {
          txn.update(branchRef, {
            'bulkIngredientReservations': <String, double>{},
            'lastReservationSyncAt': FieldValue.serverTimestamp(),
          });
        }
      });

      // 4. Preserve real pending transfers from 'stock_transfers'
      final pendingTransfersSnap = await _db
          .collection(AppConstants.collectionStockTransfers)
          .where('sourceBranchId', isEqualTo: cleanBranchId)
          .where('status', isEqualTo: AppConstants.transferStatusPending)
          .get();

      final groundTruthTransferReservations = <String, double>{};
      for (final doc in pendingTransfersSnap.docs) {
        final data = doc.data();
        final items = data['items'];
        if (items is List) {
          for (final item in items) {
            if (item is! Map) continue;
            final itemType =
                (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
            if (itemType != AppConstants.transferItemTypeIngredient &&
                !item.containsKey('ingredientId')) {
              continue;
            }
            final ingId = (item['ingredientId'] ?? '').toString().trim();
            final qty = _safeDouble(item['quantity']);
            if (ingId.isNotEmpty && qty > 0) {
              groundTruthTransferReservations.update(
                ingId,
                (v) => double.parse((v + qty).toStringAsFixed(4)),
                ifAbsent: () => double.parse(qty.toStringAsFixed(4)),
              );
            }
          }
        }
      }

      // 5. Reset orphan branchReservedStocks on Ingredients using chunked batch commits
      final ingredientsSnap = await _db
          .collection(_ingredientsCollection)
          .where('branchIds', arrayContains: cleanBranchId)
          .get();

      final updateOps = <void Function(WriteBatch batch)>[];
      for (final doc in ingredientsSnap.docs) {
        final data = doc.data();
        final Map rawReservedMap = (data['branchReservedStocks'] as Map?) ?? {};
        final double currentReserved = _safeDouble(rawReservedMap[cleanBranchId]);
        final double targetReserved = groundTruthTransferReservations[doc.id] ?? 0.0;

        if ((currentReserved - targetReserved).abs() > 0.0001) {
          updateOps.add((batch) {
            batch.update(doc.reference, {
              'branchReservedStocks.$cleanBranchId': targetReserved,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          });
        }
      }

      if (updateOps.isNotEmpty) {
        await _commitBatchChunks(updateOps);
      }

      await _logReservationAuditRecord(
        branchId: cleanBranchId,
        action: 'force_clear_all_reservations',
        actor: 'Admin',
        details: {
          'cancelledConfirmedOrdersCount': confirmedSnap.docs.length,
          'cleanedIngredientDocsCount': updateOps.length,
          'activeTransfersPreservedCount': groundTruthTransferReservations.length,
        },
      );

      return updateOps.length;
    } finally {
      _releaseLock(opKey);
    }
  }

  /// Force unlocks ingredient reservations for a specific bulk order.
  /// Cancels the order, logs an audit trail entry, and rebuilds branch locks.
  Future<void> forceUnlockBulkOrder({
    required String branchId,
    required String bulkOrderId,
    required String unlockedBy,
    String? reason,
  }) async {
    final cleanBranchId = branchId.trim();
    final cleanOrderId = bulkOrderId.trim();
    if (cleanBranchId.isEmpty || cleanOrderId.isEmpty) {
      throw ArgumentError('Branch ID and Bulk Order ID are required.');
    }

    final opKey = 'force_unlock_${cleanBranchId}_$cleanOrderId';
    if (!_tryAcquireLock(opKey)) {
      throw StateError('An unlock operation is already in progress for this order.');
    }

    try {
      final orderRef = _bulkOrdersRef(cleanBranchId).doc(cleanOrderId);
      final snap = await orderRef.get();
      if (!snap.exists) {
        throw StateError('Bulk order no longer exists.');
      }
      final order = BulkOrder.fromFirestore(snap);

      await cancelBulkOrder(
        branchId: cleanBranchId,
        orderId: cleanOrderId,
        ingredientReservations: order.ingredientReservations,
        cancelledBy: unlockedBy,
        reason: reason ?? 'Admin force unlocked ingredient reservation',
      );

      // Guaranteed cleanup rebuild
      await recalculateBranchReservations(cleanBranchId);
    } finally {
      _releaseLock(opKey);
    }
  }

  /// Batch releases all stale confirmed bulk orders whose event date is past due.
  Future<int> releaseAllStalePastDueReservations({
    required String branchId,
    required String actor,
  }) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return 0;

    final opKey = 'release_stale_$cleanBranchId';
    if (!_tryAcquireLock(opKey)) {
      debugPrint('BulkOrderService: releaseAllStalePastDueReservations already running for $cleanBranchId');
      return 0;
    }

    try {
      final now = TimeUtils.nowQatar();
      final today = DateTime(now.year, now.month, now.day);

      final snap = await _bulkOrdersRef(cleanBranchId)
          .where('status', isEqualTo: BulkOrderStatus.confirmed.firestoreValue)
          .get();

      int releasedCount = 0;
      for (final doc in snap.docs) {
        final order = BulkOrder.fromFirestore(doc);
        final eventDay = DateTime(
          order.eventDate.year,
          order.eventDate.month,
          order.eventDate.day,
        );
        // Corrected comparison: release if event date is before today,
        // perfectly aligning with BulkOrder.needsManagerReview.
        if (eventDay.isBefore(today)) {
          try {
            await cancelBulkOrder(
              branchId: cleanBranchId,
              orderId: order.id,
              ingredientReservations: order.ingredientReservations,
              cancelledBy: actor,
              reason: 'Auto-released stale past-due bulk order reservation',
            );
            releasedCount++;
          } catch (e) {
            debugPrint('BulkOrderService: Error releasing stale order ${order.id}: $e');
          }
        }
      }

      if (releasedCount > 0) {
        await recalculateBranchReservations(cleanBranchId);
      }
      return releasedCount;
    } finally {
      _releaseLock(opKey);
    }
  }
}

PosPayment _paymentFromMap(Map<String, dynamic> payment) {
  final rawSplits = payment['payments'];
  final splits = rawSplits is Iterable
      ? rawSplits
          .whereType<Map>()
          .map((entry) => _paymentFromMap(Map<String, dynamic>.from(entry)))
          .toList(growable: false)
      : const <PosPayment>[];
  return PosPayment(
    method:
        payment['method']?.toString() ?? (splits.isEmpty ? 'cash' : 'split'),
    label: payment['label']?.toString(),
    amount: _safeDouble(payment['amount']),
    change: _safeDouble(payment['change']),
    appliedAmount: _safeDouble(payment['appliedAmount']),
    splits: splits,
    walletHoldId: payment['walletHoldId']?.toString().trim(),
    walletAccountId: payment['walletAccountId']?.toString().trim(),
    walletPoints: _safeIntOrNull(payment['walletPoints']),
    walletValueMinor: _safeIntOrNull(payment['walletValueMinor']),
    walletRateVersion: _safeIntOrNull(payment['walletRateVersion']),
  );
}

String _paymentStatusFor({
  required double totalAmount,
  required double paidAmount,
}) {
  if (paidAmount <= 0) return 'unpaid';
  if (paidAmount >= totalAmount - 0.01) return 'paid';
  return 'partial';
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
  final now = TimeUtils.nowQatar();
  final today = DateTime(now.year, now.month, now.day);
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
  if (lineItems.any((item) => item.unitPrice < 0 || !item.unitPrice.isFinite)) {
    throw ArgumentError('Every bulk order line must have a valid price.');
  }
  final totalAmount = lineItems.fold<double>(
      0.0, (runningTotal, item) => runningTotal + item.subtotal);
  if (!totalAmount.isFinite || totalAmount < 0) {
    throw ArgumentError('Bulk order total is invalid.');
  }
  if (advanceDeposit < 0) {
    throw ArgumentError('Advance deposit cannot be negative.');
  }
  if (advanceDeposit > totalAmount + 0.01) {
    throw ArgumentError('Advance deposit cannot exceed the event total.');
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
