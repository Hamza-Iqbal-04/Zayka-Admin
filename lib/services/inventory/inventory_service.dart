import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../utils/perishable_batch_utils.dart';
import '../../utils/safe_firestore_value.dart';
import '../ingredients/ingredient_service.dart';
import '../ingredients/ingredient_usage_history_service.dart';
import 'offline_inventory_queue.dart';
import 'dish_stock_service.dart';
import 'inventory_branch_query_helper.dart';
import 'inventory_feature_guard.dart';

import '../pos/bulk_order_service.dart';
import 'package:rxdart/rxdart.dart';

class RecipeResolutionResult {
  final Map<String, String> recipeIds;
  final List<String> failedItemIds;

  const RecipeResolutionResult({
    this.recipeIds = const {},
    this.failedItemIds = const [],
  });

  bool get hasFailures => failedItemIds.isNotEmpty;
}

class InventoryService {
  final FirebaseFirestore _db;
  final IngredientService _ingredientService = IngredientService();
  final IngredientUsageHistoryService _usageHistoryService =
      IngredientUsageHistoryService();
  final BulkOrderService _bulkOrderService = BulkOrderService();

  InventoryService({FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  /// Per-order mutex: prevents concurrent deduction calls for the same order
  /// (e.g. rapid status events, tab switches, listener restarts).
  /// Keys are removed in the finally block so retries are always possible
  /// after the previous attempt completes or fails.
  static final Set<String> _inFlightDeductions = {};

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _db.collection(AppConstants.collectionIngredients);

  CollectionReference<Map<String, dynamic>> get _movementsCol =>
      _db.collection(AppConstants.collectionStockMovements);

  CollectionReference<Map<String, dynamic>> get _recipesCol =>
      _db.collection(AppConstants.collectionRecipes);

  Stream<List<IngredientModel>> streamIngredients(List<String> branchIds,
      {bool isSuperAdmin = false}) {
    return Rx.defer<List<IngredientModel>>(() {
      final scopedBranchIds =
          InventoryBranchQueryHelper.normalizeBranchIds(branchIds);
      if (scopedBranchIds.isEmpty && !isSuperAdmin) return const Stream.empty();

      final q = _ingredientsCol.where('isActive', isEqualTo: true);

      final ingredientsStream = InventoryBranchQueryHelper.streamBranchDocs(
        baseQuery: q,
        branchIds: scopedBranchIds,
        isSuperAdmin: isSuperAdmin,
      ).map((docs) {
        final list = docs.map((d) => IngredientModel.fromFirestore(d)).toList();
        list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        return list;
      });

      final targetBranchIds = scopedBranchIds;
      if (targetBranchIds.isEmpty) return ingredientsStream;

      // Merge real-time ingredient reservations from Branch docs
      final reservationStreams = targetBranchIds
          .map((bid) => _bulkOrderService
              .streamIngredientReservationMap(bid)
              .startWith(const <String, double>{}))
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
    }).asBroadcastStream();
  }

  Stream<List<RecipeModel>> streamRecipes(List<String> branchIds,
      {bool isSuperAdmin = false}) {
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();
    final q = _recipesCol.where('isActive', isEqualTo: true);

    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
    ).map((docs) {
      final recipes = docs.map((d) => RecipeModel.fromFirestore(d)).toList();
      recipes
          .sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return recipes;
    });
  }

  Future<List<IngredientModel>> getIngredients(
    List<String> branchIds, {
    bool includeInactive = false,
    bool isSuperAdmin = false,
  }) async {
    final scopedBranchIds =
        InventoryBranchQueryHelper.normalizeBranchIds(branchIds);
    if (scopedBranchIds.isEmpty && !isSuperAdmin) return [];

    final q = includeInactive
        ? _ingredientsCol
        : _ingredientsCol.where('isActive', isEqualTo: true);

    final docs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: q,
      branchIds: scopedBranchIds,
      isSuperAdmin: isSuperAdmin,
    );
    final list = docs.map((d) => IngredientModel.fromFirestore(d)).toList();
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
    final docs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
    );
    final list = docs.map((d) => {'id': d.id, ...d.data()}).toList();
    // Client-side sorting
    list.sort((a, b) {
      final dateA = SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
      final dateB = SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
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
    final q = _movementsCol
        .orderBy('createdAt', descending: true)
        .limit(limit * (branchIds.isEmpty ? 1 : branchIds.length) + 20);

    // Fetch and sort on client to avoid composite index requirement
    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
    ).map((docs) {
      final list = docs
          .map((d) => {
                'id': d.id,
                ...d.data(),
              })
          .toList();
      list.sort((a, b) {
        final dateA =
            SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
        final dateB =
            SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
        return dateB.compareTo(dateA); // descending
      });
      return list.take(limit).toList();
    });
  }

