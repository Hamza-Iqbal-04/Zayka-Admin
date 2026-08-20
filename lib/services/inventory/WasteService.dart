import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
import '../ingredients/IngredientService.dart';
import '../core/branch_query_snapshot_helper.dart';
import '../../Screens/core/ConnectionUtils.dart';
import 'offline_inventory_queue.dart';
import '../../utils/perishable_batch_utils.dart';
import '../../Widgets/TimeUtils.dart';


class WasteService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final IngredientService _ingredientService = IngredientService();

  CollectionReference<Map<String, dynamic>> get _wasteCol =>
      _db.collection(AppConstants.collectionWasteEntries);

  CollectionReference<Map<String, dynamic>> get _menuItemsCol =>
      _db.collection(AppConstants.collectionMenuItems);

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _db.collection(AppConstants.collectionIngredients);

  Stream<List<Map<String, dynamic>>> streamWasteEntries(
    List<String> branchIds, {
    int limit = 300,
    bool isSuperAdmin = false,
  }) {
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();
    final q = _wasteCol
        .orderBy('wasteDate', descending: true)
        .limit(limit);

    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Waste entries',
    ).map(
          (snap) => snap.docs
              .map((d) => {
                    'id': d.id,
                    ...d.data(),
                  })
              .toList(),
        );
  }

  Future<List<Map<String, dynamic>>> getWasteEntriesByRange(
    List<String> branchIds, {
    required DateTime start,
    required DateTime end,
    bool isSuperAdmin = false,
  }) async {
    if (branchIds.isEmpty && !isSuperAdmin) return [];
    final q = _wasteCol
        .where('wasteDate', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('wasteDate', isLessThanOrEqualTo: Timestamp.fromDate(end))
        .orderBy('wasteDate', descending: true);
    final docs = await BranchQuerySnapshotHelper.getByBranches(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Waste range',
    );
    return docs.map((d) => {'id': d.id, ...d.data()}).toList();
  }

  Stream<List<Map<String, dynamic>>> streamIngredients(List<String> branchIds, {bool isSuperAdmin = false}) {
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();
    final q =
        _ingredientsCol.where('isActive', isEqualTo: true);

    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: q.orderBy('name'),
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Waste ingredients',
    ).map(
          (snap) => snap.docs
              .map((d) => {
                    'id': d.id,
                    ...d.data(),
                  })
              .toList(),
        );
  }

  Stream<List<Map<String, dynamic>>> streamMenuItems(List<String> branchIds, {bool isSuperAdmin = false}) {
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();
    final q = _menuItemsCol;

    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: q.orderBy('name'),
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Waste menu items',
    ).map(
          (snap) => snap.docs
              .map((d) => {
                    'id': d.id,
                    ...d.data(),
                  })
              .toList(),
        );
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
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'waste.add',
        branchIds: branchIds,
        createdBy: recordedBy,
        description: 'Log waste for $itemName',
        idempotencyKey: 'waste_add_${itemId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'branchIds': branchIds,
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
        },
      );
      return 'queued_offline';
    }

    final doc = _wasteCol.doc();
    final now = Timestamp.fromDate(DateTime.now());

    await _db.runTransaction((tx) async {
      double actualDeducted = 0.0;
      bool inventoryDeducted = false;
      String? warningMessage;

      if (itemType == 'ingredient') {
        final ingRef = _ingredientsCol.doc(itemId);
        final ingSnap = await tx.get(ingRef);
        
        if (ingSnap.exists) {
          final ingData = ingSnap.data()!;
          final targetBranch = branchIds.isNotEmpty ? branchIds.first : 'default';
          final branchStocks = ingData['branchStocks'] as Map<String, dynamic>? ?? {};
          final currentStock = (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;
          
          final desiredStock = currentStock - quantity;
          
          // Clamp to 0.0
          double newStock = desiredStock < 0 ? 0.0 : desiredStock;
          actualDeducted = currentStock - newStock;

          if (desiredStock < 0) {
             warningMessage = 'Deduction clamped: requested $quantity but only $currentStock available';
          }

          final updates = <String, dynamic>{
            'branchStocks.$targetBranch': newStock,
            'updatedAt': now,
          };
          var batchAllocations = <Map<String, dynamic>>[];

          final isPerishable = ingData['isPerishable'] == true;
          if (isPerishable) {
            final existingBatches = PerishableBatchUtils.batchesForBranch(ingData, targetBranch);
            final batchMutation = PerishableBatchUtils.consumeFifo(
              existingBatches,
              quantity: actualDeducted,
              includeExpired: true,
              includeUnknown: true,
            );
            updates['branchExpiryBatches.$targetBranch'] = batchMutation.batches;
            batchAllocations = batchMutation.allocations;
          }

          tx.update(ingRef, updates);

          // Stock Movement Log
          final movRef = _db.collection(AppConstants.collectionStockMovements).doc();
          tx.set(movRef, {
            'branchIds': branchIds,
            'ingredientId': itemId,
            'ingredientName': itemName,
            'movementType': 'waste',
            'quantity': -actualDeducted,
            'balanceBefore': currentStock,
            'balanceAfter': newStock,
            'referenceId': doc.id,
            'reason': 'Waste entry: $reason',
            if (warningMessage != null) 'warning': warningMessage,
            if (batchAllocations.isNotEmpty) 'batchAllocations': batchAllocations,
            'recordedBy': recordedBy,
            'createdAt': now,
          });
          
          inventoryDeducted = true;
        }
      }

      // Create Waste Entry atomically
      tx.set(doc, {
        'branchIds': branchIds,
        'itemType': itemType,
        'itemId': itemId,
        'itemName': itemName,
        'unit': unit,
        'quantity': quantity,
        'actualDeducted': actualDeducted,
        'reason': reason,
        'reasonNote': reasonNote,
        'estimatedLoss': estimatedLoss,
        'wasteDate': Timestamp.fromDate(wasteDate),
        'recordedBy': recordedBy,
        'notes': notes,
        if (warningMessage != null) 'warning': warningMessage,
        'photoUrls': photoUrls,
        'createdAt': now,
        'updatedAt': now,
        'inventoryDeducted': inventoryDeducted,
      });
    });

    return doc.id;
  }

  Future<void> deleteWasteEntry(
    String wasteEntryId, {
    String? deletedBy,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'waste.delete',
        createdBy: deletedBy ?? 'system',
        description: 'Delete waste entry',
        idempotencyKey: 'waste_del_${wasteEntryId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'wasteEntryId': wasteEntryId,
          'deletedBy': deletedBy,
        },
      );
      return;
    }

    await _db.runTransaction((tx) async {
      // 1. ALL READS FIRST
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
      final qty = (data['quantity'] as num?)?.toDouble() ?? 0.0;

      DocumentSnapshot<Map<String, dynamic>>? ingSnap;
      DocumentReference<Map<String, dynamic>>? ingRef;
      if (itemType == 'ingredient' &&
          deducted &&
          itemId.isNotEmpty &&
          qty > 0) {
        ingRef = _ingredientsCol.doc(itemId);
        ingSnap = await tx.get(ingRef);
      }

      // 2. ALL WRITES SECOND
      tx.delete(ref);

      if (ingRef != null && ingSnap != null && ingSnap.exists) {
        final ing = ingSnap.data()!;
        final branchStocks =
            ing['branchStocks'] as Map<String, dynamic>? ?? {};
        final targetBranch = branchId.isNotEmpty ? branchId : 'default';
        final before =
            (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;
        final after = before + qty;
        final updates = <String, dynamic>{
          'branchStocks.$targetBranch': after,
          'updatedAt': Timestamp.fromDate(DateTime.now()),
        };
        var batchAllocations = <Map<String, dynamic>>[];

        final isPerishable = ing['isPerishable'] == true;
        if (isPerishable) {
          final existingBatches =
              PerishableBatchUtils.batchesForBranch(ing, targetBranch);
          final batchMutation = PerishableBatchUtils.addBatch(
            existingBatches,
            quantity: qty,
            branchId: targetBranch,
            unit: (ing['unit'] ?? '').toString(),
            costPerUnit: (ing['costPerUnit'] as num?)?.toDouble() ?? 0.0,
            receivedAt: TimeUtils.nowQatar(),
            sourceType: 'waste_deletion',
            sourceId: wasteEntryId,
          );
          updates['branchExpiryBatches.$targetBranch'] =
              batchMutation.batches;
          batchAllocations = batchMutation.allocations;
        }

        tx.update(ingRef, updates);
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
          'recordedBy': deletedBy ?? 'system',
          'createdAt': Timestamp.fromDate(DateTime.now()),
        });
      }
    });
  }
}
