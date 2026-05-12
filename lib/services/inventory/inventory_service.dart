import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../ingredients/ingredient_service.dart';
import '../ingredients/ingredient_usage_history_service.dart';
import 'offline_inventory_queue.dart';

import '../pos/bulk_order_service.dart';
import 'package:rxdart/rxdart.dart';

class InventoryService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final IngredientService _ingredientService = IngredientService();
  final IngredientUsageHistoryService _usageHistoryService =
      IngredientUsageHistoryService();
  final BulkOrderService _bulkOrderService = BulkOrderService();

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _db.collection(AppConstants.collectionIngredients);

  CollectionReference<Map<String, dynamic>> get _movementsCol =>
      _db.collection(AppConstants.collectionStockMovements);

  CollectionReference<Map<String, dynamic>> get _recipesCol =>
      _db.collection(AppConstants.collectionRecipes);

  Stream<List<IngredientModel>> streamIngredients(List<String> branchIds,
      {bool isSuperAdmin = false}) {
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();

    Query<Map<String, dynamic>> q =
        _ingredientsCol.where('isActive', isEqualTo: true);

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        q = q.where('branchIds', arrayContains: branchIds.first);
      } else if (branchIds.length <= 10) {
        q = q.where('branchIds', arrayContainsAny: branchIds);
      }
    }

    final ingredientsStream = q.snapshots().map((snap) {
      final list =
          snap.docs.map((d) => IngredientModel.fromFirestore(d)).toList();

      // Client-side filtering for large branch lists
      List<IngredientModel> filtered = list;
      if (branchIds.length > 10) {
        filtered = list
            .where((i) => i.branchIds.any((bid) => branchIds.contains(bid)))
            .toList();
      }

      filtered
          .sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return filtered;
    });

    final targetBranchIds =
        branchIds.where((id) => id.trim().isNotEmpty).toList();
    if (targetBranchIds.isEmpty) return ingredientsStream;

    // Merge real-time ingredient reservations from Branch docs
    final reservationStreams = targetBranchIds
        .map((bid) => _bulkOrderService.streamIngredientReservationMap(bid))
        .toList();

    return Rx.combineLatest2(
      ingredientsStream,
      Rx.combineLatest(reservationStreams, (List<Map<String, double>> maps) {
        final combined = <String, Map<String, double>>{};
        for (int i = 0; i < targetBranchIds.length; i++) {
          final bid = targetBranchIds[i];
          final map = maps[i];
          for (final entry in map.entries) {
            combined.putIfAbsent(entry.key, () => {})[bid] = entry.value;
          }
        }
        return combined;
      }),
      (List<IngredientModel> ingredients,
          Map<String, Map<String, double>> resMap) {
        return ingredients.map((ing) {
          final ingRes = resMap[ing.id];
          if (ingRes == null) return ing;
          return ing.copyWith(
            branchReservedStocks: {
              ...ing.branchReservedStocks,
              ...ingRes,
            },
          );
        }).toList();
      },
    );
  }

  Stream<List<RecipeModel>> streamRecipes(List<String> branchIds,
      {bool isSuperAdmin = false}) {
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();
    Query<Map<String, dynamic>> q =
        _recipesCol.where('isActive', isEqualTo: true);

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        q = q.where('branchIds', arrayContains: branchIds.first);
      } else {
        q = q.where('branchIds', arrayContainsAny: branchIds.take(10).toList());
      }
    }

    return q.snapshots().map(
          (snap) => snap.docs.map((d) => RecipeModel.fromFirestore(d)).toList(),
        );
  }

  Future<List<IngredientModel>> getIngredients(
    List<String> branchIds, {
    bool includeInactive = false,
    bool isSuperAdmin = false,
  }) async {
    if (branchIds.isEmpty && !isSuperAdmin) return [];

    Query<Map<String, dynamic>> q = includeInactive
        ? _ingredientsCol
        : _ingredientsCol.where('isActive', isEqualTo: true);

    if (branchIds.length > 10 || (isSuperAdmin && branchIds.isEmpty)) {
      final snap = await q.get();
      final list =
          snap.docs.map((d) => IngredientModel.fromFirestore(d)).toList();

      final filtered = branchIds.isEmpty
          ? list
          : list
              .where((i) => i.branchIds.any((bid) => branchIds.contains(bid)))
              .toList();

      filtered
          .sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return filtered;
    }

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        q = q.where('branchIds', arrayContains: branchIds.first);
      } else {
        q = q.where('branchIds', arrayContainsAny: branchIds);
      }
    }

    final snap = await q.get();
    final list =
        snap.docs.map((d) => IngredientModel.fromFirestore(d)).toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  Future<List<Map<String, dynamic>>> getStockMovements(
    List<String> branchIds, {
    DateTime? start,
    DateTime? end,
    String? movementType,
    bool isSuperAdmin = false,
  }) async {
    if (branchIds.isEmpty && !isSuperAdmin) return [];
    Query<Map<String, dynamic>> q = _movementsCol;

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        q = q.where('branchIds', arrayContains: branchIds.first);
      } else {
        q = q.where('branchIds', arrayContainsAny: branchIds.take(10).toList());
      }
    }

    if (movementType != null && movementType.isNotEmpty) {
      q = q.where('movementType', isEqualTo: movementType);
    }
    if (start != null) {
      q = q.where(
        'createdAt',
        isGreaterThanOrEqualTo: Timestamp.fromDate(start),
      );
    }
    if (end != null) {
      q = q.where(
        'createdAt',
        isLessThanOrEqualTo: Timestamp.fromDate(end),
      );
    }
    final snap = await q.get();
    final list = snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
    // Client-side sorting
    list.sort((a, b) {
      final dateA = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
      final dateB = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
      return dateB.compareTo(dateA); // descending
    });
    return list;
  }

  Stream<List<Map<String, dynamic>>> streamRecentMovements(
    List<String> branchIds, {
    int limit = 10,
    bool isSuperAdmin = false,
  }) {
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();
    Query<Map<String, dynamic>> q = _movementsCol;

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        q = q.where('branchIds', arrayContains: branchIds.first);
      } else {
        q = q.where('branchIds', arrayContainsAny: branchIds.take(10).toList());
      }
    }

    // Fetch and sort on client to avoid composite index requirement
    return q.snapshots().map((snap) {
      final list = snap.docs
          .map((d) => {
                'id': d.id,
                ...d.data(),
              })
          .toList();
      list.sort((a, b) {
        final dateA = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
        final dateB = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
        return dateB.compareTo(dateA); // descending
      });
      return list.take(limit).toList();
    });
  }

  Stream<List<Map<String, dynamic>>> streamIngredientMovements(
    List<String> branchIds,
    String ingredientId, {
    bool isSuperAdmin = false,
  }) {
    if (branchIds.isEmpty && !isSuperAdmin || ingredientId.isEmpty)
      return const Stream.empty();
    Query<Map<String, dynamic>> q =
        _movementsCol.where('ingredientId', isEqualTo: ingredientId);

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        q = q.where('branchIds', arrayContains: branchIds.first);
      } else {
        q = q.where('branchIds', arrayContainsAny: branchIds.take(10).toList());
      }
    }

    return q.snapshots().map((snap) {
      final list = snap.docs
          .map((d) => {
                'id': d.id,
                ...d.data(),
              })
          .toList();
      // Client-side sorting
      list.sort((a, b) {
        final dateA = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
        final dateB = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
        return dateB.compareTo(dateA); // descending
      });
      return list;
    });
  }

  Future<double> manualAdjustStock({
    required String ingredientId,
    required List<String> branchIds,
    required double delta,
    required String reason,
    required String recordedBy,
    String? note,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'inventory.manual_adjust_stock',
        branchIds: branchIds,
        createdBy: recordedBy,
        description: 'Manual inventory adjustment for $ingredientId',
        idempotencyKey:
            'manual_adjust_${ingredientId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'ingredientId': ingredientId,
          'branchIds': branchIds,
          'delta': delta,
          'reason': reason,
          'recordedBy': recordedBy,
          'note': note,
        },
      );
      return delta;
    }
    final mergedReason = (note?.trim().isNotEmpty ?? false)
        ? '$reason | ${note!.trim()}'
        : reason;
    return _ingredientService.adjustStock(
      ingredientId: ingredientId,
      branchIds: branchIds,
      delta: delta,
      movementType: 'manual_adjustment',
      recordedBy: recordedBy,
      reason: mergedReason,
    );
  }

  Future<String> applyStocktake({
    String? stocktakeIdOverride,
    required List<String> branchIds,
    required String recordedBy,
    required Map<String, double> actualCounts, // ingredientId -> count
    Map<String, String>? reasons,
    Map<String, String>? notes,
  }) async {
    final String targetBranch =
        branchIds.isNotEmpty ? branchIds.first : 'default';
    final String stocktakeId = stocktakeIdOverride ??
        _db.collection(AppConstants.collectionStocktakes).doc().id;

    if (!await ConnectionUtils.hasInternetConnection()) {
      final now = Timestamp.fromDate(DateTime.now());
      await _db
          .collection(AppConstants.collectionStocktakes)
          .doc(stocktakeId)
          .set({
        'branchIds': branchIds,
        'recordedBy': recordedBy,
        'status': 'queued_offline',
        'items': actualCounts.entries
            .map((entry) => {
                  'ingredientId': entry.key,
                  'ingredientName': entry.key,
                  'systemStock': null,
                  'actualCount': entry.value,
                  'variance': null,
                  'varianceValue': null,
                  'reason': reasons?[entry.key],
                  'note': notes?[entry.key],
                })
            .toList(),
        'actualCounts': actualCounts,
        'reasons': reasons ?? const <String, String>{},
        'notes': notes ?? const <String, String>{},
        'createdAt': now,
        'updatedAt': now,
        'totalVarianceValue': 0.0,
        'needsApproval': false,
        'offlineQueued': true,
        'offlineSyncStatus': 'pending_upload',
      });
      await OfflineInventoryQueue.queueOperation(
        type: 'inventory.apply_stocktake',
        branchIds: branchIds,
        createdBy: recordedBy,
        description: 'Stocktake queued for $targetBranch',
        idempotencyKey: 'stocktake_$stocktakeId',
        payload: {
          'stocktakeId': stocktakeId,
          'branchIds': branchIds,
          'recordedBy': recordedBy,
          'actualCounts': actualCounts,
          'reasons': reasons ?? const <String, String>{},
          'notes': notes ?? const <String, String>{},
        },
      );
      return stocktakeId;
    }

    await _db.runTransaction((transaction) async {
      // 1. Collect all DocumentSnapshots FIRST (Reads)
      final List<DocumentSnapshot<Map<String, dynamic>>> snapshots = [];
      final List<String> validIds = [];

      for (final ingredientId in actualCounts.keys) {
        final snap = await transaction.get(_ingredientsCol.doc(ingredientId));
        if (snap.exists) {
          snapshots.add(snap);
          validIds.add(ingredientId);
        }
      }

      // 2. Perform calculations and prepare data
      final List<Map<String, dynamic>> itemsList = [];
      double totalVarianceValue = 0.0;
      bool needsApproval = false;

      final List<Map<String, dynamic>> updates = [];
      final List<Map<String, dynamic>> movements = [];

      for (int i = 0; i < snapshots.length; i++) {
        final snap = snapshots[i];
        final ingredientId = validIds[i];
        final actual = actualCounts[ingredientId]!;
        final ingData = snap.data()!;

        final branchStocks = ingData['branchStocks'] as Map? ?? {};
        final current = _safeDouble(branchStocks[targetBranch]);
        final delta = actual - current;
        final costPerUnit = _safeDouble(ingData['costPerUnit']);
        final varianceValue = (delta * costPerUnit).abs();
        final variancePct =
            current > 0 ? (delta / current).abs() : (actual > 0 ? 1.0 : 0.0);

        if (variancePct > 0.05 || varianceValue > 50.0) {
          needsApproval = true;
        }

        totalVarianceValue += delta * costPerUnit;

        if (delta != 0) {
          updates.add({
            'ref': snap.reference,
            'data': {
              'branchStocks.$targetBranch': actual,
              'updatedAt': FieldValue.serverTimestamp(),
            }
          });

          final reason = reasons?[ingredientId] ?? 'Stocktake adjustment';
          final note = notes?[ingredientId];
          final mergedReason = (note?.trim().isNotEmpty ?? false)
              ? '$reason | ${note!.trim()}'
              : reason;

          movements.add({
            'branchIds': branchIds,
            'ingredientId': ingredientId,
            'ingredientName': ingData['name'],
            'movementType': 'stocktake',
            'quantity': delta,
            'balanceBefore': current,
            'balanceAfter': actual,
            'referenceId': stocktakeId,
            'reason': mergedReason,
            'recordedBy': recordedBy,
          });
        }

        itemsList.add({
          'ingredientId': ingredientId,
          'ingredientName': ingData['name'],
          'systemStock': current,
          'actualCount': actual,
          'variance': delta,
          'varianceValue': varianceValue,
          'reason': reasons?[ingredientId],
          'note': notes?[ingredientId],
        });
      }

      // 3. Perform all WRITES at the end
      if (!needsApproval) {
        for (final update in updates) {
          transaction.update(update['ref'] as DocumentReference,
              update['data'] as Map<String, dynamic>);
        }

        for (final mov in movements) {
          final movRef = _movementsCol.doc();
          transaction.set(movRef, {
            ...mov,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }
      }

      final stRef =
          _db.collection(AppConstants.collectionStocktakes).doc(stocktakeId);
      transaction.set(stRef, {
        'branchIds': branchIds,
        'recordedBy': recordedBy,
        'status': needsApproval ? 'pending_approval' : 'completed',
        'items': itemsList,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'totalVarianceValue': totalVarianceValue,
        'needsApproval': needsApproval,
        'offlineQueued': false,
        'offlineSyncStatus': 'synced',
      });
    });

    return stocktakeId;
  }

  /// Approves a pending stocktake and applies the inventory changes.
  Future<void> approveStocktake(String stocktakeId, String approvedBy) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'inventory.approve_stocktake',
        createdBy: approvedBy,
        description: 'Approve stocktake $stocktakeId',
        idempotencyKey: 'approve_stocktake_$stocktakeId',
        payload: {
          'stocktakeId': stocktakeId,
          'approvedBy': approvedBy,
        },
      );
      return;
    }
    final stRef =
        _db.collection(AppConstants.collectionStocktakes).doc(stocktakeId);

    await _db.runTransaction((transaction) async {
      final stSnap = await transaction.get(stRef);
      if (!stSnap.exists || stSnap.data()?['status'] != 'pending_approval') {
        throw Exception('Stocktake not found or not pending approval');
      }

      final data = stSnap.data()!;
      final List<dynamic> items = data['items'] as List? ?? [];
      final List<String> branchIds = List<String>.from(data['branchIds'] ?? []);
      final String targetBranch =
          branchIds.isNotEmpty ? branchIds.first : 'default';

      for (final item in items) {
        final ingredientId = item['ingredientId']?.toString() ?? '';
        if (ingredientId.isEmpty) continue;
        final delta = _safeDouble(item['variance'], allowNegative: true);
        final actual = _safeDouble(item['actualCount']);
        final current = _safeDouble(item['systemStock']);

        if (delta != 0) {
          final ingRef = _ingredientsCol.doc(ingredientId);
          transaction.update(ingRef, {
            'branchStocks.$targetBranch': actual,
            'updatedAt': FieldValue.serverTimestamp(),
          });

          final movRef = _movementsCol.doc();
          transaction.set(movRef, {
            'branchIds': branchIds,
            'ingredientId': ingredientId,
            'ingredientName': item['ingredientName'],
            'movementType': 'stocktake',
            'quantity': delta,
            'balanceBefore': current,
            'balanceAfter': actual,
            'referenceId': stocktakeId,
            'reason': 'Stocktake Approval | ${item['reason'] ?? ''}',
            'recordedBy': approvedBy,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }
      }

      transaction.update(stRef, {
        'status': 'completed',
        'approvedBy': approvedBy,
        'approvedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  /// Rejects a pending stocktake without applying changes.
  Future<void> rejectStocktake(
      String stocktakeId, String rejectedBy, String reason) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'inventory.reject_stocktake',
        createdBy: rejectedBy,
        description: 'Reject stocktake $stocktakeId',
        idempotencyKey: 'reject_stocktake_$stocktakeId',
        payload: {
          'stocktakeId': stocktakeId,
          'rejectedBy': rejectedBy,
          'reason': reason,
        },
      );
      return;
    }
    await _db
        .collection(AppConstants.collectionStocktakes)
        .doc(stocktakeId)
        .update({
      'status': 'rejected',
      'rejectedBy': rejectedBy,
      'rejectionReason': reason,
      'rejectedAt': FieldValue.serverTimestamp(),
    });
  }

  static double? convertQuantity(double qty, String fromUnit, String toUnit) {
    return IngredientService.convertUnit(qty, fromUnit, toUnit);
  }

  /// Auto-deducts ingredient stock for a completed order.
  /// Called after an order reaches a terminal status (delivered/paid/collected).
  /// Guards against double-deduction by checking the [inventoryDeducted] flag.
  Future<void> deductForOrder({
    required String orderId,
    required List<String> branchIds,
    required String recordedBy,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'inventory.deduct_order',
        branchIds: branchIds,
        createdBy: recordedBy,
        description: 'Order inventory deduction $orderId',
        idempotencyKey: 'deduct_order_$orderId',
        payload: {
          'orderId': orderId,
          'branchIds': branchIds,
          'recordedBy': recordedBy,
        },
      );
      return;
    }
    try {
      await _db.runTransaction<void>((transaction) async {
        await performDeductionInTransaction(
          transaction: transaction,
          orderId: orderId,
          branchIds: branchIds,
          recordedBy: recordedBy,
        );
      }).timeout(const Duration(seconds: 30));
    } catch (e, stack) {
      debugPrint('❌ InventoryService.deductForOrder error: $e\n$stack');
    }
  }

  /// Core logic for inventory deduction that can be used within an existing transaction.
  /// INDUSTRY GRADE: Ensures atomicity when bundled with order status updates.
  Future<void> performDeductionInTransaction({
    required Transaction transaction,
    required String orderId,
    required List<String> branchIds,
    required String recordedBy,
  }) async {
    final orderRef = _db.collection(AppConstants.collectionOrders).doc(orderId);
    final orderSnap = await transaction.get(orderRef);

    if (!orderSnap.exists) return;
    final orderData = orderSnap.data()!;

    // Guard: already deducted
    if (orderData['inventoryDeducted'] == true) return;

    final rawData = orderData['items'] ?? orderData['orderItems'] ?? [];
    final rawItems = List<dynamic>.from(rawData is Iterable ? rawData : []);

    if (rawItems.isNotEmpty) {
      await deductItemsInTransaction(
        transaction: transaction,
        items: _mapList(rawItems),
        branchIds: branchIds.isNotEmpty
            ? branchIds
            : List<String>.from(orderData['branchIds'] ?? []),
        orderId: orderId,
        recordedBy: recordedBy,
      );
    }

    transaction.update(orderRef, {'inventoryDeducted': true});
  }

  /// Deducts a specific list of items in a transaction.
  /// Useful for "append order" flows or direct item deductions.
  Future<void> deductItemsInTransaction({
    required Transaction transaction,
    required List<Map<String, dynamic>> items,
    required List<String> branchIds,
    required String orderId,
    required String recordedBy,
    String batchKey = 'main',
    String reason = 'Inventory deduction',
  }) async {
    await _applyInventoryDeltaInTransaction(
      transaction: transaction,
      items: items,
      branchIds: branchIds,
      orderId: orderId,
      recordedBy: recordedBy,
      movementType: 'order_deduction',
      reason: reason,
      batchKey: batchKey,
      direction: -1,
    );
  }

  /// Restores ingredient stock for a cancelled order or item.
  /// Reverts the deductions made by [deductItemsInTransaction].
  Future<void> restoreForOrder({
    required String orderId,
    required List<String> branchIds,
    required String recordedBy,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'inventory.restore_order',
        branchIds: branchIds,
        createdBy: recordedBy,
        description: 'Order inventory restoration $orderId',
        idempotencyKey: 'restore_order_$orderId',
        payload: {
          'orderId': orderId,
          'branchIds': branchIds,
          'recordedBy': recordedBy,
        },
      );
      return;
    }
    try {
      await _db.runTransaction<void>((transaction) async {
        final orderRef =
            _db.collection(AppConstants.collectionOrders).doc(orderId);
        final orderSnap = await transaction.get(orderRef);

        if (!orderSnap.exists) return;
        final orderData = orderSnap.data()!;

        // Guard: nothing to restore
        if (orderData['inventoryDeducted'] != true) return;
        if (orderData['inventoryRestored'] == true) return;

        final rawData = orderData['items'] ?? orderData['orderItems'] ?? [];
        final rawItems = List<dynamic>.from(rawData is Iterable ? rawData : []);

        if (rawItems.isNotEmpty) {
          await restoreItemsInTransaction(
            transaction: transaction,
            items: _mapList(rawItems),
            branchIds: branchIds.isNotEmpty
                ? branchIds
                : (orderData['branchIds'] is List
                    ? List<String>.from(orderData['branchIds'])
                    : []),
            orderId: orderId,
            recordedBy: recordedBy,
            reason: 'Order cancellation restoration',
          );
        }

        transaction.update(orderRef, {'inventoryRestored': true});
      }).timeout(const Duration(seconds: 30));
    } catch (e, stack) {
      debugPrint('❌ InventoryService.restoreForOrder error: $e\n$stack');
    }
  }

  /// Restores stock for a specific list of items in a transaction.
  Future<void> restoreItemsInTransaction({
    required Transaction transaction,
    required List<Map<String, dynamic>> items,
    required List<String> branchIds,
    required String orderId,
    required String recordedBy,
    required String reason,
    String batchKey = 'main',
  }) async {
    await _applyInventoryDeltaInTransaction(
      transaction: transaction,
      items: items,
      branchIds: branchIds,
      orderId: orderId,
      recordedBy: recordedBy,
      movementType: 'order_restoration',
      reason: reason,
      batchKey: batchKey,
      direction: 1,
    );
  }

  Future<void> _applyInventoryDeltaInTransaction({
    required Transaction transaction,
    required List<Map<String, dynamic>> items,
    required List<String> branchIds,
    required String orderId,
    required String recordedBy,
    required String movementType,
    required String reason,
    required String batchKey,
    required int direction,
  }) async {
    final normalizedBatchKey =
        batchKey.trim().isEmpty ? 'main' : batchKey.trim();
    final operationRef = _db
        .collection(AppConstants.collectionOrders)
        .doc(orderId)
        .collection('inventoryOperations')
        .doc('${movementType}_$normalizedBatchKey');

    final operationSnap = await transaction.get(operationRef);
    if (operationSnap.exists && operationSnap.data()?['applied'] == true) {
      return;
    }

    final Map<String, double> runningBalances = {};
    final List<Function()> pendingWrites = [];

    for (int itemIndex = 0; itemIndex < items.length; itemIndex++) {
      final item = items[itemIndex];
      final menuItemId =
          (item['menuItemId'] ?? item['itemId'] ?? item['productId'] ?? '')
              .toString();
      final int itemQuantity = _safeInt(item['quantity'], fallback: 1);
      if (menuItemId.isEmpty || itemQuantity <= 0) continue;

      final menuRef =
          _db.collection(AppConstants.collectionMenuItems).doc(menuItemId);
      final menuSnap = await transaction.get(menuRef);
      if (!menuSnap.exists) continue;

      final menuData = menuSnap.data();
      final recipeId = (menuData?['recipeId'] ?? '').toString();
      DocumentSnapshot<Map<String, dynamic>>? recipeSnap;

      if (recipeId.isNotEmpty) {
        final recipeRef =
            _db.collection(AppConstants.collectionRecipes).doc(recipeId);
        recipeSnap = await transaction.get(recipeRef);
      }

      if (recipeSnap == null || !recipeSnap.exists) {
        continue;
      }

      final recipeData = recipeSnap.data()!;
      final recipeIngredientsRaw = recipeData['ingredients'] ?? [];
      final recipeIngredients = _mapList(List<dynamic>.from(
          recipeIngredientsRaw is Iterable ? recipeIngredientsRaw : []));
      if (recipeIngredients.isEmpty) continue;

      for (final ri in recipeIngredients) {
        final ingredientId = (ri['ingredientId'] ?? '').toString();
        if (ingredientId.isEmpty) continue;

        final double recipeQty = _safeDouble(ri['quantity']);
        final String recipeUnit = (ri['unit'] ?? '').toString();

        final ingRef = _ingredientsCol.doc(ingredientId);
        final ingSnap = await transaction.get(ingRef);
        if (!ingSnap.exists) continue;

        final ingData = ingSnap.data()!;
        final String ingUnit = (ingData['unit'] ?? '').toString();

        final targetBranch = branchIds.isNotEmpty ? branchIds.first : 'default';
        final branchStocks = ingData['branchStocks'] as Map? ?? {};

        final double before = runningBalances[ingredientId] ??
            _safeDouble(branchStocks[targetBranch]);

        double adjustedQty = recipeQty * itemQuantity;
        if (recipeUnit != ingUnit) {
          final converted =
              IngredientService.convertUnit(adjustedQty, recipeUnit, ingUnit);
          if (converted == null) continue;
          adjustedQty = converted;
        }
        if (adjustedQty <= 0) continue;

        final signedQty = adjustedQty * direction;
        final rawAfter = before + signedQty;
        final double after = direction < 0
            ? rawAfter.clamp(0.0, double.infinity).toDouble()
            : rawAfter;
        final bool clamped = direction < 0 && rawAfter < 0;

        runningBalances[ingredientId] = after;

        pendingWrites.add(() {
          transaction.update(ingRef, {
            'branchStocks.$targetBranch': after,
            'updatedAt': FieldValue.serverTimestamp(),
          });

          final movRef = _movementsCol.doc();
          transaction.set(movRef, {
            'branchIds': branchIds,
            'ingredientId': ingredientId,
            'ingredientName': (ingData['name'] ?? '').toString(),
            'movementType': movementType,
            'quantity': signedQty,
            'balanceBefore': before,
            'balanceAfter': after,
            'referenceId': orderId,
            'batchKey': normalizedBatchKey,
            'itemIndex': itemIndex,
            'menuItemId': menuItemId,
            'recipeId': recipeSnap?.id,
            'reason': reason,
            if (clamped) 'warning': 'Stock clamped to 0 (insufficient stock)',
            'recordedBy': recordedBy,
            'createdAt': FieldValue.serverTimestamp(),
          });

          // Write ingredient usage history for traceability per menu item
          final menuItemName =
              (menuData?['name'] ?? menuData?['itemName'] ?? '').toString();
          _usageHistoryService.writeInTransaction(
            transaction: transaction,
            ingredientId: ingredientId,
            ingredientName: (ingData['name'] ?? '').toString(),
            menuItemId: menuItemId,
            menuItemName: menuItemName,
            quantity: adjustedQty,
            unit: ingUnit,
            orderId: orderId,
            branchIds: branchIds,
            movementType: movementType,
            recordedBy: recordedBy,
            recipeId: recipeSnap?.id,
          );
        });
      }
    }

    for (final write in pendingWrites) {
      write();
    }

    transaction.set(operationRef, {
      'applied': true,
      'movementType': movementType,
      'batchKey': normalizedBatchKey,
      'itemCount': items.length,
      'recordedBy': recordedBy,
      'createdAt': FieldValue.serverTimestamp(),
      'reason': reason,
    });
  }
}

List<Map<String, dynamic>> _mapList(Iterable<dynamic> values) {
  return values
      .whereType<Map>()
      .map((value) => Map<String, dynamic>.from(value))
      .toList();
}

double _safeDouble(dynamic value, {bool allowNegative = false}) {
  double parsed;
  if (value is num) {
    parsed = value.toDouble();
  } else if (value is String) {
    parsed = double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
  } else {
    parsed = 0.0;
  }
  if (!parsed.isFinite) return 0.0;
  if (!allowNegative && parsed < 0) return 0.0;
  return parsed;
}

int _safeInt(dynamic value, {int fallback = 0}) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}