  Stream<List<Map<String, dynamic>>> streamIngredientMovements(
    List<String> branchIds,
    String ingredientId, {
    bool isSuperAdmin = false,
    // FIX H10: limit to prevent fetching thousands of documents for
    // high-volume ingredients; callers can override when needed.
    int limit = 100,
  }) {
    if ((branchIds.isEmpty && !isSuperAdmin) || ingredientId.isEmpty) {
      return const Stream.empty();
    }
    final q = _movementsCol
        .where('ingredientId', isEqualTo: ingredientId)
        .orderBy('createdAt', descending: true)
        .limit(limit);

    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
    ).map((docs) {
      final list = docs
          .map((d) => {
                'id': d.id,
                ...d.data(),
              })
          .toList();
      // Client-side sort is still needed because the branch-query helper
      // may merge results from multiple branch queries.
      list.sort((a, b) {
        final dateA =
            SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
        final dateB =
            SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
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
    String? recordedByName,
    String? recordedByEmail,
    String? recordedByUid,
    String? note,
  }) async {
    await InventoryFeatureGuard.requireRouteKey(
      'stock_management',
      action: 'adjusting stock',
    );
    final targetBranch = InventoryBranchQueryHelper.requireSingleBranchId(
      branchIds,
      action: 'adjusting stock',
    );
    final scopedBranchIds = [targetBranch];
    if (!delta.isFinite) {
      throw ArgumentError('Stock adjustment must be a valid number.');
    }
    if (delta == 0) {
      return 0;
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'inventory.manual_adjust_stock',
        branchIds: scopedBranchIds,
        createdBy: recordedBy,
        description: 'Manual inventory adjustment for $ingredientId',
        idempotencyKey:
            'manual_adjust_${ingredientId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'ingredientId': ingredientId,
          'branchIds': scopedBranchIds,
          'delta': delta,
          'reason': reason,
          'recordedBy': recordedBy,
          'recordedByName': recordedByName,
          'recordedByEmail': recordedByEmail,
          'recordedByUid': recordedByUid,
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
      branchIds: scopedBranchIds,
      delta: delta,
      movementType: 'manual_adjustment',
      recordedBy: recordedBy,
      recordedByName: recordedByName,
      recordedByEmail: recordedByEmail,
      recordedByUid: recordedByUid,
      reason: mergedReason,
    );
  }

  Future<String> applyStocktake({
    String? stocktakeIdOverride,
    required List<String> branchIds,
    required String recordedBy,
    String? recordedByName,
    String? recordedByEmail,
    String? recordedByUid,
    required Map<String, double> actualCounts, // ingredientId -> count
    // FIX C5: accept ingredient names so offline queue stores human-readable
    // names instead of raw ingredient IDs.
    Map<String, String>? ingredientNames,
    Map<String, String>? reasons,
    Map<String, String>? notes,
  }) async {
    await InventoryFeatureGuard.requireRouteKey(
      'stocktake',
      action: 'applying a stocktake',
    );
    final String targetBranch =
        InventoryBranchQueryHelper.requireSingleBranchId(
      branchIds,
      action: 'applying a stocktake',
    );
    final scopedBranchIds = [targetBranch];
    final String stocktakeId = stocktakeIdOverride ??
        _db.collection(AppConstants.collectionStocktakes).doc().id;

    if (!await ConnectionUtils.hasInternetConnection()) {
      final now = Timestamp.fromDate(DateTime.now());
      await _db
          .collection(AppConstants.collectionStocktakes)
          .doc(stocktakeId)
          .set({
        'branchIds': scopedBranchIds,
        'recordedBy': recordedBy,
        if (recordedByName?.trim().isNotEmpty ?? false)
          'recordedByName': recordedByName!.trim(),
        if (recordedByEmail?.trim().isNotEmpty ?? false)
          'recordedByEmail': recordedByEmail!.trim(),
        if (recordedByUid?.trim().isNotEmpty ?? false)
          'recordedByUid': recordedByUid!.trim(),
        'status': 'queued_offline',
        'items': actualCounts.entries
            .map((entry) => {
                  'ingredientId': entry.key,
                  // FIX C5: use the provided ingredient names map; fall back to
                  // the ID only as a last resort so history is human-readable.
                  'ingredientName': ingredientNames?[entry.key] ?? entry.key,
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
        branchIds: scopedBranchIds,
        createdBy: recordedBy,
        description: 'Stocktake queued for $targetBranch',
        idempotencyKey: 'stocktake_$stocktakeId',
        payload: {
          'stocktakeId': stocktakeId,
          'branchIds': scopedBranchIds,
          'recordedBy': recordedBy,
          'recordedByName': recordedByName,
          'recordedByEmail': recordedByEmail,
          'recordedByUid': recordedByUid,
          'actualCounts': actualCounts,
          'reasons': reasons ?? const <String, String>{},
          'notes': notes ?? const <String, String>{},
        },
      );
      return stocktakeId;
    }

    // 1. Collect all DocumentSnapshots FIRST (Reads)
    final List<DocumentSnapshot<Map<String, dynamic>>> snapshots = [];
    final List<String> validIds = [];

    // Pre-fetch all ingredients in chunks to avoid massive single queries if necessary,
    // though get() on single docs is fine in a loop.
    for (final ingredientId in actualCounts.keys) {
      final snap = await _ingredientsCol.doc(ingredientId).get();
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

      if (actual < 0) {
        throw ArgumentError(
            'Actual count for ${ingData['name'] ?? ingredientId} cannot be negative.');
      }

      final branchStocks = ingData['branchStocks'] as Map? ?? {};
      final current = _safeDouble(branchStocks[targetBranch]);
      final delta = actual - current;
      final costPerUnit = _safeDouble(ingData['costPerUnit']);
      final varianceValue = (delta * costPerUnit).abs();
      final variancePct = current.abs() > 0.0001
          ? (delta / current.abs()).abs()
          : (delta.abs() > 0.0001 ? 1.0 : 0.0);

      if (variancePct > 0.05 || varianceValue > 50.0) {
        needsApproval = true;
      }

      totalVarianceValue += varianceValue;
      var batchAllocations = <Map<String, dynamic>>[];

      if (delta != 0) {
        final updateData = <String, dynamic>{
          'branchStocks.$targetBranch': actual,
          'updatedAt': FieldValue.serverTimestamp(),
        };
        final isPerishable = ingData['isPerishable'] == true;
        if (isPerishable) {
          final existingBatches =
              PerishableBatchUtils.batchesForBranch(ingData, targetBranch);
          final mutation = delta > 0
              ? PerishableBatchUtils.addBatch(
                  existingBatches,
                  quantity: delta,
                  branchId: targetBranch,
                  unit: (ingData['unit'] ?? '').toString(),
                  costPerUnit: costPerUnit,
                  receivedAt: TimeUtils.nowQatar(),
                  sourceType: 'stocktake_variance',
                  sourceId: stocktakeId,
                  status: PerishableBatchUtils.statusUnknownExpiry,
                  warning:
                      'Positive stocktake variance needs expiry review before use.',
                )
              : PerishableBatchUtils.consumeFifo(
                  existingBatches,
                  quantity: delta.abs(),
                  includeExpired: true,
                  includeUnknown: true,
                );
          updateData['branchExpiryBatches.$targetBranch'] = mutation.batches;
          batchAllocations = mutation.allocations;
        }
        updates.add({
          'ref': snap.reference,
          'data': updateData,
        });

        final reason = reasons?[ingredientId] ?? 'Stocktake adjustment';
        final note = notes?[ingredientId];
        final mergedReason = (note?.trim().isNotEmpty ?? false)
            ? '$reason | ${note!.trim()}'
            : reason;

        movements.add({
          'branchIds': scopedBranchIds,
          'ingredientId': ingredientId,
          'ingredientName': ingData['name'],
          'movementType': 'stocktake',
          'operationId': '${stocktakeId}_$ingredientId',
          'sourceType': 'stocktake',
          'sourceScreen': 'inventory_stocktake',
          'quantity': delta,
          'balanceBefore': current,
          'balanceAfter': actual,
          'referenceId': stocktakeId,
          'reason': mergedReason,
          'recordedBy': recordedBy,
          if (recordedByName?.trim().isNotEmpty ?? false)
            'recordedByName': recordedByName!.trim(),
          if (recordedByEmail?.trim().isNotEmpty ?? false)
            'recordedByEmail': recordedByEmail!.trim(),
          if (recordedByUid?.trim().isNotEmpty ?? false)
            'recordedByUid': recordedByUid!.trim(),
          if (batchAllocations.isNotEmpty)
            'batchAllocations': batchAllocations,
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
        if (batchAllocations.isNotEmpty) 'batchAllocations': batchAllocations,
      });
    }

    final stRef =
        _db.collection(AppConstants.collectionStocktakes).doc(stocktakeId);

    // 3. Perform chunked transactional writes with conflict detection &
    // deterministic movement IDs so partial failures or concurrent sales are
    // never silently clobbered or double-applied (INV-05 / INV-06).
    if (!needsApproval) {
      await stRef.set({
        'branchIds': scopedBranchIds,
        'recordedBy': recordedBy,
        if (recordedByName?.trim().isNotEmpty ?? false)
          'recordedByName': recordedByName!.trim(),
        if (recordedByEmail?.trim().isNotEmpty ?? false)
          'recordedByEmail': recordedByEmail!.trim(),
        if (recordedByUid?.trim().isNotEmpty ?? false)
          'recordedByUid': recordedByUid!.trim(),
        'status': 'applying',
        'items': itemsList,
        'appliedIngredientIds': <String>[],
        'conflictedItems': <Map<String, dynamic>>[],
        'conflictDetected': false,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'totalVarianceValue': totalVarianceValue,
        'needsApproval': false,
        'offlineQueued': false,
        'offlineSyncStatus': 'synced',
      });

      final countedByIngId = <String, double>{
        for (final item in itemsList)
          item['ingredientId'].toString(): _safeDouble(item['systemStock']),
      };
      final conflictList = <Map<String, dynamic>>[];

      // Chunks of 35 items keep reads+writes safely under Firestore's 500-write tx limit.
      const int chunkSize = 35;
      for (int offset = 0; offset < updates.length; offset += chunkSize) {
        final end = min(offset + chunkSize, updates.length);
        final chunkUpdates = updates.sublist(offset, end);
        final chunkMovements = iChunkSlice(movements, offset, end);

        await _db.runTransaction<void>((tx) async {
          final stSnap = await tx.get(stRef);
          final stData = stSnap.data() ?? const <String, dynamic>{};
          final alreadyApplied = (stData['appliedIngredientIds'] as List? ?? [])
              .map((e) => e.toString())
              .toSet();

          final ingRefs = <DocumentReference>[];
          final ingSnaps = <DocumentSnapshot>[];
          final activeIndices = <int>[];

          for (int k = 0; k < chunkUpdates.length; k++) {
            final ref = chunkUpdates[k]['ref'] as DocumentReference;
            if (alreadyApplied.contains(ref.id)) continue;
            activeIndices.add(k);
            ingRefs.add(ref);
          }
          for (final ref in ingRefs) {
            ingSnaps.add(await tx.get(ref));
          }

          final pendingTxWrites = <Function()>[];
          final newlyAppliedIds = <String>[];
          final chunkConflicts = <Map<String, dynamic>>[];

          for (int idx = 0; idx < activeIndices.length; idx++) {
            final k = activeIndices[idx];
            final ingSnap = ingSnaps[idx];
            if (!ingSnap.exists || ingSnap.data() == null) continue;
            final ingData = Map<String, dynamic>.from(ingSnap.data() as Map);
            final ingId = ingSnap.id;
            final expectedCurrent = countedByIngId[ingId] ?? 0.0;
            final liveStock =
                _safeDouble((ingData['branchStocks'] as Map?)?[targetBranch]);

            if ((liveStock - expectedCurrent).abs() > 0.0001) {
              // Concurrent sale, receipt, or adjustment detected; do not blindly
              // overwrite intervening changes (INV-06).
              chunkConflicts.add({
                'ingredientId': ingId,
                'ingredientName': ingData['name'] ?? ingId,
                'expectedSystemStock': expectedCurrent,
                'liveStock': liveStock,
                'actualCount': actualCounts[ingId],
              });
              continue;
            }

            final updateData =
                Map<String, dynamic>.from(chunkUpdates[k]['data'] as Map);
            pendingTxWrites.add(() => tx.update(ingSnap.reference, updateData));
            if (k < chunkMovements.length) {
              final mov = chunkMovements[k];
              final movId = 'stocktake_${stocktakeId}_${_safeDocId(ingId)}';
              pendingTxWrites.add(() => tx.set(
                    _movementsCol.doc(movId),
                    {
                      ...mov,
                      'createdAt': FieldValue.serverTimestamp(),
                    },
                  ));
            }
            newlyAppliedIds.add(ingId);
          }

          for (final w in pendingTxWrites) {
            w();
          }

          if (newlyAppliedIds.isNotEmpty || chunkConflicts.isNotEmpty) {
            tx.update(stRef, {
              if (newlyAppliedIds.isNotEmpty)
                'appliedIngredientIds': FieldValue.arrayUnion(newlyAppliedIds),
              if (chunkConflicts.isNotEmpty)
                'conflictedItems': FieldValue.arrayUnion(chunkConflicts),
              if (chunkConflicts.isNotEmpty) 'conflictDetected': true,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          }
          conflictList.addAll(chunkConflicts);
        });
      }

      if (conflictList.isNotEmpty) {
        await stRef.update({
          'status': 'pending_approval',
          'needsApproval': true,
          'conflictDetected': true,
          'lastError':
              'Concurrent stock movement detected on ${conflictList.length} item(s). Review variance before finalizing.',
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        await stRef.update({
          'status': 'completed',
          'appliedAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    } else {
      await stRef.set({
        'branchIds': scopedBranchIds,
        'recordedBy': recordedBy,
        if (recordedByName?.trim().isNotEmpty ?? false)
          'recordedByName': recordedByName!.trim(),
        if (recordedByEmail?.trim().isNotEmpty ?? false)
          'recordedByEmail': recordedByEmail!.trim(),
        if (recordedByUid?.trim().isNotEmpty ?? false)
          'recordedByUid': recordedByUid!.trim(),
        'status': 'pending_approval',
        'items': itemsList,
        'appliedIngredientIds': <String>[],
        'conflictedItems': <Map<String, dynamic>>[],
        'conflictDetected': false,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'totalVarianceValue': totalVarianceValue,
        'needsApproval': true,
        'offlineQueued': false,
      });
    }

    return stocktakeId;
  }

  /// Approves a pending stocktake and applies the inventory changes.
  Future<void> approveStocktake(
    String stocktakeId,
    String approvedBy, {
    String? approvedByName,
    String? approvedByEmail,
    String? approvedByUid,
  }) async {
    await InventoryFeatureGuard.requireRouteKey(
      'stocktake',
      action: 'approving this stocktake',
    );
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'inventory.approve_stocktake',
        createdBy: approvedBy,
        description: 'Approve stocktake $stocktakeId',
        idempotencyKey: 'approve_stocktake_$stocktakeId',
        payload: {
          'stocktakeId': stocktakeId,
          'approvedBy': approvedBy,
          'approvedByName': approvedByName,
          'approvedByEmail': approvedByEmail,
          'approvedByUid': approvedByUid,
        },
      );
      return;
    }
    final stRef =
        _db.collection(AppConstants.collectionStocktakes).doc(stocktakeId);

    // Atomically claim approval state to prevent concurrent approval races.
    // Supports idempotent resumption from partial_failed or stale approving claims (>5m).
    final DocumentSnapshot<Map<String, dynamic>> stSnap =
        await _db.runTransaction((tx) async {
      final snap = await tx.get(stRef);
      if (!snap.exists) {
        throw Exception('Stocktake not found.');
      }
      final currentData = snap.data() ?? const <String, dynamic>{};
      final currentStatus = currentData['status'];
      if (currentStatus == 'completed') {
        return snap;
      }
      if (currentStatus == 'approving') {
        final claimedAt =
            SafeFirestoreValue.timestamp(currentData['approvalClaimedAt']);
        final staleClaim = claimedAt != null &&
            DateTime.now().difference(claimedAt) > const Duration(minutes: 5);
        if (!staleClaim) {
          throw Exception(
              'Stocktake is currently being approved by another process. Please wait.');
        }
      } else if (currentStatus != 'pending_approval' &&
          currentStatus != 'partial_failed' &&
          currentStatus != 'applying') {
        throw Exception(
            'Stocktake is not pending approval (status: $currentStatus).');
      }
      tx.update(stRef, {
        'status': 'approving',
        'approvalClaimedAt': FieldValue.serverTimestamp(),
        'approvedBy': approvedBy,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return snap;
    });

    if (stSnap.data()?['status'] == 'completed') {
      // Already approved and applied — idempotent no-op
      return;
    }

    final data = stSnap.data()!;
    final List<dynamic> items = data['items'] as List? ?? [];
    final Set<String> initiallyApplied =
        (data['appliedIngredientIds'] as List? ?? [])
            .map((e) => e.toString())
            .toSet();
    final List<String> branchIds = List<String>.from(data['branchIds'] ?? []);
    final String targetBranch =
        InventoryBranchQueryHelper.requireSingleBranchId(
      branchIds,
      action: 'approving this stocktake',
    );
    final scopedBranchIds = [targetBranch];

    final pendingItems = <Map<String, dynamic>>[];
    for (final item in items) {
      if (item is! Map) continue;
      final ingId = item['ingredientId']?.toString() ?? '';
      if (ingId.isEmpty || initiallyApplied.contains(ingId)) continue;
      pendingItems.add(Map<String, dynamic>.from(item));
    }

    var anyApplied = initiallyApplied.isNotEmpty;
    try {
      // Execute in transactional chunks of 35 items with deterministic movement IDs
      // and per-item appliedIngredientIds checkpoints (INV-05).
      const int chunkSize = 35;
      for (int offset = 0; offset < pendingItems.length; offset += chunkSize) {
        final chunk = pendingItems.sublist(
            offset, min(offset + chunkSize, pendingItems.length));
        await _db.runTransaction<void>((tx) async {
          final liveStSnap = await tx.get(stRef);
          final liveApplied =
              (liveStSnap.data()?['appliedIngredientIds'] as List? ?? [])
                  .map((e) => e.toString())
                  .toSet();

          final snaps = <String, DocumentSnapshot<Map<String, dynamic>>>{};
          for (final item in chunk) {
            final ingId = item['ingredientId']?.toString() ?? '';
            if (ingId.isEmpty || liveApplied.contains(ingId)) continue;
            if (!snaps.containsKey(ingId)) {
              snaps[ingId] = await tx.get(_ingredientsCol.doc(ingId));
            }
          }

          final txWrites = <Function()>[];
          final chunkAppliedIds = <String>[];

          for (final item in chunk) {
            final ingredientId = item['ingredientId']?.toString() ?? '';
            if (ingredientId.isEmpty || liveApplied.contains(ingredientId)) {
              continue;
            }
            final ingSnap = snaps[ingredientId];
            final liveIngData = ingSnap?.data();
            if (ingSnap == null || !ingSnap.exists || liveIngData == null) {
              continue;
            }

            final actual = _safeDouble(item['actualCount']);
            final liveStock =
                _safeDouble((liveIngData['branchStocks'] as Map?)?[targetBranch]);
            final storedSystemStock = _safeDouble(item['systemStock']);
            final physicalDelta = actual - storedSystemStock;
            final rawNewStock = liveStock + physicalDelta;
            final newStock = max(0.0, rawNewStock);
            final wasClamped = rawNewStock < 0;

            if (physicalDelta != 0) {
              final updateData = <String, dynamic>{
                'branchStocks.$targetBranch': newStock,
                'updatedAt': FieldValue.serverTimestamp(),
              };
              var batchAllocations = <Map<String, dynamic>>[];
              if (liveIngData['isPerishable'] == true) {
                final costPerUnit = _safeDouble(liveIngData['costPerUnit']);
                final existingBatches = PerishableBatchUtils.batchesForBranch(
                    liveIngData, targetBranch);
                final mutation = physicalDelta > 0
                    ? PerishableBatchUtils.addBatch(
                        existingBatches,
                        quantity: physicalDelta,
                        branchId: targetBranch,
                        unit: (liveIngData['unit'] ?? '').toString(),
                        costPerUnit: costPerUnit,
                        receivedAt: TimeUtils.nowQatar(),
                        sourceType: 'stocktake_variance',
                        sourceId: stocktakeId,
                        status: PerishableBatchUtils.statusUnknownExpiry,
                        warning:
                            'Positive stocktake variance needs expiry review before use.',
                      )
                    : PerishableBatchUtils.consumeFifo(
                        existingBatches,
                        quantity: physicalDelta.abs(),
                        includeExpired: true,
                        includeUnknown: true,
                      );
                updateData['branchExpiryBatches.$targetBranch'] =
                    mutation.batches;
                batchAllocations = mutation.allocations;
              }
              txWrites.add(() => tx.update(ingSnap.reference, updateData));

              final movId =
                  'stocktake_${stocktakeId}_${_safeDocId(ingredientId)}';
              txWrites.add(() => tx.set(_movementsCol.doc(movId), {
                    'branchIds': scopedBranchIds,
                    'ingredientId': ingredientId,
                    'ingredientName': item['ingredientName'],
                    'movementType': 'stocktake',
                    'operationId': '${stocktakeId}_$ingredientId',
                    'sourceType': 'stocktake',
                    'sourceScreen': 'inventory_stocktake',
                    'quantity': physicalDelta,
                    'balanceBefore': liveStock,
                    'balanceAfter': newStock,
                    'referenceId': stocktakeId,
                    'reason': 'Stocktake Approval | ${item['reason'] ?? ''}',
                    if (wasClamped)
                      'warning':
                          'Stock clamped to 0 upon approval (stock dropped during approval delay)',
                    'recordedBy': approvedBy,
                    if (approvedByName?.trim().isNotEmpty ?? false)
                      'recordedByName': approvedByName!.trim(),
                    if (approvedByEmail?.trim().isNotEmpty ?? false)
                      'recordedByEmail': approvedByEmail!.trim(),
                    if (approvedByUid?.trim().isNotEmpty ?? false)
                      'recordedByUid': approvedByUid!.trim(),
                    if (batchAllocations.isNotEmpty)
                      'batchAllocations': batchAllocations,
                    'createdAt': FieldValue.serverTimestamp(),
                  }));
            }
            chunkAppliedIds.add(ingredientId);
          }

          for (final w in txWrites) {
            w();
          }
          if (chunkAppliedIds.isNotEmpty) {
            tx.update(stRef, {
              'appliedIngredientIds': FieldValue.arrayUnion(chunkAppliedIds),
              'updatedAt': FieldValue.serverTimestamp(),
            });
            anyApplied = true;
          }
        });
      }

      await stRef.update({
        'status': 'completed',
        'approvedBy': approvedBy,
        if (approvedByName?.trim().isNotEmpty ?? false)
          'approvedByName': approvedByName!.trim(),
        if (approvedByEmail?.trim().isNotEmpty ?? false)
          'approvedByEmail': approvedByEmail!.trim(),
        if (approvedByUid?.trim().isNotEmpty ?? false)
          'approvedByUid': approvedByUid!.trim(),
        'approvedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      // Never blindly revert partially committed stocktake approvals to
      // pending_approval (INV-05): mark partial_failed so retries resume ONLY
      // remaining unapplied items cleanly.
      await stRef.update({
        'status': anyApplied ? 'partial_failed' : 'pending_approval',
        'lastApprovalError': e.toString(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      rethrow;
    }
  }

  /// Resumes a stalled or partially failed stocktake application/approval
  /// without double-applying already committed ingredient adjustments.
  Future<void> resumeStocktake({
    required String stocktakeId,
    required String performedBy,
    String? performedByName,
    String? performedByEmail,
    String? performedByUid,
  }) async {
    await approveStocktake(
      stocktakeId,
      performedBy,
      approvedByName: performedByName,
      approvedByEmail: performedByEmail,
      approvedByUid: performedByUid,
    );
  }

  /// Rejects a pending stocktake without applying changes.
  Future<void> rejectStocktake(
    String stocktakeId,
    String rejectedBy,
    String reason, {
    String? rejectedByName,
    String? rejectedByEmail,
    String? rejectedByUid,
  }) async {
    await InventoryFeatureGuard.requireRouteKey(
      'stocktake',
      action: 'rejecting this stocktake',
    );
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'inventory.reject_stocktake',
        createdBy: rejectedBy,
        description: 'Reject stocktake $stocktakeId',
        idempotencyKey: 'reject_stocktake_$stocktakeId',
        payload: {
          'stocktakeId': stocktakeId,
          'rejectedBy': rejectedBy,
          'rejectedByName': rejectedByName,
          'rejectedByEmail': rejectedByEmail,
          'rejectedByUid': rejectedByUid,
          'reason': reason,
        },
      );
      return;
    }
    final stRef =
        _db.collection(AppConstants.collectionStocktakes).doc(stocktakeId);
    await _db.runTransaction((transaction) async {
      final snap = await transaction.get(stRef);
      if (!snap.exists) {
        throw StateError('Stocktake was not found. Refresh and try again.');
      }
      final status = (snap.data()?['status'] ?? '').toString();
      if (status == 'rejected') return;
      if (status != 'pending_approval') {
        throw StateError(
          'This stocktake has already been handled. Refresh and try again.',
        );
      }
      transaction.update(stRef, {
        'status': 'rejected',
        'rejectedBy': rejectedBy,
        if (rejectedByName?.trim().isNotEmpty ?? false)
          'rejectedByName': rejectedByName!.trim(),
        if (rejectedByEmail?.trim().isNotEmpty ?? false)
          'rejectedByEmail': rejectedByEmail!.trim(),
        if (rejectedByUid?.trim().isNotEmpty ?? false)
          'rejectedByUid': rejectedByUid!.trim(),
        'rejectionReason': reason,
        'rejectedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  static String displayError(dynamic error) {
    final message = error.toString();
    final lower = message.toLowerCase();
    if (lower.contains('permission-denied')) {
      return 'Your current access does not allow this inventory action.';
    }
    if (lower.contains('unavailable') ||
        lower.contains('network') ||
        lower.contains('offline')) {
      return 'Inventory could not be saved because the connection is unavailable. Please reconnect and try again.';
    }
    if (lower.contains('single branch') || lower.contains('select a branch')) {
      return 'Select one branch before continuing.';
    }
    if (lower.contains('dart exception') ||
        lower.contains('firebase internal') ||
        lower.contains('internal')) {
      return 'Inventory could not be saved right now. Refresh the screen and try again.';
    }
    return message
        .replaceFirst('Exception: ', '')
        .replaceFirst('Invalid argument(s): ', '');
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
    final cleanOrderId = orderId.trim();
    // ── Per-order in-flight guard ────────────────────────────────────
    // Prevents duplicate deductions when status events fire multiple times
    // (e.g. listener restarts, app resume, rapid tab switches).
    if (_inFlightDeductions.contains(cleanOrderId)) {
      debugPrint(
          '⏭️ [INVENTORY DEDUCTION] Skipping: deduction already in-flight for orderId=$cleanOrderId');
      return;
    }
    _inFlightDeductions.add(cleanOrderId);
    debugPrint(
        '🔍 [INVENTORY DEDUCTION] deductForOrder initiated: orderId=$cleanOrderId, branchIds=$branchIds, recordedBy=$recordedBy');
    try {
      await _deductForOrderInternal(
        orderId: cleanOrderId,
        branchIds: branchIds,
        recordedBy: recordedBy,
      );
    } finally {
      _inFlightDeductions.remove(cleanOrderId);
    }
  }

  /// Internal implementation called exclusively by [deductForOrder].
  Future<void> _deductForOrderInternal({
    required String orderId,
    required List<String> branchIds,
    required String recordedBy,
  }) async {
    final stockControlStatus =
        await InventoryFeatureGuard.checkRecipeStockControl(
      action: 'deducting order inventory',
    );
    if (stockControlStatus == RecipeStockControlStatus.disabled) {
      debugPrint(
        '🔍 [INVENTORY DEDUCTION] Bypassing ingredient deduction because Recipe-Based Stock Control is disabled.',
      );
      return;
    }
    if (stockControlStatus == RecipeStockControlStatus.unavailable) {
      debugPrint(
        '⚠️ [INVENTORY DEDUCTION] Feature config unavailable for orderId=$orderId. Scheduling retry.',
      );
      await _queueOrderRetryWithReviewState(
        orderId: orderId,
        branchIds: branchIds,
        recordedBy: recordedBy,
        type: 'inventory.deduct_order',
        status: 'retry_scheduled',
        reason: 'Feature configuration is temporarily unavailable.',
      );
      return;
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      debugPrint(
          '🔍 [INVENTORY DEDUCTION] Device is offline. Queuing deduction operation offline for orderId=$orderId');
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
    int attempt = 0;
    bool success = false;
    while (!success && attempt < 3) {
      attempt++;
      try {
        // ━━ Pre-fetch order items to resolve fallback recipe IDs BEFORE the
        // transaction starts. Firestore transactions abort on any non-transactional
        // read that happens inside the transaction body.
        Map<String, String> fallbackRecipeIds = const {};
        Set<String> preFetchedItemIds = const {};
        final orderSnap = await _db
            .collection(AppConstants.collectionOrders)
            .doc(orderId)
            .get()
            .timeout(const Duration(seconds: 10));
        if (orderSnap.exists) {
          final data = orderSnap.data()!;
          final isDeducted = data['inventoryDeducted'] == true;
          debugPrint(
              '🔍 [INVENTORY DEDUCTION] orderDoc fetched. exists=true, inventoryDeducted=$isDeducted');
          if (!isDeducted) {
            final rawData = data['items'] ?? data['orderItems'] ?? [];
            final rawItems =
                List<dynamic>.from(rawData is Iterable ? rawData : []);
            final mappedItems = _mapList(rawItems);
            debugPrint(
                '🔍 [INVENTORY DEDUCTION] Pre-fetching fallback recipe IDs for ${rawItems.length} items');
            final resolution = await _resolveFallbackRecipeIds(mappedItems);
            if (resolution.hasFailures) {
              // INV-03: Never mark an order inventoryDeducted=true when any
              // recipe lookup failed; flag pending_review and enqueue retry.
              await _queueOrderRetryWithReviewState(
                orderId: orderId,
                branchIds: branchIds.isNotEmpty
                    ? branchIds
                    : List<String>.from(data['branchIds'] ?? const []),
                recordedBy: recordedBy,
                type: 'inventory.deduct_order',
                status: 'pending_review',
                unresolvedItemIds: resolution.failedItemIds,
                reason:
                    'Fallback recipe lookup failed for: ${resolution.failedItemIds.join(', ')}',
              );
              return;
            }
            fallbackRecipeIds = resolution.recipeIds;
            preFetchedItemIds = mappedItems
                .map((i) =>
                    (i['menuItemId'] ?? i['itemId'] ?? i['productId'] ?? '')
                        .toString()
                        .trim())
                .toSet();
            debugPrint(
                '🔍 [INVENTORY DEDUCTION] Pre-fetch fallback recipe IDs resolved: $fallbackRecipeIds');
          }
        } else {
          debugPrint(
              '⚠️ [INVENTORY DEDUCTION] orderDoc for orderId=$orderId does not exist in Firestore!');
        }

        debugPrint(
            '🔍 [INVENTORY DEDUCTION] Opening Firestore transaction for orderId=$orderId (Attempt $attempt)');
        await _db.runTransaction<void>((transaction) async {
          await performDeductionInTransaction(
            transaction: transaction,
            orderId: orderId,
            branchIds: branchIds,
            recordedBy: recordedBy,
            fallbackRecipeIds: fallbackRecipeIds,
            preFetchedItemIds: preFetchedItemIds,
          );
        }).timeout(const Duration(seconds: 30));
        debugPrint(
            '🔍 [INVENTORY DEDUCTION] Firestore transaction completed successfully for orderId=$orderId');
        success = true;
      } catch (e, stack) {
        if (e is StateError && e.message == 'STALE_PREFETCH') {
          debugPrint('🔄 [INVENTORY DEDUCTION] Stale pre-fetch detected, retrying (attempt $attempt)...');
          if (attempt >= 3) {
            debugPrint('❌ [INVENTORY DEDUCTION] Max retries reached for orderId=$orderId');
          }
          continue;
        }
        debugPrint('❌ InventoryService.deductForOrder error: $e\n$stack');
        // Resilient failover under massive load: If Firestore transaction aborts,
        // times out, or encounters lock contention from parallel orders,
        // enqueue into OfflineInventoryQueue so deductions are processed sequentially without data loss.
        try {
          debugPrint('🔄 [INVENTORY DEDUCTION] Enqueuing resilient deduction for orderId=$orderId via OfflineInventoryQueue');
          await OfflineInventoryQueue.queueOperation(
            type: 'inventory.deduct_order',
            branchIds: branchIds,
            createdBy: recordedBy,
            description: 'Resilient order inventory deduction $orderId',
            idempotencyKey: 'deduct_order_$orderId',
            payload: {
              'orderId': orderId,
              'branchIds': branchIds,
              'recordedBy': recordedBy,
            },
          );
        } catch (queueErr) {
          debugPrint('⚠️ [INVENTORY DEDUCTION] Failed to queue deduction fallback: $queueErr');
        }
        break;
      }
    }
  }

  /// Core logic for inventory deduction that can be used within an existing transaction.
  /// INDUSTRY GRADE: Ensures atomicity when bundled with order status updates.
  Future<void> performDeductionInTransaction({
    required Transaction transaction,
    required String orderId,
    required List<String> branchIds,
    required String recordedBy,

    /// Pre-fetched fallback map (menuItemId → recipeId) obtained OUTSIDE the
    /// transaction. Must be pre-fetched by the caller before runTransaction.
    Map<String, String> fallbackRecipeIds = const {},
    Set<String>? preFetchedItemIds,
  }) async {
    final orderRef = _db.collection(AppConstants.collectionOrders).doc(orderId);
    final orderSnap = await transaction.get(orderRef);

    if (!orderSnap.exists) return;
    final orderData = orderSnap.data()!;

    // Guard: already deducted
    if (orderData['inventoryDeducted'] == true) return;

    final rawData = orderData['items'] ?? orderData['orderItems'] ?? [];
    final rawItems = List<dynamic>.from(rawData is Iterable ? rawData : []);
    final String? bulkOrderId = orderData['bulkOrderId']?.toString();

    if (rawItems.isNotEmpty) {
      await deductItemsInTransaction(
        transaction: transaction,
        items: _mapList(rawItems),
        branchIds: branchIds.isNotEmpty
            ? branchIds
            : List<String>.from(orderData['branchIds'] ?? []),
        orderId: orderId,
        recordedBy: recordedBy,
        bulkOrderId: bulkOrderId,
        // Forward the pre-fetched map — never call _resolveFallbackRecipeIds
        // inside a running Firestore transaction.
        fallbackRecipeIds: fallbackRecipeIds,
        preFetchedItemIds: preFetchedItemIds,
      );
    }

    transaction.update(orderRef, {
      'inventoryDeducted': true,
      'inventoryDeductedAt': FieldValue.serverTimestamp(),
      'inventoryDeductionStatus': 'completed',
    });
  }

  /// Deducts a specific list of items in a transaction.
  /// Useful for "append order" flows or direct item deductions.
  ///
  /// IMPORTANT: [fallbackRecipeIds] MUST be pre-fetched by the caller BEFORE
  /// the Firestore transaction starts using [resolveFallbackRecipeIdsForItems].
  /// Never call this from inside a transaction without supplying the map —
  /// Firestore aborts any transaction that makes non-transactional reads.
  Future<void> deductItemsInTransaction({
    required Transaction transaction,
    required List<Map<String, dynamic>> items,
    required List<String> branchIds,
    required String orderId,
    required String recordedBy,
    String batchKey = 'main',
    String reason = 'Inventory deduction',
    String? bulkOrderId,
    Map<String, String> fallbackRecipeIds = const {},
    Set<String>? preFetchedItemIds,
  }) async {
    await _applyInventoryDeltaInTransaction(
      transaction: transaction,
      items: items,
      branchIds: branchIds,
      orderId: orderId,
      recordedBy: recordedBy,
      movementType: bulkOrderId != null && bulkOrderId.isNotEmpty ? 'bulk_order_fulfillment' : 'order_deduction',
      reason: reason,
      batchKey: batchKey,
      direction: -1,
      bulkOrderId: bulkOrderId,
      fallbackRecipeIds: fallbackRecipeIds,
      preFetchedItemIds: preFetchedItemIds,
    );
  }

  Future<void> _queueOrderRetryWithReviewState({
    required String orderId,
    required List<String> branchIds,
    required String recordedBy,
    required String type,
    required String status,
    required String reason,
    List<String> unresolvedItemIds = const [],
  }) async {
    try {
      await _db.collection(AppConstants.collectionOrders).doc(orderId).set({
        if (type == 'inventory.deduct_order') 'inventoryDeducted': false,
        'inventoryDeductionStatus': status,
        'requiresInventoryReview': true,
        'inventoryDeductionError': reason,
        if (unresolvedItemIds.isNotEmpty)
          'unresolvedInventoryItemIds': unresolvedItemIds,
      }, SetOptions(merge: true));
    } catch (_) {}
    try {
      await OfflineInventoryQueue.queueOperation(
        type: type,
        branchIds: branchIds,
        createdBy: recordedBy,
        description: 'Retry inventory sync ($status) for $orderId',
        idempotencyKey: '${type.replaceAll('.', '_')}_$orderId',
        payload: {
          'orderId': orderId,
          'branchIds': branchIds,
          'recordedBy': recordedBy,
        },
      );
    } catch (_) {}
  }

  /// Restores ingredient stock for a cancelled order or item.
  /// Reverts the deductions made by [deductItemsInTransaction].
  Future<void> restoreForOrder({
    required String orderId,
    required List<String> branchIds,
    required String recordedBy,
  }) async {
    final stockControlStatus =
        await InventoryFeatureGuard.checkRecipeStockControl(
      action: 'restoring order inventory',
    );
    if (stockControlStatus == RecipeStockControlStatus.disabled) {
      debugPrint(
        '🔍 [INVENTORY RESTORATION] Bypassing ingredient restoration because Recipe-Based Stock Control is disabled.',
      );
      return;
    }
    if (stockControlStatus == RecipeStockControlStatus.unavailable) {
      await _queueOrderRetryWithReviewState(
        orderId: orderId,
        branchIds: branchIds,
        recordedBy: recordedBy,
        type: 'inventory.restore_order',
        status: 'retry_scheduled',
        reason: 'Feature configuration is temporarily unavailable.',
      );
      return;
    }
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
      // ━━ Pre-fetch order items to resolve fallback recipe IDs BEFORE the
      // transaction starts (same pattern as deductForOrder).
      Map<String, String> fallbackRecipeIds = const {};
      final orderSnap = await _db
          .collection(AppConstants.collectionOrders)
          .doc(orderId)
          .get()
          .timeout(const Duration(seconds: 10));
      if (orderSnap.exists) {
        final data = orderSnap.data()!;
        if (data['inventoryDeducted'] == true &&
            data['inventoryRestored'] != true) {
          final rawData = data['items'] ?? data['orderItems'] ?? [];
          final rawItems =
              List<dynamic>.from(rawData is Iterable ? rawData : []);
          final resolution = await _resolveFallbackRecipeIds(_mapList(rawItems));
          if (resolution.hasFailures) {
            await _queueOrderRetryWithReviewState(
              orderId: orderId,
              branchIds: branchIds.isNotEmpty
                  ? branchIds
                  : List<String>.from(data['branchIds'] ?? const []),
              recordedBy: recordedBy,
              type: 'inventory.restore_order',
              status: 'pending_review',
              unresolvedItemIds: resolution.failedItemIds,
              reason:
                  'Fallback recipe lookup failed during restoration for: ${resolution.failedItemIds.join(', ')}',
            );
            return;
          }
          fallbackRecipeIds = resolution.recipeIds;
        }
      }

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
            // Forward the pre-fetched map — must not call _resolveFallbackRecipeIds
            // inside a running Firestore transaction.
            fallbackRecipeIds: fallbackRecipeIds,
          );
        }

        transaction.update(orderRef, {'inventoryRestored': true});
      }).timeout(const Duration(seconds: 30));
    } catch (e, stack) {
      debugPrint('❌ InventoryService.restoreForOrder error: $e\n$stack');
    }
  }

  /// Restores stock for a specific list of items in a transaction.
  ///
  /// IMPORTANT: [fallbackRecipeIds] MUST be pre-fetched by the caller BEFORE
  /// the Firestore transaction starts. Never call _resolveFallbackRecipeIds
  /// inside a running transaction.
  Future<void> restoreItemsInTransaction({
    required Transaction transaction,
    required List<Map<String, dynamic>> items,
    required List<String> branchIds,
    required String orderId,
    required String recordedBy,
    required String reason,
    String batchKey = 'main',
    Map<String, String> fallbackRecipeIds = const {},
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
      fallbackRecipeIds: fallbackRecipeIds,
    );
  }

  /// Restores inventory for specific cancelled or voided items outside an existing
  /// transaction, pre-resolving recipes to ensure Firestore transaction safety.
  Future<void> restoreSpecificItems({
    required String orderId,
    required List<Map<String, dynamic>> items,
    required List<String> branchIds,
    required String recordedBy,
    String reason = 'Dish cancellation restoration',
  }) async {
    final allowsIntegration =
        await InventoryFeatureGuard.isRecipeStockControlEnabled(
      action: 'restoring item inventory',
    );
    if (!allowsIntegration || items.isEmpty) return;

    try {
      final resolution = await _resolveFallbackRecipeIds(items);
      if (resolution.hasFailures) {
        throw StateError(
          'Fallback recipe lookup failed for: ${resolution.failedItemIds.join(', ')}',
        );
      }
      await _db.runTransaction<void>((transaction) async {
        await restoreItemsInTransaction(
          transaction: transaction,
          items: items,
          branchIds: branchIds,
          orderId: orderId,
          recordedBy: recordedBy,
          reason: reason,
          batchKey:
              'dish_cancellation_${DateTime.now().millisecondsSinceEpoch}',
          fallbackRecipeIds: resolution.recipeIds,
        );
      }).timeout(const Duration(seconds: 15));
    } catch (e, stack) {
      debugPrint('❌ InventoryService.restoreSpecificItems error: $e\n$stack');
    }
  }

  /// Pre-fetches a map of menuItemId → recipeId for items that do not have
  /// a recipeId field stored directly on the order item. Distinguishes
  /// "no recipe configured" from query lookup failures (INV-03).
  Future<RecipeResolutionResult> _resolveFallbackRecipeIds(
    List<Map<String, dynamic>> items,
  ) async {
    final result = <String, String>{};
    final failedIds = <String>{};
    final futures = <Future<void>>[];
    for (final item in items) {
      final menuItemId =
          (item['menuItemId'] ?? item['itemId'] ?? item['productId'] ?? '')
              .toString()
              .trim();
      if (menuItemId.isNotEmpty) {
        futures.add(() async {
          try {
            // Only query if the item does not already carry a recipeId
            final embeddedRecipeId = (item['recipeId'] ?? '').toString().trim();
            if (embeddedRecipeId.isNotEmpty) {
              return;
            }
            final q = await _db
                .collection(AppConstants.collectionRecipes)
                .where('linkedMenuItemId', isEqualTo: menuItemId)
                .where('isActive', isEqualTo: true)
                .limit(1)
                .get();
            if (q.docs.isNotEmpty) {
              result[menuItemId] = q.docs.first.id;
            }
          } catch (e) {
            failedIds.add(menuItemId);
            debugPrint(
                '⚠️ InventoryService._resolveFallbackRecipeIds: $menuItemId → $e');
          }
        }());
      }

      // Also scan addons on this item for linked recipes
      final rawAddons = item['addons'] ?? item['addOns'] ?? item['modifiers'] ?? item['extras'];
      if (rawAddons is Iterable) {
        for (final rawAddon in rawAddons) {
          if (rawAddon is! Map) continue;
          final addonId = rawAddon['id']?.toString().trim() ?? '';
          final addonRecipeId = (rawAddon['recipeId'] ?? '').toString().trim();
          if (addonRecipeId.isEmpty && addonId.isNotEmpty) {
            futures.add(() async {
              try {
                final q = await _db
                    .collection(AppConstants.collectionRecipes)
                    .where('linkedMenuItemId', isEqualTo: addonId)
                    .where('isActive', isEqualTo: true)
                    .limit(1)
                    .get();
                if (q.docs.isNotEmpty) {
                  result['addon_$addonId'] = q.docs.first.id;
                }
              } catch (e) {
                failedIds.add('addon_$addonId');
                debugPrint(
                    '⚠️ InventoryService._resolveFallbackRecipeIds addon: $addonId → $e');
              }
            }());
          }
        }
      }
    }
    await Future.wait(futures);
    return RecipeResolutionResult(
      recipeIds: result,
      failedItemIds: failedIds.toList(growable: false),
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
    String? bulkOrderId,
    Map<String, String> fallbackRecipeIds = const {},
    Set<String>? preFetchedItemIds,
  }) async {
    final normalizedBatchKey =
        batchKey.trim().isEmpty ? 'main' : batchKey.trim();
    final orderDocRef =
        _db.collection(AppConstants.collectionOrders).doc(orderId);
    final operationRef = orderDocRef
        .collection('inventoryOperations')
        .doc('${movementType}_$normalizedBatchKey');

    final operationSnap = await transaction.get(operationRef);
    if (operationSnap.exists && operationSnap.data()?['applied'] == true) {
      return;
    }
    final restoreAllocationsByIngredient =
        <String, List<Map<String, dynamic>>>{};
    final restorePortionDeductionsByMenuItem = <String, Map<String, dynamic>>{};
    if (direction > 0) {
      final deductionSnap = await transaction.get(orderDocRef
          .collection('inventoryOperations')
          .doc('order_deduction_$normalizedBatchKey'));
      restoreAllocationsByIngredient.addAll(_batchAllocationsByIngredient(
        deductionSnap.data()?['batchAllocationsByIngredient'],
      ));
      final rawPortions = deductionSnap.data()?['portionDeductionsByMenuItem'];
      if (rawPortions is Map) {
        rawPortions.forEach((key, val) {
          if (key != null && val is Map) {
            restorePortionDeductionsByMenuItem[key.toString()] =
                Map<String, dynamic>.from(val);
          }
        });
      }
    }
    List<Map<String, dynamic>> consumeRestoreAllocs(
      String ingredientId,
      double targetQty,
    ) {
      final pool = restoreAllocationsByIngredient[ingredientId];
      if (pool == null || pool.isEmpty || targetQty <= 0) {
        return const <Map<String, dynamic>>[];
      }
      final taken = <Map<String, dynamic>>[];
      var rem = targetQty;
      for (final entry in pool) {
        if (rem <= 0.00001) break;
        final avail = _safeDouble(entry['quantity']);
        if (avail <= 0.00001) continue;
        final use = min(avail, rem);
        entry['quantity'] = max(0.0, avail - use);
        rem -= use;
        taken.add({...entry, 'quantity': use});
      }
      return taken;
    }
    final targetBranch = InventoryBranchQueryHelper.requireSingleBranchId(
      branchIds,
      action: 'posting inventory for this order',
    );

    final Map<String, double> runningBalances = {};
    final Map<String, double> runningPosPortions = {};
    final Map<String, Map<String, double>> runningBulkPortions = {};
    final Map<String, List<Map<String, dynamic>>> runningBatches = {};
    final Map<String, List<Map<String, dynamic>>> operationBatchAllocations =
        {};
    final Map<String, Map<String, dynamic>> operationPortionDeductions = {};
    final List<Function()> pendingWrites = [];

    for (int itemIndex = 0; itemIndex < items.length; itemIndex++) {
      final item = items[itemIndex];
      final menuItemId =
          (item['menuItemId'] ?? item['itemId'] ?? item['productId'] ?? '')
              .toString()
              .trim();
      final rawQty = item['quantity'];
      final double initialItemQuantity = (rawQty == null || rawQty.toString().trim().isEmpty)
          ? 1.0
          : _safeDouble(rawQty, fallback: 0.0);
      double remainingItemQuantity = initialItemQuantity;
      debugPrint(
          '🔍 [INVENTORY DEDUCTION] Processing itemIndex=$itemIndex: menuItemId=$menuItemId, quantity=$remainingItemQuantity, direction=$direction');
      if (menuItemId.isEmpty || remainingItemQuantity <= 0) {
        debugPrint(
            '🔍 [INVENTORY DEDUCTION] Skipping item: menuItemId is empty or quantity <= 0');
        continue;
      }

      final menuRef =
          _db.collection(AppConstants.collectionMenuItems).doc(menuItemId);
      final menuSnap = await transaction.get(menuRef);
      final menuData = menuSnap.exists ? menuSnap.data() : null;
      debugPrint(
          '🔍 [INVENTORY DEDUCTION] menuDoc fetch complete. exists=${menuSnap.exists}');

      // Validate pre-fetch staleness
      if (preFetchedItemIds != null && !preFetchedItemIds.contains(menuItemId)) {
        throw StateError('STALE_PREFETCH');
      }

      // ── Defer ALL prepared-portion writes via pendingWrites until every read
      // across items/recipes/ingredients finishes (INV-04). ──
      if (menuData != null && direction < 0) {
        if (bulkOrderId != null && bulkOrderId.isNotEmpty) {
          final resolvedKey = DishStockService.findBulkOrderStockKey(
            menuData,
            targetBranch,
            bulkOrderId,
          );
          final double initialBulkStock =
              DishStockService.getBulkOrderStockFromData(
            menuData,
            targetBranch,
            bulkOrderId,
          );
          final double bulkStock = (resolvedKey != null)
              ? (runningBulkPortions[menuItemId]?[resolvedKey] ??
                  initialBulkStock)
              : initialBulkStock;
          if (bulkStock > 0) {
            final double portionDeductQty =
                remainingItemQuantity.clamp(0.0, bulkStock).toDouble();
            if (resolvedKey != null) {
              runningBulkPortions.putIfAbsent(menuItemId, () => {});
              runningBulkPortions[menuItemId]![resolvedKey] =
                  max(0.0, bulkStock - portionDeductQty);
            }
            final itemTitle =
                (menuData['name'] ?? item['name'] ?? menuItemId).toString();
            final dishMovRef = _movementsCol.doc(
              'dish_${_safeDocId(orderId)}_${normalizedBatchKey}_${itemIndex}_bulk_${_safeDocId(menuItemId)}',
            );
            pendingWrites.add(() {
              DishStockService.decrementOnSale(
                transaction,
                menuItemId: menuItemId,
                branchId: targetBranch,
                quantity: portionDeductQty,
                purpose: DishStockService.purposeBulkOrder,
                linkedBulkOrderId: bulkOrderId,
                resolvedKey: resolvedKey,
              );
              transaction.set(dishMovRef, {
                'branchIds': branchIds,
                'menuItemId': menuItemId,
                'ingredientName': itemTitle,
                'movementType': 'order_deduction',
                'itemType': AppConstants.transferItemTypeDish,
                'quantity': -portionDeductQty,
                'unit': 'portions',
                'balanceBefore': bulkStock,
                'balanceAfter': max(0.0, bulkStock - portionDeductQty),
                'referenceId': orderId,
                'reason': 'POS portion deduction (bulk order $bulkOrderId)',
                'recordedBy': recordedBy,
                'createdAt': FieldValue.serverTimestamp(),
              });
            });

            operationPortionDeductions[menuItemId] = {
              'quantity':
                  ((operationPortionDeductions[menuItemId]?['quantity'] as num?)
                              ?.toDouble() ??
                          0.0) +
                      portionDeductQty,
              'purpose': DishStockService.purposeBulkOrder,
              'linkedBulkOrderId': resolvedKey ?? bulkOrderId,
            };
            remainingItemQuantity -= portionDeductQty;
          }

          if (remainingItemQuantity > 0) {
            final sellableStock = runningPosPortions[menuItemId] ??
                DishStockService.getSellableStockConsideringInTransit(
                    menuData, targetBranch);
            if (sellableStock > 0) {
              final double portionDeductQty =
                  remainingItemQuantity.clamp(0.0, sellableStock).toDouble();
              runningPosPortions[menuItemId] =
                  max(0.0, sellableStock - portionDeductQty);
              final itemTitle =
                  (menuData['name'] ?? item['name'] ?? menuItemId).toString();
              final dishMovRef = _movementsCol.doc(
                'dish_${_safeDocId(orderId)}_${normalizedBatchKey}_${itemIndex}_pos_${_safeDocId(menuItemId)}',
              );
              pendingWrites.add(() {
                DishStockService.decrementOnSale(
                  transaction,
                  menuItemId: menuItemId,
                  branchId: targetBranch,
                  quantity: portionDeductQty,
                  purpose: DishStockService.purposePosOrOnline,
                );
                transaction.set(dishMovRef, {
                  'branchIds': branchIds,
                  'menuItemId': menuItemId,
                  'ingredientName': itemTitle,
                  'movementType': 'order_deduction',
                  'itemType': AppConstants.transferItemTypeDish,
                  'quantity': -portionDeductQty,
                  'unit': 'portions',
                  'balanceBefore': sellableStock,
                  'balanceAfter': max(0.0, sellableStock - portionDeductQty),
                  'referenceId': orderId,
                  'reason':
                      'POS prepared portion deduction (bulk order general fallback)',
                  'recordedBy': recordedBy,
                  'createdAt': FieldValue.serverTimestamp(),
                });
              });

              operationPortionDeductions['${menuItemId}_pos'] = {
                'quantity': ((operationPortionDeductions['${menuItemId}_pos']
                                ?['quantity'] as num?)
                            ?.toDouble() ??
                        0.0) +
                    portionDeductQty,
                'purpose': DishStockService.purposePosOrOnline,
              };
              remainingItemQuantity -= portionDeductQty;
            }
          }
        } else {
          final sellableStock = runningPosPortions[menuItemId] ??
              DishStockService.getSellableStockConsideringInTransit(
                  menuData, targetBranch);
          if (sellableStock > 0) {
            final double portionDeductQty =
                remainingItemQuantity.clamp(0.0, sellableStock).toDouble();
            runningPosPortions[menuItemId] =
                max(0.0, sellableStock - portionDeductQty);
            final itemTitle =
                (menuData['name'] ?? item['name'] ?? menuItemId).toString();
            final dishMovRef = _movementsCol.doc(
              'dish_${_safeDocId(orderId)}_${normalizedBatchKey}_${itemIndex}_${_safeDocId(menuItemId)}',
            );
            pendingWrites.add(() {
              DishStockService.decrementOnSale(
                transaction,
                menuItemId: menuItemId,
                branchId: targetBranch,
                quantity: portionDeductQty,
              );
              transaction.set(dishMovRef, {
                'branchIds': branchIds,
                'menuItemId': menuItemId,
                'ingredientName': itemTitle,
                'movementType': 'order_deduction',
                'itemType': AppConstants.transferItemTypeDish,
                'quantity': -portionDeductQty,
                'unit': 'portions',
                'balanceBefore': sellableStock,
                'balanceAfter': max(0.0, sellableStock - portionDeductQty),
                'referenceId': orderId,
                'reason': 'POS portion deduction',
                'recordedBy': recordedBy,
                'createdAt': FieldValue.serverTimestamp(),
              });
            });

            operationPortionDeductions[menuItemId] = {
              'quantity':
                  ((operationPortionDeductions[menuItemId]?['quantity'] as num?)
                              ?.toDouble() ??
                          0.0) +
                      portionDeductQty,
              'purpose': DishStockService.purposePosOrOnline,
            };
            remainingItemQuantity -= portionDeductQty;
          }
        }
      } else if (menuData != null && direction > 0) {
        // Restore both primary key and bulk fallback key (${menuItemId}_pos),
        // decrementing the remaining pool so duplicate lines never double-restore.
        final restoreKeys = <String>[menuItemId, '${menuItemId}_pos'];
        for (final rk in restoreKeys) {
          if (remainingItemQuantity <= 0.00001) break;
          final portionDeduction = restorePortionDeductionsByMenuItem[rk];
          if (portionDeduction == null) continue;
          final double availRestore = _safeDouble(portionDeduction['quantity']);
          if (availRestore <= 0.00001) continue;
          final double portionRestoreQty =
              min(remainingItemQuantity, availRestore);
          portionDeduction['quantity'] = max(0.0, availRestore - portionRestoreQty);
          final String restorePurpose =
              (portionDeduction['purpose'] ?? DishStockService.purposePosOrOnline)
                  .toString();
          final String? restoreBulkOrderId =
              portionDeduction['linkedBulkOrderId']?.toString();

          final double balanceBefore =
              restorePurpose == DishStockService.purposeBulkOrder &&
                      restoreBulkOrderId != null
                  ? (runningBulkPortions[menuItemId]?[restoreBulkOrderId] ??
                      DishStockService.getBulkOrderStockFromData(
                          menuData, targetBranch, restoreBulkOrderId))
                  : (runningPosPortions[menuItemId] ??
                      DishStockService.getSellableStockFromData(
                          menuData, targetBranch));
          if (restorePurpose == DishStockService.purposeBulkOrder &&
              restoreBulkOrderId != null) {
            runningBulkPortions.putIfAbsent(menuItemId, () => {});
            runningBulkPortions[menuItemId]![restoreBulkOrderId] =
                balanceBefore + portionRestoreQty;
          } else {
            runningPosPortions[menuItemId] =
                balanceBefore + portionRestoreQty;
          }
          final itemTitle =
              (menuData['name'] ?? item['name'] ?? menuItemId).toString();
          final dishRestoreMovRef = _movementsCol.doc(
            'dish_restore_${_safeDocId(orderId)}_${normalizedBatchKey}_${itemIndex}_${_safeDocId(rk)}',
          );
          pendingWrites.add(() {
            DishStockService.restorePortions(
              transaction,
              menuItemId: menuItemId,
              branchId: targetBranch,
              quantity: portionRestoreQty,
              purpose: restorePurpose,
              linkedBulkOrderId: restoreBulkOrderId,
            );
            transaction.set(dishRestoreMovRef, {
              'branchIds': branchIds,
              'menuItemId': menuItemId,
              'ingredientName': itemTitle,
              'movementType': 'order_restoration',
              'itemType': AppConstants.transferItemTypeDish,
              'quantity': portionRestoreQty,
              'unit': 'portions',
              'balanceBefore': balanceBefore,
              'balanceAfter': balanceBefore + portionRestoreQty,
              'referenceId': orderId,
              'reason': 'Order cancellation dish portion restoration',
              'recordedBy': recordedBy,
              'createdAt': FieldValue.serverTimestamp(),
            });
          });
          remainingItemQuantity -= portionRestoreQty;
        }
      }

      var recipeId = (item['recipeId'] ?? menuData?['recipeId'] ?? '').toString().trim();
      DocumentSnapshot<Map<String, dynamic>>? recipeSnap;

      if (recipeId.isNotEmpty) {
        debugPrint(
            '🔍 [INVENTORY DEDUCTION] RecipeId $recipeId found for menuItemId=$menuItemId. Fetching...');
        final recipeRef =
            _db.collection(AppConstants.collectionRecipes).doc(recipeId);
        recipeSnap = await transaction.get(recipeRef);
        if (!recipeSnap.exists) {
          debugPrint(
              '🔍 [INVENTORY DEDUCTION] Direct recipe document does not exist for recipeId=$recipeId');
          recipeSnap = null;
        }
      }

      // ── Fallback: look up by linkedMenuItemId pre-fetched outside transaction ──
      if (recipeSnap == null) {
        final fallbackId = fallbackRecipeIds[menuItemId]?.trim() ?? '';
        debugPrint(
            '🔍 [INVENTORY DEDUCTION] Attempting fallback recipe lookup. fallbackId=$fallbackId');
        if (fallbackId.isNotEmpty) {
          final recipeRef =
              _db.collection(AppConstants.collectionRecipes).doc(fallbackId);
          recipeSnap = await transaction.get(recipeRef);
          if (recipeSnap.exists) {
            recipeId = fallbackId;
            debugPrint(
                '🔍 [INVENTORY DEDUCTION] Fallback recipe document resolved and exists for recipeId=$recipeId');
          } else {
            debugPrint(
                '🔍 [INVENTORY DEDUCTION] Fallback recipe document does not exist for recipeId=$fallbackId');
            recipeSnap = null;
          }
        }
      }

      Future<void> deductIngredientLines({
        required List<Map<String, dynamic>> ingredientsToDeduct,
        required double multiplier,
        required String sourceName,
        required String deductionReason,
        String? linkedRecipeId,
        String? addonId,
      }) async {
        for (final ri in ingredientsToDeduct) {
          final ingredientId = (ri['ingredientId'] ?? '').toString().trim();
          if (ingredientId.isEmpty) continue;

          final double recipeQty = _safeDouble(
              ri['quantity'] ?? ri['ingredientQuantity'] ?? ri['qty']);
          final String recipeUnit = (ri['unit'] ?? ri['ingredientUnit'] ?? '')
              .toString()
              .trim();

          final ingRef = _ingredientsCol.doc(ingredientId);
          final ingSnap = await transaction.get(ingRef);
          if (!ingSnap.exists) continue;

          final ingData = ingSnap.data()!;
          final String ingUnit = (ingData['unit'] ?? '').toString();
          final branchStocks = ingData['branchStocks'] as Map? ?? {};

          final double before = runningBalances[ingredientId] ??
              _safeDouble(branchStocks[targetBranch]);

          double adjustedQty = recipeQty * multiplier;
          if (recipeUnit.isNotEmpty && recipeUnit != ingUnit) {
            final converted =
                IngredientService.convertUnit(adjustedQty, recipeUnit, ingUnit);
            if (converted == null) continue;
            adjustedQty = converted;
          }

          // Account for preparation/trim yield loss when deducting raw inventory
          final rawYield = (ri['yieldPercent'] as num?)?.toDouble() ??
              (ingData['yieldPercent'] as num?)?.toDouble() ??
              100.0;
          final effectiveYield =
              (rawYield > 0 && rawYield <= 100) ? rawYield / 100.0 : 1.0;
          adjustedQty = adjustedQty / effectiveYield;

          if (adjustedQty <= 0) continue;

          var effectiveQty = adjustedQty;
          var batchAllocations = <Map<String, dynamic>>[];
          List<Map<String, dynamic>>? updatedBatches;
          var batchWarning = '';
          final isPerishable = ingData['isPerishable'] == true;
          if (isPerishable) {
            final existingBatches = runningBatches[ingredientId] ??
                PerishableBatchUtils.batchesForBranch(ingData, targetBranch);
            final mutation = direction < 0
                ? PerishableBatchUtils.consumeFifo(
                    existingBatches,
                    quantity: adjustedQty,
                    includeExpired: false,
                    includeUnknown: false,
                  )
                : PerishableBatchUtils.restoreAllocations(
                    existingBatches,
                    allocations: consumeRestoreAllocs(ingredientId, adjustedQty),
                    fallbackQuantity: adjustedQty,
                    branchId: targetBranch,
                    unit: ingUnit,
                    costPerUnit: _safeDouble(ingData['costPerUnit']),
                    receivedAt: TimeUtils.nowQatar(),
                    sourceType: 'order_restoration',
                    sourceId: orderId,
                  );
            effectiveQty = mutation.appliedQuantity;
            batchAllocations = mutation.allocations;
            updatedBatches = mutation.batches;
            runningBatches[ingredientId] = mutation.batches;
            if (mutation.clamped || effectiveQty + 0.0001 < adjustedQty) {
              batchWarning =
                  'Perishable deduction limited to usable unexpired batches.';
            }
            if (batchAllocations.isNotEmpty) {
              operationBatchAllocations
                  .putIfAbsent(ingredientId, () => <Map<String, dynamic>>[])
                  .addAll(batchAllocations);
            }
          }

          final signedQty = effectiveQty * direction;
          final rawAfter = before + signedQty;
          final double after = direction < 0
              ? rawAfter.clamp(0.0, double.infinity).toDouble()
              : rawAfter;
          final bool clamped =
              direction < 0 && (rawAfter < 0 || batchWarning.isNotEmpty);

          runningBalances[ingredientId] = after;

          pendingWrites.add(() {
            final updateData = <String, dynamic>{
              'branchStocks.$targetBranch': after,
              'updatedAt': FieldValue.serverTimestamp(),
            };
            if (updatedBatches != null) {
              updateData['branchExpiryBatches.$targetBranch'] = updatedBatches;
            }
            transaction.update(ingRef, updateData);

            final movRef = _movementsCol.doc(
              '${_safeDocId(orderId)}_${_safeDocId(movementType)}_${_safeDocId(normalizedBatchKey)}_${itemIndex}_${_safeDocId(addonId ?? "base")}_${_safeDocId(ingredientId)}',
            );
            transaction.set(movRef, {
              'branchIds': branchIds,
              'ingredientId': ingredientId,
              'ingredientName': (ingData['name'] ?? '').toString(),
              'movementType': movementType,
              'operationId':
                  '${normalizedBatchKey}_${itemIndex}_${addonId ?? "base"}_$ingredientId',
              'sourceType': 'order_inventory',
              'sourceScreen': 'pos_order',
              'quantity': signedQty,
              'unit': (ingData['unit'] ?? '').toString(),
              'balanceBefore': before,
              'balanceAfter': after,
              'referenceId': orderId,
              'batchKey': normalizedBatchKey,
              'itemIndex': itemIndex,
              'menuItemId': menuItemId,
              if (addonId != null) 'addonId': addonId,
              'recipeId': linkedRecipeId,
              'reason': deductionReason,
              if (adjustedQty != effectiveQty) 'requestedQuantity': adjustedQty,
              if (batchAllocations.isNotEmpty)
                'batchAllocations': batchAllocations,
              if (clamped)
                'warning': batchWarning.isNotEmpty
                    ? batchWarning
                    : 'Stock clamped to 0 (insufficient stock)',
              'recordedBy': recordedBy,
              'createdAt': FieldValue.serverTimestamp(),
            });

            // Write ingredient usage history for traceability per menu item
            // Positive = consumed, negative = restored on cancellation.
            _usageHistoryService.writeInTransaction(
              transaction: transaction,
              ingredientId: ingredientId,
              ingredientName: (ingData['name'] ?? '').toString(),
              menuItemId: menuItemId,
              menuItemName: sourceName,
              quantity: -signedQty,
              unit: ingUnit,
              orderId: orderId,
              branchIds: branchIds,
              movementType: movementType,
              recordedBy: recordedBy,
              recipeId: linkedRecipeId,
            );
          });
        }
      }

      final itemName =
          (menuData?['name'] ?? menuData?['itemName'] ?? item['name'] ?? item['itemName'] ?? menuItemId)
              .toString();

      // ── 1. Deduct Base Dish Recipe Ingredients ──
      if (remainingItemQuantity > 0 && recipeSnap != null && recipeSnap.exists) {
        final recipeData = recipeSnap.data()!;
        final recipeIngredientsRaw = recipeData['ingredients'] ?? [];
        final recipeIngredients = _mapList(List<dynamic>.from(
            recipeIngredientsRaw is Iterable ? recipeIngredientsRaw : []));
        if (recipeIngredients.isNotEmpty) {
          await deductIngredientLines(
            ingredientsToDeduct: recipeIngredients,
            multiplier: remainingItemQuantity,
            sourceName: itemName,
            deductionReason: reason,
            linkedRecipeId: recipeSnap.id,
          );
        }
      } else if (remainingItemQuantity <= 0) {
        debugPrint(
            'ℹ️ [INVENTORY DEDUCTION] Base dish "$itemName" fully covered by pre-made portions. Skipping base recipe raw ingredients.');
      } else {
        debugPrint(
            'ℹ️ [INVENTORY DEDUCTION] No active recipe found for base item "$itemName" (ID: $menuItemId).');
      }

      // ── 2. Deduct Add-on & Variant Ingredients ──
      final rawAddons = item['addons'] ?? item['addOns'] ?? item['modifiers'] ?? item['extras'];
      if (rawAddons is Iterable) {
        for (final rawAddon in rawAddons) {
          if (rawAddon is! Map) continue;
          final addonMap = Map<String, dynamic>.from(rawAddon);
          final addonName =
              (addonMap['name'] ?? addonMap['title'] ?? 'Addon').toString();
          final addonId = addonMap['id']?.toString().trim() ?? '';
          final rawCount = addonMap['count'] ??
              addonMap['addonCount'] ??
              addonMap['quantity'] ??
              addonMap['qty'] ??
              addonMap['multiplier'];
          final addonQty = (rawCount is num)
              ? rawCount.toDouble()
              : (double.tryParse(rawCount?.toString() ?? '') ?? 1.0);
          final addonMultiplier =
              initialItemQuantity * (addonQty > 0 ? addonQty : 1.0);

          List<Map<String, dynamic>> addonIngredientLines = [];
          String? addonRecipeId = (addonMap['recipeId'] ?? '').toString().trim();

          // 2a. Direct ingredients list or raw ingredient on the addon map
          final rawAddonIngs = addonMap['ingredients'];
          if (rawAddonIngs is Iterable) {
            addonIngredientLines = _mapList(rawAddonIngs);
          } else if (addonMap['ingredientId'] != null &&
              addonMap['ingredientId'].toString().trim().isNotEmpty) {
            final rawIngQty = addonMap['ingredientQuantity'] ??
                addonMap['quantityPerUnit'] ??
                addonMap['qtyPerUnit'] ??
                addonMap['quantity'] ??
                addonMap['qty'];
            addonIngredientLines = [
              {
                'ingredientId': addonMap['ingredientId'].toString().trim(),
                'quantity': _safeDouble(rawIngQty, fallback: 1.0),
                'unit': addonMap['ingredientUnit'] ?? addonMap['unit'] ?? '',
              }
            ];
          }

          // 2b. Check if parent menu item document has variant/addon definition
          if (addonIngredientLines.isEmpty && menuData != null) {
            final variants = menuData['variants'] ?? menuData['addons'];
            Map? vData;
            if (variants is Map && addonId.isNotEmpty && variants.containsKey(addonId)) {
              vData = variants[addonId] is Map ? variants[addonId] : null;
            } else if (variants is Iterable) {
              for (final v in variants) {
                if (v is Map &&
                    ((addonId.isNotEmpty && v['id'] == addonId) ||
                        (v['name'] == addonName || v['title'] == addonName))) {
                  vData = v;
                  break;
                }
              }
            }
            if (vData != null) {
              if (vData['ingredients'] is Iterable) {
                addonIngredientLines = _mapList(vData['ingredients']);
              } else if (vData['ingredientId'] != null &&
                  vData['ingredientId'].toString().trim().isNotEmpty) {
                final rawIngQty = vData['ingredientQuantity'] ??
                    vData['quantityPerUnit'] ??
                    vData['qtyPerUnit'] ??
                    vData['quantity'] ??
                    vData['qty'];
                addonIngredientLines = [
                  {
                    'ingredientId': vData['ingredientId'].toString().trim(),
                    'quantity': _safeDouble(rawIngQty, fallback: 1.0),
                    'unit': vData['ingredientUnit'] ?? vData['unit'] ?? '',
                  }
                ];
              }
              if (addonRecipeId.isEmpty) {
                addonRecipeId = (vData['recipeId'] ?? '').toString().trim();
              }
            }
          }

          // 2c. Check for linked addon recipe
          if (addonRecipeId.isEmpty && addonId.isNotEmpty) {
            addonRecipeId = fallbackRecipeIds['addon_$addonId'] ?? '';
          }

          if (addonRecipeId.isNotEmpty && addonIngredientLines.isEmpty) {
            final addonRecipeRef =
                _db.collection(AppConstants.collectionRecipes).doc(addonRecipeId);
            final addonRecipeSnap = await transaction.get(addonRecipeRef);
            if (addonRecipeSnap.exists) {
              final addonRecipeData = addonRecipeSnap.data()!;
              final rawIngs = addonRecipeData['ingredients'] ?? [];
              addonIngredientLines = _mapList(
                  List<dynamic>.from(rawIngs is Iterable ? rawIngs : []));
            }
          }

          if (addonIngredientLines.isNotEmpty) {
            final addonReason = direction < 0
                ? 'POS addon deduction: $addonName (x${addonQty.toStringAsFixed(addonQty.truncateToDouble() == addonQty ? 0 : 2)})'
                : 'POS addon restoration: $addonName (x${addonQty.toStringAsFixed(addonQty.truncateToDouble() == addonQty ? 0 : 2)})';
            await deductIngredientLines(
              ingredientsToDeduct: addonIngredientLines,
              multiplier: addonMultiplier,
              sourceName: '$itemName + $addonName',
              deductionReason: addonReason,
              linkedRecipeId: addonRecipeId.isNotEmpty ? addonRecipeId : null,
              addonId: addonId.isNotEmpty ? addonId : null,
            );
          }
        }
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
      if (operationBatchAllocations.isNotEmpty)
        'batchAllocationsByIngredient': operationBatchAllocations,
      if (operationPortionDeductions.isNotEmpty)
        'portionDeductionsByMenuItem': operationPortionDeductions,
    });
  }
}

String _safeDocId(String raw) {
  final clean = raw.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  if (clean.isEmpty) return 'unknown';
  return clean.length <= 64 ? clean : clean.substring(0, 64);
}

List<T> iChunkSlice<T>(List<T> items, int start, int end) {
  if (start >= items.length) return <T>[];
  return items.sublist(start, min(end, items.length));
}

List<Map<String, dynamic>> _mapList(Iterable<dynamic> values) {
  return values
      .whereType<Map>()
      .map((value) => Map<String, dynamic>.from(value))
      .toList();
}

double _safeDouble(dynamic value,
    {bool allowNegative = false, double fallback = 0.0}) {
  double parsed;
  if (value is num) {
    parsed = value.toDouble();
  } else if (value is String) {
    parsed = double.tryParse(value.replaceAll(',', '').trim()) ?? fallback;
  } else {
    parsed = fallback;
  }
  if (!parsed.isFinite) return fallback;
  if (!allowNegative && parsed < 0) return 0.0;
  return parsed;
}

Map<String, List<Map<String, dynamic>>> _batchAllocationsByIngredient(
  dynamic raw,
) {
  final result = <String, List<Map<String, dynamic>>>{};
  if (raw is! Map) return result;
  raw.forEach((key, value) {
    final ingredientId = key?.toString() ?? '';
    if (ingredientId.isEmpty || value is! Iterable) return;
    final allocations = value
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
    if (allocations.isNotEmpty) result[ingredientId] = allocations;
  });
  return result;
}
