import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../utils/perishable_batch_utils.dart';
import 'offline_inventory_queue.dart';
import 'inventory_branch_query_helper.dart';

class WasteService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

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
    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: _wasteCol,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
    ).map((docs) {
      final rows = docs
          .map((d) => {
                'id': d.id,
                ...d.data(),
              })
          .toList();
      rows.sort((a, b) {
        final da = (a['wasteDate'] as Timestamp?)?.toDate() ?? DateTime(0);
        final db = (b['wasteDate'] as Timestamp?)?.toDate() ?? DateTime(0);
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
    if (branchIds.isEmpty && !isSuperAdmin) return [];
    final q = _wasteCol
        .where('wasteDate', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('wasteDate', isLessThanOrEqualTo: Timestamp.fromDate(end));
    final docs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
    );
    final rows = docs.map((d) => {'id': d.id, ...d.data()}).toList();
    rows.sort((a, b) {
      final da = (a['wasteDate'] as Timestamp?)?.toDate() ?? DateTime(0);
      final db = (b['wasteDate'] as Timestamp?)?.toDate() ?? DateTime(0);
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
  }) async {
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
        },
      );
    }
    final doc = _wasteCol.doc();
    final now = Timestamp.fromDate(DateTime.now());

    await _db.runTransaction((tx) async {
      double actualDeducted = 0.0;
      bool inventoryDeducted = false;
      String? warningMessage;
      var batchAllocations = <Map<String, dynamic>>[];

      if (itemType == 'ingredient') {
        final ingRef = _ingredientsCol.doc(itemId);
        final ingSnap = await tx.get(ingRef);

        if (ingSnap.exists) {
          final ingData = ingSnap.data()!;
          final branchStocks =
              ingData['branchStocks'] as Map<String, dynamic>? ?? {};
          final currentStock =
              (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;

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

          inventoryDeducted = true;
        }
      }

      // Create Waste Entry atomically
      tx.set(doc, {
        'branchIds': scopedBranchIds,
        'itemType': itemType,
        'itemId': itemId,
        'itemName': itemName,
        'unit': unit,
        'quantity': quantity,
        'actualDeducted': actualDeducted,
        if (batchAllocations.isNotEmpty) 'batchAllocations': batchAllocations,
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
        'operationId': doc.id,
        'sourceType': 'waste_entry',
        'sourceScreen': 'inventory_waste',
      });
    });

    return doc.id;
  }

  Future<void> deleteWasteEntry(String wasteEntryId) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'waste.delete',
        description: 'Delete waste entry $wasteEntryId',
        idempotencyKey: 'waste_delete_$wasteEntryId',
        payload: {'wasteEntryId': wasteEntryId},
      );
      return;
    }
    await _db.runTransaction((tx) async {
      final ref = _wasteCol.doc(wasteEntryId);
      final snap = await tx.get(ref);
      if (!snap.exists) return;
      final data = snap.data()!;
      final itemType = (data['itemType'] ?? '').toString();
      final deducted = data['inventoryDeducted'] == true;
      final itemId = (data['itemId'] ?? '').toString();
      final branchIdsRaw = data['branchIds'];
      final branchId = branchIdsRaw is List
          ? (branchIdsRaw.isNotEmpty ? branchIdsRaw.first.toString() : '')
          : '';
      final qty = _safeDouble(data['actualDeducted'] ?? data['quantity']);

      tx.delete(ref);

      if (itemType == 'ingredient' &&
          deducted &&
          itemId.isNotEmpty &&
          qty > 0) {
        final ingRef = _ingredientsCol.doc(itemId);
        final ingSnap = await tx.get(ingRef);
        if (ingSnap.exists) {
          final ing = ingSnap.data()!;
          final branchStocks =
              ing['branchStocks'] as Map<String, dynamic>? ?? {};
          if (branchId.isEmpty) return;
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
          tx.update(ingRef, updateData);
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
            'recordedBy': 'system',
            'createdAt': Timestamp.fromDate(DateTime.now()),
          });
        }
      }
    });
  }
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
