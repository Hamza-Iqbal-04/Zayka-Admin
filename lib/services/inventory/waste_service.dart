import 'dart:async';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Models/IngredientModel.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../utils/perishable_batch_utils.dart';
import '../../utils/safe_firestore_value.dart';
import '../ingredients/ingredient_service.dart';
import 'offline_inventory_queue.dart';
import 'inventory_branch_query_helper.dart';
import 'inventory_feature_guard.dart';
import 'dish_stock_service.dart';

class WasteService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final FirebaseFunctions _functions =
      FirebaseFunctions.instanceFor(region: 'us-central1');

  CollectionReference<Map<String, dynamic>> get _wasteCol =>
      _db.collection(AppConstants.collectionWasteEntries);

  CollectionReference<Map<String, dynamic>> get _menuItemsCol =>
      _db.collection(AppConstants.collectionMenuItems);

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _db.collection(AppConstants.collectionIngredients);

  CollectionReference<Map<String, dynamic>> get _recipesCol =>
      _db.collection(AppConstants.collectionRecipes);

  static String displayError(dynamic error) {
    if (error is FirebaseFunctionsException) {
      final message = (error.message ?? error.details?.toString() ?? '').trim();
      final normalized = message.toLowerCase();
      switch (error.code) {
        case 'unauthenticated':
          return 'Please sign in again before saving this stock write-off.';
        case 'permission-denied':
          return 'Stock write-off could not be saved because your current access does not allow this change.';
        case 'unavailable':
        case 'deadline-exceeded':
          return 'Stock write-off could not be saved because the connection is unavailable. Reconnect and try again.';
        case 'not-found':
          return 'This ingredient or expired batch no longer exists. Refresh the waste screen and try again.';
        case 'already-exists':
          return 'This expired stock was already written off by another action.';
        case 'failed-precondition':
          if (normalized.contains('already') ||
              normalized.contains('handled')) {
            return 'This expired stock was already written off by another action.';
          }
          return message.isEmpty
              ? 'This expired stock row is stale. Refresh the waste screen and try again.'
              : message;
        case 'invalid-argument':
          return message.isEmpty
              ? 'Expired stock row is incomplete. Refresh the waste screen and try again.'
              : message;
      }
    }
    final message = _errorSummary(error);
    final normalized = message.toLowerCase();

    if (normalized.contains('permission-denied') ||
        normalized.contains('missing or insufficient permissions')) {
      return 'Stock write-off could not be saved because your current access does not allow this change. Refresh and try again.';
    }
    if (normalized.contains('offline') ||
        normalized.contains('unavailable') ||
        normalized.contains('network') ||
        normalized.contains('deadline-exceeded') ||
        normalized.contains('timeout')) {
      return 'Stock write-off could not be saved because the connection is unavailable. Reconnect and try again.';
    }
    if (normalized.contains('already handled') ||
        normalized.contains('already written off')) {
      return 'This expired stock was already written off by another action.';
    }
    if (normalized.contains('ingredient no longer exists') ||
        normalized.contains('not-found')) {
      return 'This ingredient no longer exists. Refresh the waste screen and try again.';
    }
    if (normalized.contains('no longer perishable')) {
      return 'This ingredient is no longer tracked as perishable. Refresh the waste screen and try again.';
    }
    if (normalized.contains('dart exception thrown from converted future') ||
        normalized.contains('firebase internal') ||
        normalized.contains('internal')) {
      return 'Stock write-off could not be saved right now. Refresh the screen and try again.';
    }
    return message.isEmpty
        ? 'Stock write-off could not be saved right now. Please try again.'
        : message;
  }

  static String _errorSummary(dynamic error) {
    final raw = error.toString().trim();
    return raw
        .replaceFirst(RegExp(r'^Exception:\s*'), '')
        .replaceFirst(RegExp(r'^StateError:\s*'), '')
        .replaceFirst(RegExp(r'^ArgumentError:\s*'), '')
        .trim();
  }

  static final Map<String, double> _ingredientCostCache = <String, double>{};
  static StreamSubscription<List<QueryDocumentSnapshot<Map<String, dynamic>>>>?
      _costCacheSub;
  static String _costCacheScopeKey = '';

  void _initCostCacheIfNeeded({
    List<String> branchIds = const [],
    bool isSuperAdmin = false,
  }) {
    final normalized =
        InventoryBranchQueryHelper.normalizeBranchIds(branchIds)..sort();
    final scopeKey = '${normalized.join('|')}::$isSuperAdmin';
    if (_costCacheSub != null && _costCacheScopeKey == scopeKey) return;
    if (normalized.isEmpty && !isSuperAdmin) return;
    final oldSub = _costCacheSub;
    _costCacheSub = null;
    if (oldSub != null) {
      Future.microtask(oldSub.cancel);
    }
    _costCacheScopeKey = scopeKey;
    final baseQuery = _ingredientsCol.limit(1000);
    _costCacheSub = InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: baseQuery,
      branchIds: normalized,
      isSuperAdmin: isSuperAdmin,
    ).listen((docs) {
      for (final doc in docs) {
        final data = doc.data();
        final cost = _safeDouble(
          data['costPerUnit'] ??
              data['unitCost'] ??
              data['cost'] ??
              data['costPrice'] ??
              data['purchasePrice'],
        );
        if (cost > 0) {
          _ingredientCostCache[doc.id] = cost;
        }
      }
    }, onError: (_) {
      _costCacheSub = null;
      _costCacheScopeKey = '';
    });
  }

  static void disposeCostCache() {
    _costCacheSub?.cancel();
    _costCacheSub = null;
    _costCacheScopeKey = '';
    _ingredientCostCache.clear();
  }

  Map<String, dynamic> _enrichWasteRow(String docId, Map<String, dynamic> raw) {
    final data = Map<String, dynamic>.from(raw);
    final itemId = (data['itemId'] ?? data['ingredientId'])?.toString();
    final recordedLoss = ((data['estimatedLoss'] ??
            data['totalCost'] ??
            data['lossAmount']) as num?)
        ?.toDouble() ??
        0.0;
    final qty = (data['quantity'] as num?)?.toDouble() ?? 0.0;
    final rawUnitCost =
        ((data['unitCost'] ?? data['costPerUnit']) as num?)?.toDouble() ?? 0.0;
    final cachedCost =
        itemId != null ? (_ingredientCostCache[itemId] ?? 0.0) : 0.0;
    final resolvedUnitCost = rawUnitCost > 0 ? rawUnitCost : cachedCost;
    final resolvedLoss =
        recordedLoss > 0 ? recordedLoss : (qty * resolvedUnitCost);

    final wasteDate = SafeFirestoreValue.timestamp(data['wasteDate']) ??
        SafeFirestoreValue.timestamp(data['createdAt']) ??
        DateTime.now();

    final branchId = (data['branchId'] ?? '').toString().trim();
    final List<String> branchIds = (data['branchIds'] as List? ?? [])
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (branchIds.isEmpty && branchId.isNotEmpty) {
      branchIds.add(branchId);
    }

    return {
      'id': docId,
      ...data,
      if (branchId.isNotEmpty) 'branchId': branchId,
      'branchIds': branchIds,
      'wasteDate': Timestamp.fromDate(wasteDate),
      if (resolvedUnitCost > 0) 'unitCost': resolvedUnitCost,
      if (resolvedLoss > 0) 'estimatedLoss': resolvedLoss,
    };
  }

  // FIX H20: optional server-side date filter so the dashboard only
  // fetches the documents it actually needs instead of pulling 400
  // entries and filtering them on the client.
  Stream<List<Map<String, dynamic>>> streamWasteEntries(
    List<String> branchIds, {
    int limit = 300,
    bool isSuperAdmin = false,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    _initCostCacheIfNeeded(branchIds: branchIds, isSuperAdmin: isSuperAdmin);
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();
    Query<Map<String, dynamic>> baseQuery = _wasteCol;
    if (startDate != null) {
      baseQuery = baseQuery.where('wasteDate',
          isGreaterThanOrEqualTo: Timestamp.fromDate(startDate));
    }
    if (endDate != null) {
      baseQuery = baseQuery.where('wasteDate',
          isLessThanOrEqualTo: Timestamp.fromDate(endDate));
    }
    baseQuery = baseQuery.orderBy('wasteDate', descending: true);
    if (limit > 0) {
      baseQuery = baseQuery.limit(limit);
    }
    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: baseQuery,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
    ).map((docs) {
      final rows = docs.map((d) => _enrichWasteRow(d.id, d.data())).toList();
      rows.sort((a, b) {
        final da = SafeFirestoreValue.timestamp(a['wasteDate']) ?? DateTime(0);
        final db = SafeFirestoreValue.timestamp(b['wasteDate']) ?? DateTime(0);
        return db.compareTo(da);
      });
      return rows.take(limit).toList();
    });
  }

  Future<List<Map<String, dynamic>>> getWasteEntriesByRange(
    List<String> branchIds, {
    required DateTime start,
    required DateTime end,
    bool isSuperAdmin = false,
  }) async {
    _initCostCacheIfNeeded(branchIds: branchIds, isSuperAdmin: isSuperAdmin);
    if (branchIds.isEmpty && !isSuperAdmin) return [];
    final q = _wasteCol
        .where('wasteDate', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('wasteDate', isLessThanOrEqualTo: Timestamp.fromDate(end));
    final docs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
    );
    final rows = docs.map((d) => _enrichWasteRow(d.id, d.data())).toList();
    rows.sort((a, b) {
      final da = SafeFirestoreValue.timestamp(a['wasteDate']) ?? DateTime(0);
      final db = SafeFirestoreValue.timestamp(b['wasteDate']) ?? DateTime(0);
      return db.compareTo(da);
    });
    return rows;
  }

  Stream<List<Map<String, dynamic>>> streamIngredients(List<String> branchIds,
      {bool isSuperAdmin = false}) {
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();
    final q = _ingredientsCol.where('isActive', isEqualTo: true);

    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
    ).map((docs) {
      final rows = docs.map((d) => {'id': d.id, ...d.data()}).toList();
      rows.sort((a, b) => (a['name'] ?? '')
          .toString()
          .toLowerCase()
          .compareTo((b['name'] ?? '').toString().toLowerCase()));
      return rows;
    });
  }

  Stream<List<Map<String, dynamic>>> streamExpiredStockCandidates(
    List<String> branchIds, {
    bool isSuperAdmin = false,
  }) {
    return streamIngredients(branchIds, isSuperAdmin: isSuperAdmin).map((rows) {
      final scopedBranches =
          branchIds.map((id) => id.trim()).where((id) => id.isNotEmpty).toSet();
      final now = TimeUtils.nowQatar();
      final candidates = <Map<String, dynamic>>[];
      for (final ingredient in rows) {
        if (ingredient['isPerishable'] != true) continue;
        final ingredientId = (ingredient['id'] ?? '').toString();
        final ingredientName = (ingredient['name'] ?? 'Ingredient').toString();
        final unit = (ingredient['unit'] ?? '').toString();
        final defaultUnitCost = _safeDouble(ingredient['costPerUnit']);
        final rawBatches = ingredient['branchExpiryBatches'];
        final expiryMap = rawBatches is Map ? rawBatches : const {};
        final branchStocks = ingredient['branchStocks'] is Map
            ? ingredient['branchStocks'] as Map
            : const {};
        final candidateBranchIds = <String>{
          if (scopedBranches.isNotEmpty) ...scopedBranches,
          if (scopedBranches.isEmpty)
            ...branchStocks.keys.map((id) => id.toString()),
          if (scopedBranches.isEmpty)
            ...expiryMap.keys.map((id) => id.toString()),
        }.where((id) => id.trim().isNotEmpty).toList();
        for (final branchId in candidateBranchIds) {
          if (scopedBranches.isNotEmpty && !scopedBranches.contains(branchId)) {
            continue;
          }
          final rawBranchBatches = expiryMap[branchId];
          final batches = rawBranchBatches is Iterable
              ? List<dynamic>.from(rawBranchBatches)
              : const <dynamic>[];
          var explicitBatchQty = 0.0;
          final rootExpiry = _safeDate(ingredient['expiryDate']);
          final isRootExpiryValid = rootExpiry != null &&
              !PerishableBatchUtils.isExpired(rootExpiry, now: now);
          final isRootExpiryExpired = rootExpiry != null &&
              PerishableBatchUtils.isExpired(rootExpiry, now: now);

          for (var index = 0; index < batches.length; index++) {
            final raw = batches[index];
            if (raw is! Map) continue;
            final batch = Map<String, dynamic>.from(raw);
            final qty = _safeDouble(batch['quantity']);
            if (qty <= 0) continue;
            explicitBatchQty += qty;
            final expiry = _safeDate(batch['expiryDate']) ?? rootExpiry;
            final isMissingExpiry = expiry == null;
            final isExpired = expiry != null &&
                PerishableBatchUtils.isExpired(expiry, now: now);
            if (!isMissingExpiry && !isExpired) {
              continue;
            }
            final unitCost = _safeDouble(batch['costPerUnit']) > 0
                ? _safeDouble(batch['costPerUnit'])
                : defaultUnitCost;
            candidates.add({
              'reviewType': isMissingExpiry ? 'missing_expiry' : 'expired',
              'ingredientId': ingredientId,
              'ingredientName': ingredientName,
              'branchId': branchId,
              'batchId': (batch['batchId'] ?? 'batch_$index').toString(),
              'quantity': qty,
              'unit': (batch['unit'] ?? unit).toString(),
              'unitCost': unitCost,
              'totalCost': qty * unitCost,
              'expiryDate': expiry,
            });
          }
          final stockQty = _safeDouble(branchStocks[branchId]);
          final missingQty = stockQty - explicitBatchQty;
          if (missingQty > 0.0001) {
            // If the ingredient has an assigned, valid, unexpired root expiryDate,
            // the unallocated stock is covered by that expiry date.
            if (!isRootExpiryValid) {
              final isExpired = isRootExpiryExpired;
              final unitCost = defaultUnitCost;
              candidates.add({
                'reviewType': isExpired ? 'expired' : 'missing_expiry',
                'ingredientId': ingredientId,
                'ingredientName': ingredientName,
                'branchId': branchId,
                'batchId': _missingExpiryBatchId(ingredientId, branchId),
                'quantity': missingQty,
                'unit': unit,
                'unitCost': unitCost,
                'totalCost': missingQty * unitCost,
                'expiryDate': rootExpiry,
              });
            }
          }
        }
      }
      candidates.sort((a, b) {
        final ar = (a['reviewType'] ?? '').toString();
        final br = (b['reviewType'] ?? '').toString();
        if (ar != br) return ar == 'expired' ? -1 : 1;
        final ad = a['expiryDate'] as DateTime? ?? DateTime(0);
        final bd = b['expiryDate'] as DateTime? ?? DateTime(0);
        return ad.compareTo(bd);
      });
      return candidates;
    });
  }

  Stream<List<Map<String, dynamic>>> streamMenuItems(List<String> branchIds,
      {bool isSuperAdmin = false}) {
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();
    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: _menuItemsCol,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
    ).map((docs) {
      final rows = docs.map((d) => {'id': d.id, ...d.data()}).toList();
      rows.sort((a, b) => (a['name'] ?? '')
          .toString()
          .toLowerCase()
          .compareTo((b['name'] ?? '').toString().toLowerCase()));
      return rows;
    });
  }

  Future<String> addWasteEntry({
    required List<String> branchIds,
    required String itemType,
    required String itemId,
    required String itemName,
    required String unit,
    required double quantity,
    required String reason,
    String? reasonNote,
    required double estimatedLoss,
    required DateTime wasteDate,
    required String recordedBy,
    String? notes,
    List<String> photoUrls = const [],
    String? entryId,
  }) async {
    await InventoryFeatureGuard.requireRouteKey(
      'waste',
      action: 'recording waste',
    );
    final targetBranch = InventoryBranchQueryHelper.requireSingleBranchId(
      branchIds,
      action: 'logging waste',
    );
    final scopedBranchIds = [targetBranch];
    if (!quantity.isFinite || quantity <= 0) {
      throw ArgumentError('Waste quantity must be greater than zero.');
    }
    if (!estimatedLoss.isFinite || estimatedLoss < 0) {
      throw ArgumentError('Estimated loss cannot be negative.');
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      return OfflineInventoryQueue.queueOperation(
        type: 'waste.add',
        branchIds: scopedBranchIds,
        createdBy: recordedBy,
        description: 'Add waste entry for $itemName',
        idempotencyKey:
            'waste_add_${itemId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'branchIds': scopedBranchIds,
          'itemType': itemType,
          'itemId': itemId,
          'itemName': itemName,
          'unit': unit,
          'quantity': quantity,
          'reason': reason,
          'reasonNote': reasonNote,
          'estimatedLoss': estimatedLoss,
          'wasteDate': wasteDate,
          'recordedBy': recordedBy,
          'notes': notes,
          'photoUrls': photoUrls,
          'entryId': entryId,
        },
      );
    }
    final doc = entryId != null ? _wasteCol.doc(entryId) : _wasteCol.doc();
    final now = Timestamp.fromDate(DateTime.now());

    // ━━ Pre-fetch recipe ingredients if logging waste for a prepared dish/menu item
    List<Map<String, dynamic>> preFetchedRecipeLines = [];
    if (itemType == 'menu_item' || itemType == 'dish') {
      try {
        final menuSnap = await _menuItemsCol.doc(itemId).get();
        if (menuSnap.exists) {
          final menuData = menuSnap.data()!;
          String recipeId = (menuData['recipeId'] ?? '').toString().trim();
          if (recipeId.isEmpty) {
            final rSnap = await _recipesCol
                .where('linkedMenuItemId', isEqualTo: itemId)
                .where('isActive', isEqualTo: true)
                .limit(1)
                .get();
            if (rSnap.docs.isNotEmpty) {
              recipeId = rSnap.docs.first.id;
            }
          }
          if (recipeId.isNotEmpty) {
            final recSnap = await _recipesCol.doc(recipeId).get();
            if (recSnap.exists) {
              final raw = recSnap.data()?['ingredients'];
              if (raw is Iterable) {
                preFetchedRecipeLines = raw
                    .whereType<Map>()
                    .map((m) => Map<String, dynamic>.from(m))
                    .toList();
              }
            }
          }
        }
      } catch (e) {
        debugPrint('⚠️ WasteService: error resolving recipe for dish waste ($itemId): $e');
      }
    }

    await _db.runTransaction((tx) async {
      double actualDeducted = 0.0;
      bool inventoryDeducted = false;
      String? warningMessage;
      var batchAllocations = <Map<String, dynamic>>[];
      double portionDeductQty = 0.0;
      final List<Map<String, dynamic>> deductedIngredients = [];
      final List<void Function()> pendingWrites = [];

      if (itemType == 'ingredient') {
        final ingRef = _ingredientsCol.doc(itemId);
        final ingSnap = await tx.get(ingRef);

        if (ingSnap.exists) {
          final ingData = ingSnap.data()!;
          final model = IngredientModel.fromMap(itemId, ingData);
          final currentStock = model.getStock(targetBranch);

          final desiredStock = currentStock - quantity;

          // Clamp to 0.0
          double newStock = desiredStock < 0 ? 0.0 : desiredStock;
          actualDeducted = currentStock - newStock;

          if (desiredStock < 0) {
            warningMessage =
                'Deduction clamped: requested $quantity but only $currentStock available';
          }

          final updateData = <String, dynamic>{
            'branchStocks.$targetBranch': newStock,
            'updatedAt': now,
          };
          if (ingData['isPerishable'] == true) {
            final mutation = PerishableBatchUtils.consumeFifo(
              PerishableBatchUtils.batchesForBranch(ingData, targetBranch),
              quantity: actualDeducted,
              includeExpired: true,
              includeUnknown: true,
            );
            batchAllocations = mutation.allocations;
            updateData['branchExpiryBatches.$targetBranch'] = mutation.batches;
          }

          pendingWrites.add(() {
            tx.update(ingRef, updateData);

            // Stock Movement Log
            final movRef =
                _db.collection(AppConstants.collectionStockMovements).doc();
            tx.set(movRef, {
              'branchIds': scopedBranchIds,
              'ingredientId': itemId,
              'ingredientName': itemName,
              'movementType': 'waste',
              'operationId': doc.id,
              'sourceType': 'waste_entry',
              'sourceScreen': 'inventory_waste',
              'quantity': -actualDeducted,
              'unit': unit,
              'balanceBefore': currentStock,
              'balanceAfter': newStock,
              'referenceId': doc.id,
              'reason': 'Waste entry: $reason',
              if (warningMessage != null) 'warning': warningMessage,
              if (batchAllocations.isNotEmpty)
                'batchAllocations': batchAllocations,
              'recordedBy': recordedBy,
              'createdAt': now,
            });
          });

          inventoryDeducted = true;
        }
      } else if (itemType == 'menu_item' || itemType == 'dish') {
        // ── READ ALL DISH AND INGREDIENT DOCS UPFRONT (Firestore transaction all-reads-before-writes) ──
        final DocumentSnapshot<Map<String, dynamic>> menuSnap =
            await tx.get(_menuItemsCol.doc(itemId));

        final Map<String, DocumentSnapshot<Map<String, dynamic>>> ingSnaps = {};
        if (preFetchedRecipeLines.isNotEmpty) {
          for (final line in preFetchedRecipeLines) {
            final ingId = (line['ingredientId'] ?? '').toString().trim();
            if (ingId.isNotEmpty && !ingSnaps.containsKey(ingId)) {
              ingSnaps[ingId] = await tx.get(_ingredientsCol.doc(ingId));
            }
          }
        }

        portionDeductQty = 0.0;
        double remainingDishWasteQty = quantity;

        if (menuSnap.exists) {
          final menuData = menuSnap.data() ?? {};
          final sellableStock =
              DishStockService.getSellableStockConsideringInTransit(
                  menuData, targetBranch);
          if (sellableStock > 0) {
            portionDeductQty =
                remainingDishWasteQty.clamp(0.0, sellableStock).toDouble();
            if (portionDeductQty > 0) {
              remainingDishWasteQty -= portionDeductQty;
              pendingWrites.add(() {
                DishStockService.decrementOnSale(
                  tx,
                  menuItemId: itemId,
                  branchId: targetBranch,
                  quantity: portionDeductQty,
                );

                final dishMovRef =
                    _db.collection(AppConstants.collectionStockMovements).doc();
                tx.set(dishMovRef, {
                  'branchIds': scopedBranchIds,
                  'menuItemId': itemId,
                  'ingredientName': itemName,
                  'movementType': 'waste',
                  'itemType': AppConstants.transferItemTypeDish,
                  'quantity': -portionDeductQty,
                  'unit': 'portions',
                  'balanceBefore': sellableStock,
                  'balanceAfter': max(0.0, sellableStock - portionDeductQty),
                  'referenceId': doc.id,
                  'reason': 'Waste entry: $reason (portion stock deducted)',
                  'recordedBy': recordedBy,
                  'createdAt': now,
                });
              });
              inventoryDeducted = true;
            }
          }
        }

        // If portion stock did not fully cover, deduct remaining from recipe ingredients
        if (remainingDishWasteQty > 0 && preFetchedRecipeLines.isNotEmpty) {
          int deductedLinesCount = 0;
          for (final line in preFetchedRecipeLines) {
            final ingId = (line['ingredientId'] ?? '').toString().trim();
            if (ingId.isEmpty) continue;
            final ingSnap = ingSnaps[ingId];
            if (ingSnap == null || !ingSnap.exists) continue;

            final ingData = ingSnap.data()!;
            final ingName = (ingData['name'] ?? ingId).toString();
            final ingUnit = (ingData['unit'] ?? '').toString().trim();
            final lineUnit = (line['unit'] ?? '').toString().trim();
            final double recipeQty =
                (line['quantity'] as num?)?.toDouble() ?? 0.0;
            if (recipeQty <= 0) continue;

            double requiredQty = recipeQty * remainingDishWasteQty;
            if (lineUnit.isNotEmpty &&
                ingUnit.isNotEmpty &&
                !IngredientService.unitsAreEquivalent(lineUnit, ingUnit)) {
              final converted =
                  IngredientService.convertUnit(requiredQty, lineUnit, ingUnit);
              if (converted == null) {
                debugPrint(
                  '⚠️ [WasteService] Skipping incompatible unit "$lineUnit" → "$ingUnit" for "$ingName" ($ingId).',
                );
                continue;
              }
              requiredQty = converted;
            }
            final rawYield = (line['yieldPercent'] as num?)?.toDouble() ??
                (ingData['yieldPercent'] as num?)?.toDouble() ??
                100.0;
            final effectiveYield =
                (rawYield.isFinite && rawYield > 0 && rawYield <= 100)
                    ? rawYield / 100.0
                    : 1.0;
            requiredQty = requiredQty / effectiveYield;
            if (!requiredQty.isFinite || requiredQty <= 0) continue;

            final currentStock =
                ((ingData['branchStocks'] as Map?)?[targetBranch] as num?)
                        ?.toDouble() ??
                    0.0;
            final newStock = max(0.0, currentStock - requiredQty);
            final actualDeductedLine = currentStock - newStock;
            final isClamped = requiredQty > currentStock;

            final updateData = <String, dynamic>{
              'branchStocks.$targetBranch': newStock,
              'updatedAt': now,
            };
            var lineBatchAllocations = <Map<String, dynamic>>[];
            if (ingData['isPerishable'] == true) {
              final mutation = PerishableBatchUtils.consumeFifo(
                PerishableBatchUtils.batchesForBranch(ingData, targetBranch),
                quantity: actualDeductedLine,
                includeExpired: true,
                includeUnknown: true,
              );
              lineBatchAllocations = mutation.allocations;
              updateData['branchExpiryBatches.$targetBranch'] =
                  mutation.batches;
            }

            deductedIngredients.add({
              'ingredientId': ingId,
              'ingredientName': ingName,
              'quantity': actualDeductedLine,
              'unit': ingUnit,
              if (lineBatchAllocations.isNotEmpty)
                'batchAllocations': lineBatchAllocations,
            });

            final movReason = isClamped
                ? 'Wasted dish: $itemName (x$remainingDishWasteQty) — deduction clamped (avail: $currentStock, req: $requiredQty)'
                : 'Wasted dish: $itemName (x$remainingDishWasteQty) — ingredient consumed';

            pendingWrites.add(() {
              tx.update(_ingredientsCol.doc(ingId), updateData);

              final movRef =
                  _db.collection(AppConstants.collectionStockMovements).doc();
              tx.set(movRef, {
                'branchIds': scopedBranchIds,
                'ingredientId': ingId,
                'ingredientName': ingName,
                'movementType': 'waste',
                'operationId': '${doc.id}_$ingId',
                'sourceType': 'waste_dish_ingredient',
                'sourceScreen': 'inventory_waste',
                'quantity': -actualDeductedLine,
                'unit': ingUnit,
                'balanceBefore': currentStock,
                'balanceAfter': newStock,
                'referenceId': doc.id,
                'menuItemId': itemId,
                'reason': movReason,
                if (lineBatchAllocations.isNotEmpty)
                  'batchAllocations': lineBatchAllocations,
                'recordedBy': recordedBy,
                'createdAt': now,
              });
            });

            deductedLinesCount++;
          }

          if (deductedLinesCount > 0) {
            inventoryDeducted = true;
          }
        }

        if (portionDeductQty > 0 || deductedIngredients.isNotEmpty) {
          actualDeducted = quantity;
        }
      }

      // Execute all pending writes
      for (final write in pendingWrites) {
        write();
      }

      // Preserve full physical loss so restaurant shrinkage is not masked by inventory deficits.
      // Additionally track inventory-deducted loss value for ledger reconciliation.
      final double unitLoss = quantity > 0 ? (estimatedLoss / quantity) : 0.0;
      final double inventoryDeductedLoss = actualDeducted * unitLoss;
      final double finalEstimatedLoss = estimatedLoss;

      // Create Waste Entry atomically
      tx.set(doc, {
        'branchIds': scopedBranchIds,
        'itemType': itemType,
        'itemId': itemId,
        'itemName': itemName,
        'unit': unit,
        'quantity': quantity,
        'actualDeducted': actualDeducted,
        if (portionDeductQty > 0) 'portionDeducted': portionDeductQty,
        if (portionDeductQty > 0)
          'portionStockDeduction': {
            'menuItemId': itemId,
            'quantity': portionDeductQty,
            'purpose': DishStockService.purposePosOrOnline,
          },
        if (deductedIngredients.isNotEmpty)
          'deductedIngredients': deductedIngredients,
        if (batchAllocations.isNotEmpty) 'batchAllocations': batchAllocations,
        'reason': reason,
        'reasonNote': reasonNote,
        'estimatedLoss': finalEstimatedLoss,
        'physicalLoss': estimatedLoss,
        'inventoryDeductedLoss': inventoryDeductedLoss,
        'wasteDate': Timestamp.fromDate(wasteDate),
        'recordedBy': recordedBy,
        'notes': notes,
        if (warningMessage != null) 'warning': warningMessage,
        'photoUrls': photoUrls,
        'createdAt': now,
        'updatedAt': now,
        'inventoryDeducted': inventoryDeducted,
        'operationId': doc.id,
        'sourceType': 'waste_entry',
        'sourceScreen': 'inventory_waste',
      });
    });

    return doc.id;
  }

  Future<bool> writeOffExpiredBatch({
    required String ingredientId,
    required String branchId,
    required String batchId,
    double? quantity,
    double? unitCost,
    double? estimatedLoss,
    required String recordedBy,
    String? recordedByName,
    String? recordedByEmail,
    String? recordedByUid,
  }) async {
    final cleanIngredientId = ingredientId.trim();
    final cleanBranchId = branchId.trim();
    final cleanBatchId = batchId.trim();
    if (cleanIngredientId.isEmpty ||
        cleanBranchId.isEmpty ||
        cleanBatchId.isEmpty) {
      throw ArgumentError('Expired stock row is incomplete.');
    }
    await ConnectionUtils.requireOnline(action: 'writing off expired stock');

    try {
      final callable =
          _functions.httpsCallable('inventoryWriteOffExpiredBatch');
      final result = await callable.call(<String, dynamic>{
        'ingredientId': cleanIngredientId,
        'branchId': cleanBranchId,
        'batchId': cleanBatchId,
        if (quantity != null && quantity > 0) 'quantity': quantity,
        if (unitCost != null && unitCost >= 0) 'unitCost': unitCost,
        if (estimatedLoss != null && estimatedLoss >= 0)
          'estimatedLoss': estimatedLoss,
        'recordedBy': recordedBy.trim(),
        if (recordedByName?.trim().isNotEmpty ?? false)
          'recordedByName': recordedByName!.trim(),
        if (recordedByEmail?.trim().isNotEmpty ?? false)
          'recordedByEmail': recordedByEmail!.trim(),
        if (recordedByUid?.trim().isNotEmpty ?? false)
          'recordedByUid': recordedByUid!.trim(),
      });
      final data = result.data;
      return data is Map && data['alreadyHandled'] == true;
    } catch (e) {
      debugPrint('Cloud function inventoryWriteOffExpiredBatch failed: $e');
      rethrow;
    }
  }

  Future<bool> resolveExpiryReviewStock({
    required String ingredientId,
    required String branchId,
    required String batchId,
    required String action,
    DateTime? expiryDate,
    double? quantity,
    double? unitCost,
    double? estimatedLoss,
    required String recordedBy,
    String? recordedByName,
    String? recordedByEmail,
    String? recordedByUid,
  }) async {
    final cleanIngredientId = ingredientId.trim();
    final cleanBranchId = branchId.trim();
    final cleanBatchId = batchId.trim();
    final cleanAction = action.trim();
    if (cleanIngredientId.isEmpty ||
        cleanBranchId.isEmpty ||
        cleanBatchId.isEmpty) {
      throw ArgumentError('Stock review row is incomplete.');
    }
    if (cleanAction != 'assign_expiry' && cleanAction != 'write_off') {
      throw ArgumentError('Choose how to resolve this reviewed stock.');
    }
    await ConnectionUtils.requireOnline(action: 'resolving stock review');

    if (cleanAction == 'write_off') {
      return await writeOffExpiredBatch(
        ingredientId: cleanIngredientId,
        branchId: cleanBranchId,
        batchId: cleanBatchId,
        quantity: quantity,
        unitCost: unitCost,
        estimatedLoss: estimatedLoss,
        recordedBy: recordedBy,
        recordedByName: recordedByName,
        recordedByEmail: recordedByEmail,
        recordedByUid: recordedByUid,
      );
    }

    if (cleanAction == 'assign_expiry') {
      if (expiryDate == null) {
        throw ArgumentError('Expiry date is required to assign expiry.');
      }
      final normalizedExpiry = DateTime(
        expiryDate.year,
        expiryDate.month,
        expiryDate.day,
        23,
        59,
        59,
        999,
      );
      final normalizedTs = Timestamp.fromDate(normalizedExpiry);

      await _db.runTransaction((tx) async {
        final docRef = _ingredientsCol.doc(cleanIngredientId);
        final snap = await tx.get(docRef);
        if (!snap.exists) throw Exception('Ingredient not found');
        final data = snap.data() ?? {};
        final branchExpiryBatches = Map<String, dynamic>.from(
          data['branchExpiryBatches'] as Map? ?? {},
        );
        final rawBranchBatches = branchExpiryBatches[cleanBranchId] is List
            ? List<Map<String, dynamic>>.from(
                (branchExpiryBatches[cleanBranchId] as List).whereType<Map>())
            : <Map<String, dynamic>>[];
        final branchStocks =
            Map<String, dynamic>.from(data['branchStocks'] as Map? ?? {});
        final stock = _safeDouble(branchStocks[cleanBranchId]);

        var matched = false;
        final updatedBatches = <Map<String, dynamic>>[];
        for (final b in rawBranchBatches) {
          final copy = Map<String, dynamic>.from(b);
          final bid = (copy['batchId'] ?? '').toString().trim();
          final bExpiry = copy['expiryDate'];
          final isUnknown = bExpiry == null ||
              copy['status'] == PerishableBatchUtils.statusUnknownExpiry;
          if (bid == cleanBatchId ||
              (cleanBatchId.startsWith('expiry_review_batch_') &&
                  isUnknown &&
                  !matched)) {
            matched = true;
            copy['expiryDate'] = normalizedTs;
            copy['status'] = PerishableBatchUtils.statusActive;
            copy.remove('warning');
          }
          updatedBatches.add(copy);
        }

        if (!matched) {
          final batchQty =
              (quantity != null && quantity > 0) ? quantity : stock;
          updatedBatches.add({
            'batchId': cleanBatchId.startsWith('expiry_review_batch_')
                ? 'batch_${cleanBranchId}_${DateTime.now().millisecondsSinceEpoch}'
                : cleanBatchId,
            'quantity': batchQty > 0 ? batchQty : 1.0,
            'initialQuantity': batchQty > 0 ? batchQty : 1.0,
            'expiryDate': normalizedTs,
            'receivedAt': Timestamp.fromDate(DateTime.now()),
            'sourceType': 'expiry_review_assigned',
            'unit': (data['unit'] ?? '').toString(),
            'costPerUnit': _safeDouble(data['costPerUnit']),
            'status': PerishableBatchUtils.statusActive,
          });
        }

        final formatted = PerishableBatchUtils.formatBatches(updatedBatches);
        branchExpiryBatches[cleanBranchId] = formatted;

        tx.update(docRef, {
          'branchExpiryBatches': branchExpiryBatches,
          'expiryDate': normalizedTs,
          'updatedAt': Timestamp.fromDate(DateTime.now()),
        });

        final movDoc =
            _db.collection(AppConstants.collectionStockMovements).doc();
        tx.set(movDoc, {
          'branchIds': [cleanBranchId],
          'ingredientId': cleanIngredientId,
          'ingredientName': (data['name'] ?? cleanIngredientId).toString(),
          'movementType': 'expiry_assigned',
          'quantity': quantity ?? stock,
          'unit': (data['unit'] ?? '').toString(),
          'referenceId': cleanBatchId,
          'reason': 'Expiry date assigned to reviewed stock',
          'recordedBy': recordedBy,
          'createdAt': Timestamp.fromDate(DateTime.now()),
        });
      });

      // Best effort notify cloud function if configured
      try {
        final callable =
            _functions.httpsCallable('inventoryResolveExpiryReviewStock');
        await callable.call(<String, dynamic>{
          'ingredientId': cleanIngredientId,
          'branchId': cleanBranchId,
          'batchId': cleanBatchId,
          'action': cleanAction,
          'expiryDate': normalizedExpiry.toIso8601String(),
          if (quantity != null && quantity > 0) 'quantity': quantity,
          if (unitCost != null && unitCost >= 0) 'unitCost': unitCost,
          if (estimatedLoss != null && estimatedLoss >= 0)
            'estimatedLoss': estimatedLoss,
          'recordedBy': recordedBy.trim(),
          if (recordedByName?.trim().isNotEmpty ?? false)
            'recordedByName': recordedByName!.trim(),
          if (recordedByEmail?.trim().isNotEmpty ?? false)
            'recordedByEmail': recordedByEmail!.trim(),
          if (recordedByUid?.trim().isNotEmpty ?? false)
            'recordedByUid': recordedByUid!.trim(),
        });
      } catch (e) {
        debugPrint('Direct update succeeded; cloud function call notice: $e');
      }

      return false;
    }

    final callable =
        _functions.httpsCallable('inventoryResolveExpiryReviewStock');
    final result = await callable.call(<String, dynamic>{
      'ingredientId': cleanIngredientId,
      'branchId': cleanBranchId,
      'batchId': cleanBatchId,
      'action': cleanAction,
      if (expiryDate != null) 'expiryDate': expiryDate.toIso8601String(),
      if (quantity != null && quantity > 0) 'quantity': quantity,
      if (unitCost != null && unitCost >= 0) 'unitCost': unitCost,
      if (estimatedLoss != null && estimatedLoss >= 0)
        'estimatedLoss': estimatedLoss,
      'recordedBy': recordedBy.trim(),
      if (recordedByName?.trim().isNotEmpty ?? false)
        'recordedByName': recordedByName!.trim(),
      if (recordedByEmail?.trim().isNotEmpty ?? false)
        'recordedByEmail': recordedByEmail!.trim(),
      if (recordedByUid?.trim().isNotEmpty ?? false)
        'recordedByUid': recordedByUid!.trim(),
    });
    final data = result.data;
    return data is Map && data['alreadyHandled'] == true;
  }

  static String _missingExpiryBatchId(String ingredientId, String branchId) {
    final raw = 'expiry_review_batch_${ingredientId}_${branchId}_missing';
    return raw
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')
        .replaceAll(RegExp(r'_+'), '_');
  }

  Future<void> deleteWasteEntry(
    String wasteEntryId, {
    String? deletedBy,
  }) async {
    await InventoryFeatureGuard.requireRouteKey(
      'waste',
      action: 'deleting waste',
    );
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'waste.delete',
        description: 'Delete waste entry $wasteEntryId',
        idempotencyKey: 'waste_delete_$wasteEntryId',
        payload: {
          'wasteEntryId': wasteEntryId,
          'deletedBy': deletedBy,
        },
      );
      return;
    }
    await _db.runTransaction((tx) async {
      // 1. ALL READS FIRST (Firestore requires all reads before writes)
      final ref = _wasteCol.doc(wasteEntryId);
      final snap = await tx.get(ref);
      if (!snap.exists) return;
      final data = snap.data()!;
      final itemType = (data['itemType'] ?? '').toString();
      final deducted = data['inventoryDeducted'] == true ||
          (itemType == 'ingredient' && data['inventoryDeducted'] != false);
      final itemId = (data['itemId'] ?? '').toString();
      final branchIdsRaw = data['branchIds'];
      final branchId = branchIdsRaw is List
          ? (branchIdsRaw.isNotEmpty ? branchIdsRaw.first.toString() : '')
          : (branchIdsRaw ?? data['branchId'] ?? '').toString();
      final qty = _safeDouble(data['actualDeducted'] ?? data['quantity']);
      final portionDeducted = _safeDouble(data['portionDeducted']);
      final deductedIngredientsRaw =
          (data['deductedIngredients'] as List? ?? const [])
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();

      // Read ingredient docs up front
      final Map<String, DocumentSnapshot<Map<String, dynamic>>> ingSnaps = {};
      if (deducted && branchId.isNotEmpty) {
        if (deductedIngredientsRaw.isNotEmpty) {
          for (final row in deductedIngredientsRaw) {
            final ingId = (row['ingredientId'] ?? '').toString().trim();
            if (ingId.isNotEmpty && !ingSnaps.containsKey(ingId)) {
              ingSnaps[ingId] = await tx.get(_ingredientsCol.doc(ingId));
            }
          }
        } else if (itemType == 'ingredient' && itemId.isNotEmpty && qty > 0) {
          ingSnaps[itemId] = await tx.get(_ingredientsCol.doc(itemId));
        }
      }

      // Read menu item doc up front if portions were deducted
      DocumentSnapshot<Map<String, dynamic>>? menuSnap;
      if (deducted &&
          (portionDeducted > 0 ||
              itemType == 'menu_item' ||
              itemType == 'dish') &&
          itemId.isNotEmpty &&
          branchId.isNotEmpty) {
        menuSnap = await tx.get(_menuItemsCol.doc(itemId));
      }

      final hasIngredientRollback = ingSnaps.values.any((s) => s.exists);
      final hasPortionRollback =
          portionDeducted > 0 && menuSnap != null && menuSnap.exists;
      final bool inventoryRollback =
          hasIngredientRollback || hasPortionRollback;

      // 2. ALL WRITES SECOND
      final auditRef = _db.collection('inventory_audit_events').doc();
      tx.set(auditRef, {
        'eventType': 'waste_entry_deleted',
        'sourceType': 'waste_entry',
        'sourceId': wasteEntryId,
        'branchIds': branchId.isNotEmpty ? [branchId] : [],
        'itemType': itemType,
        'itemId': itemId,
        'itemName': (data['itemName'] ?? '').toString(),
        'quantity': qty,
        'inventoryRollback': inventoryRollback,
        if (portionDeducted > 0) 'portionDeductedRollback': portionDeducted,
        if (deductedIngredientsRaw.isNotEmpty)
          'deductedIngredientsRollbackCount': deductedIngredientsRaw.length,
        'deletedBy':
            deletedBy?.trim().isNotEmpty == true ? deletedBy!.trim() : 'system',
        'createdAt': FieldValue.serverTimestamp(),
        'snapshot': data,
      });

      tx.delete(ref);

      // Rollback dish portion stock if portions were deducted
      if (hasPortionRollback) {
        DishStockService.restorePortions(
          tx,
          menuItemId: itemId,
          branchId: branchId,
          quantity: portionDeducted,
        );

        final movRef =
            _db.collection(AppConstants.collectionStockMovements).doc();
        tx.set(movRef, {
          'branchIds': branchId.isNotEmpty ? [branchId] : [],
          'menuItemId': itemId,
          'ingredientName': (data['itemName'] ?? itemId).toString(),
          'movementType': 'waste_rollback',
          'itemType': AppConstants.transferItemTypeDish,
          'quantity': portionDeducted,
          'unit': 'portions',
          'referenceId': wasteEntryId,
          'reason': 'Waste entry deletion rollback (restored dish portions)',
          'recordedBy': deletedBy?.trim().isNotEmpty == true
              ? deletedBy!.trim()
              : 'system',
          'createdAt': Timestamp.fromDate(DateTime.now()),
        });
      }

      // Rollback deducted ingredients
      if (deductedIngredientsRaw.isNotEmpty) {
        for (final row in deductedIngredientsRaw) {
          final ingId = (row['ingredientId'] ?? '').toString().trim();
          final lineQty = _safeDouble(row['quantity']);
          if (ingId.isEmpty || lineQty <= 0) continue;
          final ingSnap = ingSnaps[ingId];
          if (ingSnap == null || !ingSnap.exists) continue;

          final ing = ingSnap.data()!;
          final branchStocks =
              ing['branchStocks'] as Map<String, dynamic>? ?? {};
          final before = (branchStocks[branchId] as num?)?.toDouble() ?? 0.0;
          final after = before + lineQty;
          final updateData = <String, dynamic>{
            'branchStocks.$branchId': after,
            'updatedAt': Timestamp.fromDate(DateTime.now()),
          };

          var batchAllocations = <Map<String, dynamic>>[];
          if (ing['isPerishable'] == true) {
            final restored = PerishableBatchUtils.restoreAllocations(
              PerishableBatchUtils.batchesForBranch(ing, branchId),
              allocations: (row['batchAllocations'] as List? ?? const [])
                  .whereType<Map>()
                  .map((entry) => Map<String, dynamic>.from(entry))
                  .toList(),
              fallbackQuantity: lineQty,
              branchId: branchId,
              unit: (ing['unit'] ?? row['unit'] ?? '').toString(),
              costPerUnit: (ing['costPerUnit'] as num?)?.toDouble() ?? 0.0,
              receivedAt: TimeUtils.nowQatar(),
              sourceType: 'waste_rollback',
              sourceId: wasteEntryId,
            );
            updateData['branchExpiryBatches.$branchId'] = restored.batches;
            batchAllocations = restored.allocations;
          }
          tx.update(_ingredientsCol.doc(ingId), updateData);

          final movRef =
              _db.collection(AppConstants.collectionStockMovements).doc();
          tx.set(movRef, {
            'branchIds': branchId.isNotEmpty ? [branchId] : [],
            'ingredientId': ingId,
            'ingredientName':
                (row['ingredientName'] ?? ing['name'] ?? ingId).toString(),
            'movementType': 'waste_rollback',
            'quantity': lineQty,
            'balanceBefore': before,
            'balanceAfter': after,
            'referenceId': wasteEntryId,
            'reason':
                'Waste entry deletion rollback: ${(data['itemName'] ?? '').toString()}',
            if (batchAllocations.isNotEmpty)
              'batchAllocations': batchAllocations,
            'recordedBy': deletedBy?.trim().isNotEmpty == true
                ? deletedBy!.trim()
                : 'system',
            'createdAt': Timestamp.fromDate(DateTime.now()),
          });
        }
      } else if (itemType == 'ingredient' &&
          itemId.isNotEmpty &&
          ingSnaps.containsKey(itemId)) {
        final ingSnap = ingSnaps[itemId];
        if (ingSnap != null && ingSnap.exists) {
          final ing = ingSnap.data()!;
          final branchStocks =
              ing['branchStocks'] as Map<String, dynamic>? ?? {};
          final targetBranch = branchId;
          final before =
              (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;
          final after = before + qty;
          final updateData = <String, dynamic>{
            'branchStocks.$targetBranch': after,
            'updatedAt': Timestamp.fromDate(DateTime.now()),
          };
          var batchAllocations = <Map<String, dynamic>>[];
          if (ing['isPerishable'] == true) {
            final restored = PerishableBatchUtils.restoreAllocations(
              PerishableBatchUtils.batchesForBranch(ing, targetBranch),
              allocations: (data['batchAllocations'] as List? ?? const [])
                  .whereType<Map>()
                  .map((entry) => Map<String, dynamic>.from(entry))
                  .toList(),
              fallbackQuantity: qty,
              branchId: targetBranch,
              unit: (ing['unit'] ?? data['unit'] ?? '').toString(),
              costPerUnit: (ing['costPerUnit'] as num?)?.toDouble() ?? 0.0,
              receivedAt: TimeUtils.nowQatar(),
              sourceType: 'waste_rollback',
              sourceId: wasteEntryId,
            );
            updateData['branchExpiryBatches.$targetBranch'] = restored.batches;
            batchAllocations = restored.allocations;
          }
          tx.update(_ingredientsCol.doc(itemId), updateData);

          final movRef =
              _db.collection(AppConstants.collectionStockMovements).doc();
          tx.set(movRef, {
            'branchIds': branchId.isNotEmpty ? [branchId] : [],
            'ingredientId': itemId,
            'ingredientName': (data['itemName'] ?? '').toString(),
            'movementType': 'manual_adjustment',
            'quantity': qty,
            'balanceBefore': before,
            'balanceAfter': after,
            'referenceId': wasteEntryId,
            'reason': 'Waste entry deletion rollback',
            if (batchAllocations.isNotEmpty)
              'batchAllocations': batchAllocations,
            'recordedBy': deletedBy?.trim().isNotEmpty == true
                ? deletedBy!.trim()
                : 'system',
            'createdAt': Timestamp.fromDate(DateTime.now()),
          });
        }
      }
    });
  }

  double _safeDouble(dynamic value) {
    if (value is num) {
      final parsed = value.toDouble();
      return parsed.isFinite ? parsed : 0.0;
    }
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      if (parsed != null && parsed.isFinite) return parsed;
    }
    return 0.0;
  }

  DateTime? _safeDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }
}
