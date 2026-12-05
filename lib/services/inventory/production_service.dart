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
  }) async {
    if (inputs.isEmpty) {
      throw Exception('Production batch must have at least one input');
    }
    if (outputs.isEmpty) {
      throw Exception('Production batch must have at least one output');
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      return OfflineInventoryQueue.queueOperation(
        type: 'production.create_batch',
        branchIds: [branchId],
        createdBy: createdBy,
        description: 'Create production batch',
        idempotencyKey:
            'production_create_${branchId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'branchIds': [branchId],
          'branchName': branchName,
          'inputs': inputs,
          'outputs': outputs,
          'createdBy': createdBy,
          'productionDate': productionDate,
          'expectedYield': expectedYield,
          'notes': notes,
        },
      );
    }

    final batchNumber = await _generateBatchNumber(branchId);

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
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'production.complete',
        createdBy: completedBy,
        description: 'Complete production batch $batchId',
        idempotencyKey:
            'production_complete_${batchId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'batchId': batchId,
          'completedBy': completedBy,
          'actualInputs': actualInputs,
          'actualOutputs': actualOutputs,
          'actualYield': actualYield,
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

      // ── DEDUCT raw materials (inputs) with HACCP Expiry & Cost Aggregation ──
      double totalBatchInputCost = 0.0;
      DateTime? earliestInputExpiry;

      for (final input in actualInputs) {
        final ingId = (input['ingredientId'] ?? '').toString();
        if (ingId.isEmpty) continue;
        final qty = (input['actualQuantity'] as num?)?.toDouble() ?? 0;
        if (qty <= 0) continue;

        final ingSnap = ingredientSnaps[ingId];
        if (ingSnap == null || !ingSnap.exists) continue;

        final ingData = ingSnap.data()!;
        final branchStocks =
            ingData['branchStocks'] as Map<String, dynamic>? ?? {};
        final currentStock = (branchStocks[branchId] as num?)?.toDouble() ?? 0;
        final unitCost = (ingData['costPerUnit'] as num?)?.toDouble() ??
            (input['costPerUnit'] as num?)?.toDouble() ??
            0.0;

        double effectiveDeduction = qty;
        var batchAllocations = <Map<String, dynamic>>[];
        final updateData = <String, dynamic>{
          'updatedAt': FieldValue.serverTimestamp(),
        };

        if (ingData['isPerishable'] == true) {
          final batches = PerishableBatchUtils.batchesForBranch(ingData, branchId);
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
          updateData['branchExpiryBatches.$branchId'] = mutation.batches;
          batchAllocations = mutation.allocations;

          // Track earliest expiry date among all consumed batches (HACCP food safety rule)
          for (final alloc in mutation.allocations) {
            final exp = SafeFirestoreValue.timestamp(alloc['expiryDate']);
            if (exp != null) {
              if (earliestInputExpiry == null || exp.isBefore(earliestInputExpiry!)) {
                earliestInputExpiry = exp;
              }
            }
          }
        }

        totalBatchInputCost += (effectiveDeduction * unitCost);

        final newStock = max(0.0, currentStock - effectiveDeduction);
        updateData['branchStocks.$branchId'] = newStock;
        transaction.update(_ingredientsCol.doc(ingId), updateData);

        // Log movement
        final movRef = _movementsCol.doc();
        transaction.set(movRef, {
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

      // ── CREDIT finished goods: Absorb yield shrinkage & calculate true cost ──
      double totalActualOutputWeight = 0.0;
      for (final o in actualOutputs) {
        totalActualOutputWeight += (o['actualQuantity'] as num?)?.toDouble() ?? 0.0;
      }

      double resolvedOutputUnitCost = 0.0;

      for (final output in actualOutputs) {
        final itemType = (output['itemType'] ?? 'ingredient').toString();
        final itemId = (output['itemId'] ?? '').toString().trim();
        if (itemId.isEmpty) continue;
        final qty = (output['actualQuantity'] as num?)?.toDouble() ?? 0;
        if (qty <= 0) continue;

        // TRUE COST PER UNIT: Distribute total consumed input cost over actual usable output quantity
        // e.g., 50kg chicken (QAR 1000) butchered into 42kg skewers -> QAR 1000 / 42 = QAR 23.81/kg
        final double trueOutputUnitCost = totalActualOutputWeight > 0 && totalBatchInputCost > 0
            ? double.parse((totalBatchInputCost / totalActualOutputWeight).toStringAsFixed(4))
            : ((output['valuePerUnit'] as num?)?.toDouble() ?? 0.0);
        resolvedOutputUnitCost = trueOutputUnitCost;

        if (itemType == 'ingredient') {
          final ingSnap = ingredientSnaps[itemId];
          if (ingSnap == null || !ingSnap.exists) continue;

          final ingData = ingSnap.data()!;
          final branchStocks =
              ingData['branchStocks'] as Map<String, dynamic>? ?? {};
          final currentStock =
              (branchStocks[branchId] as num?)?.toDouble() ?? 0;
          final newStock = currentStock + qty;

          final updateData = <String, dynamic>{
            'branchStocks.$branchId': newStock,
            if (trueOutputUnitCost > 0) 'costPerUnit': trueOutputUnitCost,
            'updatedAt': FieldValue.serverTimestamp(),
          };
          if (trueOutputUnitCost > 0) {
            costChangedItemIds.add(itemId);
          }

          var batchAllocations = <Map<String, dynamic>>[];
          if (ingData['isPerishable'] == true) {
            final shelfLife =
                (ingData['shelfLifeDays'] as num?)?.toInt() ?? 3;
            final theoreticalExpiry = DateTime.now().add(Duration(days: shelfLife));

            // HACCP Rule: Finished batch expiry CANNOT exceed earliest input ingredient expiry
            final DateTime resolvedExpiry = earliestInputExpiry != null &&
                    earliestInputExpiry!.isBefore(theoreticalExpiry)
                ? earliestInputExpiry!
                : theoreticalExpiry;

            final mutation = PerishableBatchUtils.addBatch(
              PerishableBatchUtils.batchesForBranch(ingData, branchId),
              quantity: qty,
              branchId: branchId,
              unit: (ingData['unit'] ?? '').toString(),
              costPerUnit: trueOutputUnitCost > 0
                  ? trueOutputUnitCost
                  : ((ingData['costPerUnit'] as num?)?.toDouble() ?? 0.0),
              receivedAt: TimeUtils.nowQatar(),
              sourceType: 'production_output',
              sourceId: batchId,
              expiryDate: resolvedExpiry,
              shelfLifeDaysSnapshot: shelfLife,
            );
            updateData['branchExpiryBatches.$branchId'] = mutation.batches;
            batchAllocations = mutation.allocations;
          }

          transaction.update(_ingredientsCol.doc(itemId), updateData);

          // Log movement
          final movRef = _movementsCol.doc();
          transaction.set(movRef, {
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
          final menuData = menuSnap?.data() ?? {};
          final currentStock =
              DishStockService.getSellableStockFromData(menuData, branchId);
          final newStock = currentStock + qty;

          transaction.update(_menuItemsCol.doc(itemId), {
            'branchPortionStocks.$branchId.${DishStockService.purposePosOrOnline}':
                FieldValue.increment(qty),
            if (trueOutputUnitCost > 0) 'dishCost': trueOutputUnitCost,
            'updatedAt': FieldValue.serverTimestamp(),
          });

          final movRef = _movementsCol.doc();
          transaction.set(movRef, {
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
    final snap = await batchRef.get();
    if (!snap.exists) throw Exception('Batch not found');

    final status = snap.data()?['status'] as String? ?? '';
    if (status == AppConstants.productionStatusCompleted) {
      throw Exception('Cannot cancel a completed batch');
    }

    await batchRef.update({
      'status': AppConstants.productionStatusCancelled,
      'cancelledBy': cancelledBy,
      'cancelledAt': FieldValue.serverTimestamp(),
      'cancelReason': reason ?? 'Cancelled',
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

    return q.snapshots().map((snap) {
      final list = snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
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

    return q.snapshots().map((snap) {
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

  Future<String> _generateBatchNumber(String branchId) async {
    final now = DateTime.now();
    final prefix = 'PB-${now.year}-${now.month.toString().padLeft(2, '0')}';
    final snap =
        await _batchesCol.where('branchIds', arrayContains: branchId).get();
    return '$prefix-${(snap.docs.length + 1).toString().padLeft(3, '0')}';
  }
}
