import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../utils/perishable_batch_utils.dart';
import '../../utils/safe_firestore_value.dart';
import 'offline_inventory_queue.dart';
import 'dish_stock_service.dart';
import 'inventory_branch_query_helper.dart';
import '../ingredients/recipe_service.dart';

/// ═══════════════════════════════════════════════════════════════════════════
/// PRODUCTION SERVICE
/// ═══════════════════════════════════════════════════════════════════════════
/// Central Kitchen production batch management — tracks raw material
/// consumption and finished/semi-finished goods output.
///
/// Flow: Plan batch → Start production → Consume raw materials →
///       Record output → Complete batch → Distribute via transfers
///
/// All stock mutations use Firestore transactions for atomicity.
/// ═══════════════════════════════════════════════════════════════════════════
class ProductionService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _batchesCol =>
      _db.collection(AppConstants.collectionProductionBatches);

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _db.collection(AppConstants.collectionIngredients);

  CollectionReference<Map<String, dynamic>> get _movementsCol =>
      _db.collection(AppConstants.collectionStockMovements);

  CollectionReference<Map<String, dynamic>> get _menuItemsCol =>
      _db.collection(AppConstants.collectionMenuItems);

  // ─── BATCH LIFECYCLE ──────────────────────────────────────────────────────

  /// Create a new production batch (planned status).
  Future<String> createBatch({
    required String branchId,
    required String branchName,
    required List<Map<String, dynamic>> inputs, // raw materials
    required List<Map<String, dynamic>> outputs, // finished goods
    required String createdBy,
    required DateTime productionDate,
    double expectedYield = 0.0,
    String? notes,
    String? operationId,
  }) async {
    if (inputs.isEmpty) {
      throw Exception('Production batch must have at least one input');
    }
    if (outputs.isEmpty) {
      throw Exception('Production batch must have at least one output');
    }
    final stableOpId = operationId?.trim().isNotEmpty == true
        ? operationId!.trim()
        : 'production_create_${branchId}_${TimeUtils.nowQatar().microsecondsSinceEpoch}_${Random.secure().nextInt(0x7fffffff).toRadixString(36)}';
    if (!await ConnectionUtils.hasInternetConnection()) {
      return OfflineInventoryQueue.queueOperation(
        type: 'production.create_batch',
        branchIds: [branchId],
        createdBy: createdBy,
        description: 'Create production batch',
        idempotencyKey: stableOpId,
        payload: {
          'branchIds': [branchId],
          'branchName': branchName,
          'inputs': inputs,
          'outputs': outputs,
          'createdBy': createdBy,
          'productionDate': productionDate,
          'expectedYield': expectedYield,
          'notes': notes,
          'operationId': stableOpId,
        },
      );
    }

    final batchNumber = _generateBatchNumber();

    final doc = _batchesCol.doc();
    await doc.set({
      'batchNumber': batchNumber,
      'branchIds': [branchId],
      'branchName': branchName,
      'status': AppConstants.productionStatusPlanned,
      'productionDate': Timestamp.fromDate(productionDate),
      'inputs': inputs
          .map((i) => {
                'ingredientId': i['ingredientId'] ?? '',
                'ingredientName': i['ingredientName'] ?? '',
                'plannedQuantity':
                    (i['plannedQuantity'] as num?)?.toDouble() ?? 0,
                'actualQuantity': 0.0,
                'unit': i['unit'] ?? 'pieces',
                'costPerUnit': (i['costPerUnit'] as num?)?.toDouble() ?? 0,
              })
          .toList(),
      'outputs': outputs
          .map((o) => {
                'itemType':
                    o['itemType'] ?? 'ingredient', // 'ingredient' or 'dish'
                'itemId': o['itemId'] ?? '',
                'itemName': o['itemName'] ?? '',
                'expectedQuantity':
                    (o['expectedQuantity'] as num?)?.toDouble() ?? 0,
                'actualQuantity': 0.0,
                'unit': o['unit'] ?? 'pieces',
                'valuePerUnit': (o['valuePerUnit'] as num?)?.toDouble() ?? 0,
              })
          .toList(),
      'expectedYield': expectedYield,
      'actualYield': 0.0,
      'notes': notes ?? '',
      'createdBy': createdBy,
      'createdAt': FieldValue.serverTimestamp(),
      'startedAt': null,
      'completedBy': null,
      'completedAt': null,
    });

    debugPrint('✅ Production batch ${doc.id} created ($batchNumber)');
    return doc.id;
  }

  /// Start production (move to in_progress).
  Future<void> startProduction({
    required String batchId,
    required String startedBy,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'production.start',
        createdBy: startedBy,
        description: 'Start production batch $batchId',
        idempotencyKey: 'production_start_$batchId',
        payload: {
          'batchId': batchId,
          'startedBy': startedBy,
        },
      );
      return;
    }
    await _batchesCol.doc(batchId).update({
      'status': AppConstants.productionStatusInProgress,
      'startedBy': startedBy,
      'startedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Complete production — deduct raw materials, credit finished goods.
  /// This is the critical transaction that moves stock.
  Future<void> completeProduction({
    required String batchId,
    required String completedBy,
    required List<Map<String, dynamic>> actualInputs, // actual quantities used
    required List<Map<String, dynamic>>
        actualOutputs, // actual quantities produced
    double actualYield = 0.0,
    String? operationId,
  }) async {
    final stableOpId = operationId?.trim().isNotEmpty == true
        ? operationId!.trim()
        : 'production_complete_${batchId}_${TimeUtils.nowQatar().microsecondsSinceEpoch}_${Random.secure().nextInt(0x7fffffff).toRadixString(36)}';
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'production.complete',
        createdBy: completedBy,
        description: 'Complete production batch $batchId',
        idempotencyKey: stableOpId,
        payload: {
          'batchId': batchId,
          'completedBy': completedBy,
          'actualInputs': actualInputs,
          'actualOutputs': actualOutputs,
          'actualYield': actualYield,
          'operationId': stableOpId,
        },
      );
      return;
    }

    final costChangedItemIds = <String>{};

    await _db.runTransaction<void>((transaction) async {
      final batchRef = _batchesCol.doc(batchId);
      final batchSnap = await transaction.get(batchRef);

      if (!batchSnap.exists) throw Exception('Production batch not found');
      final batchData = batchSnap.data()!;
      final status = batchData['status'] as String? ?? '';

      if (status != AppConstants.productionStatusInProgress &&
          status != AppConstants.productionStatusPlanned) {
        throw Exception(
            'Batch must be planned or in-progress to complete. Current: $status');
      }

      final branchIds = batchData['branchIds'] is List
          ? List<String>.from(batchData['branchIds'])
          : <String>[];
      if (branchIds.isEmpty) {
        throw Exception('Production batch is missing branchIds');
      }
      final branchId = branchIds.first;
      final batchNumber = batchData['batchNumber'] as String? ?? '';
      final expectedYield = (batchData['expectedYield'] as num?)?.toDouble() ?? 0.0;

      // ── READ all ingredient and dish docs first (Firestore transaction rule) ──
      final ingredientSnaps =
          <String, DocumentSnapshot<Map<String, dynamic>>>{};
      final menuItemSnaps =
          <String, DocumentSnapshot<Map<String, dynamic>>>{};

      for (final input in actualInputs) {
        final ingId = (input['ingredientId'] ?? '').toString().trim();
        if (ingId.isNotEmpty && !ingredientSnaps.containsKey(ingId)) {
          ingredientSnaps[ingId] =
              await transaction.get(_ingredientsCol.doc(ingId));
        }
      }

      for (final output in actualOutputs) {
        final itemType = (output['itemType'] ?? 'ingredient').toString();
        final itemId = (output['itemId'] ?? '').toString().trim();
        if (itemId.isEmpty) continue;

        if (itemType == 'ingredient') {
          if (!ingredientSnaps.containsKey(itemId)) {
            ingredientSnaps[itemId] =
                await transaction.get(_ingredientsCol.doc(itemId));
          }
        } else if (itemType == 'dish' || itemType == 'menu_item') {
          if (!menuItemSnaps.containsKey(itemId)) {
            menuItemSnaps[itemId] =
                await transaction.get(_menuItemsCol.doc(itemId));
          }
        }
      }

      // ── Maintain in-memory running state so duplicate or self-referencing
      //    ingredients across inputs & outputs never overwrite each other. ──
      final runningIngStock = <String, double>{};
      final runningIngBatches = <String, List<Map<String, dynamic>>>{};
      final runningIngBatchesMutated = <String>{};
      final runningIngCostOverride = <String, double>{};
      final touchedIngIds = <String>{};

      for (final entry in ingredientSnaps.entries) {
        if (!entry.value.exists) continue;
        final ingData = entry.value.data()!;
        final branchStocks =
            ingData['branchStocks'] as Map<String, dynamic>? ?? {};
        runningIngStock[entry.key] =
            (branchStocks[branchId] as num?)?.toDouble() ?? 0.0;
        runningIngBatches[entry.key] =
            PerishableBatchUtils.batchesForBranch(ingData, branchId);
      }

      final runningMenuAdd = <String, double>{};
      final runningMenuCostOverride = <String, double>{};

      // ── DEDUCT raw materials (inputs) with HACCP Expiry & Cost Aggregation ──
      double totalBatchInputCost = 0.0;
      DateTime? earliestInputExpiry;
      final movementDocs = <Map<String, dynamic>>[];

      for (final input in actualInputs) {
        final ingId = (input['ingredientId'] ?? '').toString().trim();
        if (ingId.isEmpty) continue;
        final qty = (input['actualQuantity'] as num?)?.toDouble() ?? 0;
        if (qty <= 0) continue;

        final ingSnap = ingredientSnaps[ingId];
        if (ingSnap == null || !ingSnap.exists) {
          throw Exception(
            'Cannot complete production: input ingredient "$ingId" no longer exists.',
          );
        }

        final ingData = ingSnap.data()!;
        final currentStock = runningIngStock[ingId] ?? 0.0;
        final unitCost = (ingData['costPerUnit'] as num?)?.toDouble() ??
            (input['costPerUnit'] as num?)?.toDouble() ??
            0.0;

        double effectiveDeduction = qty;
        var batchAllocations = <Map<String, dynamic>>[];

        if (ingData['isPerishable'] == true) {
          final batches = runningIngBatches[ingId] ?? <Map<String, dynamic>>[];
          final mutation = PerishableBatchUtils.consumeFifo(
            batches,
            quantity: qty,
            includeExpired: false,
            includeUnknown: false,
          );
          if (mutation.appliedQuantity + 0.0001 < qty) {
            throw Exception(
              'Cannot complete production: insufficient unexpired usable stock for "${ingData['name'] ?? ingId}". Requested: $qty, Available usable: ${mutation.appliedQuantity}.',
            );
          }
          effectiveDeduction = mutation.appliedQuantity;
          runningIngBatches[ingId] = mutation.batches;
          runningIngBatchesMutated.add(ingId);
          batchAllocations = mutation.allocations;

          // Track earliest expiry date among all consumed batches (HACCP food safety rule)
          for (final alloc in mutation.allocations) {
            final exp = SafeFirestoreValue.timestamp(alloc['expiryDate']);
            if (exp != null) {
              final currentEarliest = earliestInputExpiry;
              if (currentEarliest == null || exp.isBefore(currentEarliest)) {
                earliestInputExpiry = exp;
              }
            }
          }
        } else if (currentStock + 0.0001 < qty) {
          throw Exception(
            'Cannot complete production: insufficient stock for "${ingData['name'] ?? ingId}". Requested: $qty, Available: $currentStock.',
          );
        }

        totalBatchInputCost += (effectiveDeduction * unitCost);

        final newStock = max(0.0, currentStock - effectiveDeduction);
        runningIngStock[ingId] = newStock;
        touchedIngIds.add(ingId);

        movementDocs.add({
          'branchIds': [branchId],
          'ingredientId': ingId,
          'ingredientName': (ingData['name'] ?? '').toString(),
          'movementType': 'production_consumption',
          'quantity': -effectiveDeduction,
          'unitCost': unitCost,
          'totalCost': effectiveDeduction * unitCost,
          'balanceBefore': currentStock,
          'balanceAfter': newStock,
          'referenceId': batchId,
          'reason': 'Production batch $batchNumber — raw material consumed',
          if (batchAllocations.isNotEmpty)
            'batchAllocations': batchAllocations,
          'recordedBy': completedBy,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }

      // ── CREDIT finished goods: safe unit-aware cost allocation ──
      final activeOutputs = actualOutputs
          .where((o) =>
              (o['itemId'] ?? '').toString().trim().isNotEmpty &&
              ((o['actualQuantity'] as num?)?.toDouble() ?? 0.0) > 0)
          .toList();
      double totalActualOutputWeight = 0.0;
      double totalExplicitOutputValue = 0.0;
      final outputUnits = <String>{};
      for (final o in activeOutputs) {
        final q = (o['actualQuantity'] as num?)?.toDouble() ?? 0.0;
        final v = (o['valuePerUnit'] as num?)?.toDouble() ?? 0.0;
        totalActualOutputWeight += q;
        totalExplicitOutputValue += q * v;
        outputUnits.add((o['unit'] ?? 'pieces').toString().trim().toLowerCase());
      }
      final hasMixedUnits = outputUnits.length > 1;

      double allocatedUnitCostFor(Map<String, dynamic> output, double qty) {
        final explicitUnitValue =
            (output['valuePerUnit'] as num?)?.toDouble() ?? 0.0;
        if (totalBatchInputCost <= 0 || qty <= 0) return explicitUnitValue;
        // Single output or homogeneous units -> allocate directly by quantity.
        if (!hasMixedUnits && totalActualOutputWeight > 0) {
          return double.parse(
            (totalBatchInputCost / totalActualOutputWeight).toStringAsFixed(4),
          );
        }
        // Mixed units -> allocate proportionally by explicit output value share.
        if (totalExplicitOutputValue > 0 && explicitUnitValue > 0) {
          final share = (qty * explicitUnitValue) / totalExplicitOutputValue;
          return double.parse(
            ((totalBatchInputCost * share) / qty).toStringAsFixed(4),
          );
        }
        // Fallback: preserve explicit valuePerUnit rather than corrupting mixed units.
        return explicitUnitValue;
      }

      double resolvedOutputUnitCost = 0.0;
      final nowQatar = TimeUtils.nowQatar();

      for (final output in activeOutputs) {
        final itemType = (output['itemType'] ?? 'ingredient').toString();
        final itemId = (output['itemId'] ?? '').toString().trim();
        final qty = (output['actualQuantity'] as num?)?.toDouble() ?? 0;

        final double trueOutputUnitCost = allocatedUnitCostFor(output, qty);
        if (resolvedOutputUnitCost == 0.0 && trueOutputUnitCost > 0) {
          resolvedOutputUnitCost = trueOutputUnitCost;
        }

        if (itemType == 'ingredient') {
          final ingSnap = ingredientSnaps[itemId];
          if (ingSnap == null || !ingSnap.exists) {
            throw Exception(
              'Cannot complete production: output ingredient "$itemId" no longer exists.',
            );
          }

          final ingData = ingSnap.data()!;
          final currentStock = runningIngStock[itemId] ?? 0.0;
          final newStock = currentStock + qty;
          runningIngStock[itemId] = newStock;
          touchedIngIds.add(itemId);

          if (trueOutputUnitCost > 0 && !hasMixedUnits) {
            runningIngCostOverride[itemId] = trueOutputUnitCost;
            costChangedItemIds.add(itemId);
          }

          var batchAllocations = <Map<String, dynamic>>[];
          if (ingData['isPerishable'] == true) {
            final shelfLife =
                (ingData['shelfLifeDays'] as num?)?.toInt() ?? 3;
            final theoreticalExpiry = nowQatar.add(Duration(days: shelfLife));

            // HACCP Rule: Finished batch expiry CANNOT exceed earliest input ingredient expiry
            final earliest = earliestInputExpiry;
            final DateTime resolvedExpiry =
                earliest != null && earliest.isBefore(theoreticalExpiry)
                    ? earliest
                    : theoreticalExpiry;

            final mutation = PerishableBatchUtils.addBatch(
              runningIngBatches[itemId] ?? <Map<String, dynamic>>[],
              quantity: qty,
              branchId: branchId,
              unit: (ingData['unit'] ?? '').toString(),
              costPerUnit: trueOutputUnitCost > 0
                  ? trueOutputUnitCost
                  : ((ingData['costPerUnit'] as num?)?.toDouble() ?? 0.0),
              receivedAt: nowQatar,
              sourceType: 'production_output',
              sourceId: batchId,
              expiryDate: resolvedExpiry,
              shelfLifeDaysSnapshot: shelfLife,
            );
            runningIngBatches[itemId] = mutation.batches;
            runningIngBatchesMutated.add(itemId);
            batchAllocations = mutation.allocations;
          }

          movementDocs.add({
            'branchIds': [branchId],
            'ingredientId': itemId,
            'ingredientName': (ingData['name'] ?? '').toString(),
            'movementType': 'production_output',
            'quantity': qty,
            'unitCost': trueOutputUnitCost,
            'totalValue': qty * trueOutputUnitCost,
            'balanceBefore': currentStock,
            'balanceAfter': newStock,
            'referenceId': batchId,
            'reason':
                'Production batch $batchNumber — finished goods produced (shrinkage absorbed)',
            if (batchAllocations.isNotEmpty)
              'batchAllocations': batchAllocations,
            'recordedBy': completedBy,
            'createdAt': FieldValue.serverTimestamp(),
          });
        } else if (itemType == 'dish' || itemType == 'menu_item') {
          final menuSnap = menuItemSnaps[itemId];
          if (menuSnap == null || !menuSnap.exists) {
            throw Exception(
              'Cannot complete production: output dish "$itemId" no longer exists.',
            );
          }
          final menuData = menuSnap.data() ?? {};
          final currentStock =
              DishStockService.getSellableStockFromData(menuData, branchId) +
                  (runningMenuAdd[itemId] ?? 0.0);
          final newStock = currentStock + qty;
          runningMenuAdd[itemId] = (runningMenuAdd[itemId] ?? 0.0) + qty;
          if (trueOutputUnitCost > 0 && !hasMixedUnits) {
            runningMenuCostOverride[itemId] = trueOutputUnitCost;
          }

          movementDocs.add({
            'branchIds': [branchId],
            'menuItemId': itemId,
            'ingredientName':
                (menuData['name'] ?? output['itemName'] ?? itemId).toString(),
            'movementType': 'production_output',
            'itemType': AppConstants.transferItemTypeDish,
            'quantity': qty,
            'unitCost': trueOutputUnitCost,
            'unit': (output['unit'] ?? 'portions').toString(),
            'balanceBefore': currentStock,
            'balanceAfter': newStock,
            'referenceId': batchId,
            'reason':
                'Production batch $batchNumber — finished dish portions produced (shrinkage absorbed)',
            'recordedBy': completedBy,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }
      }

      // ── Single transaction.update per ingredient & menu_item doc ──
      for (final ingId in touchedIngIds) {
        final updateData = <String, dynamic>{
          'branchStocks.$branchId': runningIngStock[ingId] ?? 0.0,
          'updatedAt': FieldValue.serverTimestamp(),
        };
        if (runningIngBatchesMutated.contains(ingId)) {
          updateData['branchExpiryBatches.$branchId'] =
              runningIngBatches[ingId] ?? <Map<String, dynamic>>[];
        }
        final costOverride = runningIngCostOverride[ingId];
        if (costOverride != null && costOverride > 0) {
          updateData['costPerUnit'] = costOverride;
        }
        transaction.update(_ingredientsCol.doc(ingId), updateData);
      }

      for (final entry in runningMenuAdd.entries) {
        final costOverride = runningMenuCostOverride[entry.key];
        transaction.update(_menuItemsCol.doc(entry.key), {
          'branchPortionStocks.$branchId.${DishStockService.purposePosOrOnline}':
              FieldValue.increment(entry.value),
          if (costOverride != null && costOverride > 0)
            'dishCost': costOverride,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }

      for (final mov in movementDocs) {
        transaction.set(_movementsCol.doc(), mov);
      }

      // ── UPDATE batch document ──
      transaction.update(batchRef, {
        'status': AppConstants.productionStatusCompleted,
        'completedBy': completedBy,
        'completedAt': FieldValue.serverTimestamp(),
        'inputs': actualInputs,
        'outputs': actualOutputs,
        'actualYield': actualYield > 0 ? actualYield : totalActualOutputWeight,
        'totalInputCost': totalBatchInputCost,
        'unitOutputCost': resolvedOutputUnitCost,
        'yieldLossPercent': expectedYield > 0 && actualYield > 0
            ? max(0.0, ((expectedYield - actualYield) / expectedYield) * 100)
            : 0.0,
      });
    }).timeout(const Duration(seconds: 30));

    // Recalculate downstream recipes if ingredient valuation changed
    for (final itemId in costChangedItemIds) {
      try {
        await RecipeService().recalculateCosts(targetIngredientId: itemId);
      } catch (e) {
        debugPrint('⚠️ Error recalculating downstream recipes for $itemId: $e');
      }
    }

    debugPrint('✅ Production batch $batchId completed with shrinkage absorbed');
  }

  /// Cancel a production batch.
  Future<void> cancelBatch({
    required String batchId,
    required String cancelledBy,
    String? reason,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'production.cancel',
        createdBy: cancelledBy,
        description: 'Cancel production batch $batchId',
        idempotencyKey: 'production_cancel_$batchId',
        payload: {
          'batchId': batchId,
          'cancelledBy': cancelledBy,
          'reason': reason,
        },
      );
      return;
    }
    final batchRef = _batchesCol.doc(batchId);
    await _db.runTransaction<void>((transaction) async {
      final snap = await transaction.get(batchRef);
      if (!snap.exists) throw Exception('Batch not found');

      final status = snap.data()?['status'] as String? ?? '';
      if (status == AppConstants.productionStatusCompleted) {
        throw Exception('Cannot cancel a completed batch');
      }
      if (status == AppConstants.productionStatusCancelled) {
        return;
      }

      transaction.update(batchRef, {
        'status': AppConstants.productionStatusCancelled,
        'cancelledBy': cancelledBy,
        'cancelledAt': FieldValue.serverTimestamp(),
        'cancelReason': reason ?? 'Cancelled',
      });
    });
  }

  // ─── STREAMS ──────────────────────────────────────────────────────────────

  /// Stream production batches for a branch.
  Stream<List<Map<String, dynamic>>> streamBatches({
    required String branchId,
    String? statusFilter,
  }) {
    Query<Map<String, dynamic>> q =
        _batchesCol.where('branchIds', arrayContains: branchId);

    if (statusFilter != null && statusFilter.isNotEmpty) {
      q = q.where('status', isEqualTo: statusFilter);
    }

    return q.limit(100).snapshots().map((snap) {
      final list = snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
      list.sort((a, b) {
        final da = SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
        final db = SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
        return db.compareTo(da);
      });
      return list;
    });
  }

  /// Stream production batches for one or more branches.
  Stream<List<Map<String, dynamic>>> streamBatchesForBranches({
    required List<String> branchIds,
    String? statusFilter,
    bool isSuperAdmin = false,
  }) {
    final normalized = InventoryBranchQueryHelper.normalizeBranchIds(branchIds);
    if (normalized.isEmpty && !isSuperAdmin) {
      return Stream.value(<Map<String, dynamic>>[]);
    }
    Query<Map<String, dynamic>> q = _batchesCol;
    if (statusFilter != null && statusFilter.isNotEmpty) {
      q = q.where('status', isEqualTo: statusFilter);
    }
    if (normalized.isEmpty && isSuperAdmin) {
      return streamAllBatches(statusFilter: statusFilter);
    }
    if (normalized.length == 1) {
      return streamBatches(
        branchId: normalized.first,
        statusFilter: statusFilter,
      );
    }
    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: q.limit(100),
      branchIds: normalized,
      isSuperAdmin: isSuperAdmin,
    ).map((docs) {
      final list = docs.map((d) => {'id': d.id, ...d.data()}).toList();
      list.sort((a, b) {
        final da = SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
        final db = SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
        return db.compareTo(da);
      });
      return list;
    });
  }

  /// Stream all batches (for super admin).
  Stream<List<Map<String, dynamic>>> streamAllBatches({String? statusFilter}) {
    Query<Map<String, dynamic>> q = _batchesCol;

    if (statusFilter != null && statusFilter.isNotEmpty) {
      q = q.where('status', isEqualTo: statusFilter);
    }

    return q.limit(100).snapshots().map((snap) {
      final list = snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
      list.sort((a, b) {
        final da = SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
        final db = SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
        return db.compareTo(da);
      });
      return list;
    });
  }

  /// Get production yield statistics for a branch.
  Future<Map<String, dynamic>> getYieldStats(String branchId) async {
    final snap = await _batchesCol
        .where('branchIds', arrayContains: branchId)
        .where('status', isEqualTo: AppConstants.productionStatusCompleted)
        .get();

    if (snap.docs.isEmpty) {
      return {
        'totalBatches': 0,
        'avgYieldVariance': 0.0,
        'totalInputCost': 0.0,
        'totalOutputValue': 0.0
      };
    }

    double totalExpected = 0,
        totalActual = 0,
        totalInputCost = 0,
        totalOutputValue = 0;

    for (final doc in snap.docs) {
      final data = doc.data();
      totalExpected += (data['expectedYield'] as num?)?.toDouble() ?? 0;
      totalActual += (data['actualYield'] as num?)?.toDouble() ?? 0;

      final inputs = List<Map<String, dynamic>>.from(
        (data['inputs'] as List?)
                ?.map((e) => Map<String, dynamic>.from(e as Map)) ??
            [],
      );
      final outputs = List<Map<String, dynamic>>.from(
        (data['outputs'] as List?)
                ?.map((e) => Map<String, dynamic>.from(e as Map)) ??
            [],
      );

      for (final i in inputs) {
        final qty = (i['actualQuantity'] as num?)?.toDouble() ??
            (i['plannedQuantity'] as num?)?.toDouble() ??
            0;
        final cost = (i['costPerUnit'] as num?)?.toDouble() ?? 0;
        totalInputCost += qty * cost;
      }
      for (final o in outputs) {
        final qty = (o['actualQuantity'] as num?)?.toDouble() ??
            (o['expectedQuantity'] as num?)?.toDouble() ??
            0;
        final value = (o['valuePerUnit'] as num?)?.toDouble() ?? 0;
        totalOutputValue += qty * value;
      }
    }

    final avgYieldVariance = totalExpected > 0
        ? ((totalActual - totalExpected) / totalExpected) * 100
        : 0.0;

    return {
      'totalBatches': snap.docs.length,
      'avgYieldVariance': avgYieldVariance,
      'totalInputCost': totalInputCost,
      'totalOutputValue': totalOutputValue,
    };
  }

  // ─── HELPERS ──────────────────────────────────────────────────────────────

  String _generateBatchNumber() {
    final now = TimeUtils.nowQatar();
    final date =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final rand =
        Random.secure().nextInt(0x10000).toRadixString(16).toUpperCase().padLeft(4, '0');
    return 'PB-$date-$rand';
  }
}
