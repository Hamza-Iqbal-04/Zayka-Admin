import 'package:cloud_firestore/cloud_firestore.dart';
import '../../Models/inventory/supplier.dart';
import '../../Models/inventory/purchase_order.dart';
import '../../constants.dart';
import '../core/branch_query_snapshot_helper.dart';
import '../../utils/unit_utils.dart';

class PurchaseOrderService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _poCol =>
      _db.collection(AppConstants.collectionPurchaseOrders);

  CollectionReference<Map<String, dynamic>> get _suppliersCol =>
      _db.collection(AppConstants.collectionSuppliers);

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _db.collection(AppConstants.collectionIngredients);

  CollectionReference<Map<String, dynamic>> get _movementsCol =>
      _db.collection(AppConstants.collectionStockMovements);

  Stream<List<Supplier>> streamSuppliers(
    List<String> branchIds, {
    bool? isActive,
  }) {
    Query<Map<String, dynamic>> q = _suppliersCol;
    if (isActive != null) {
      q = q.where('isActive', isEqualTo: isActive);
    }
    return q.snapshots().map(
      (snap) {
        final suppliers = snap.docs
            .map((d) => Supplier.fromMap(d.id, d.data()))
            .toList();
        
        // Client-side sorting to avoid composite index requirement
        suppliers.sort((a, b) => a.companyName.toLowerCase().compareTo(b.companyName.toLowerCase()));
        
        return suppliers;
      },
    );
  }

  Future<void> saveSupplier(Supplier supplier) async {
    final doc = supplier.id.isEmpty
        ? _suppliersCol.doc()
        : _suppliersCol.doc(supplier.id);
    
    final payload = supplier.toMap();
    
    if (supplier.id.isEmpty) {
      await doc.set(payload);
    } else {
      await doc.update(payload);
    }
  }

  Stream<List<PurchaseOrder>> streamPurchaseOrders(
    List<String> branchIds, {
    String status = 'all',
    String? supplierId,
  }) {
    if (branchIds.isEmpty) return Stream.value([]);
    Query<Map<String, dynamic>> q = _poCol;
    if (status != 'all') {
      q = q.where('status', isEqualTo: status);
    }
    if (supplierId != null && supplierId.isNotEmpty) {
      q = q.where('supplierId', isEqualTo: supplierId);
    }

    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: q,
      branchIds: branchIds,
      operation: 'Purchase orders',
    ).map(
      (snap) {
        final orders = snap.docs
            .map((d) => PurchaseOrder.fromMap(d.id, d.data()))
            .toList();
        
        // Client-side sorting to avoid composite index requirement
        orders.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        
        return orders;
      },
    );
  }

  Future<List<PurchaseOrder>> getPurchaseOrdersByRange(
    List<String> branchIds, {
    required DateTime start,
    required DateTime end,
    List<String>? statuses,
  }) async {
    if (branchIds.isEmpty) return [];
    Query<Map<String, dynamic>> q = _poCol
        .where('orderDate', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('orderDate', isLessThanOrEqualTo: Timestamp.fromDate(end));
    if (statuses != null && statuses.isNotEmpty) {
      q = q.where('status', whereIn: statuses.take(10).toList());
    }
    final docs = await BranchQuerySnapshotHelper.getByBranches(
      baseQuery: q,
      branchIds: branchIds,
      operation: 'Purchase orders range',
    );
    final orders = docs.map((d) => PurchaseOrder.fromMap(d.id, d.data())).toList();
    
    // Client-side sorting
    orders.sort((a, b) => b.orderDate.compareTo(a.orderDate));
    
    return orders;
  }

  Future<String> generatePoNumber(List<String> branchIds) async {
    final now = DateTime.now();
    final yyyyMm = '${now.year}${now.month.toString().padLeft(2, '0')}';
    final prefix = 'PO-$yyyyMm-';

    final query = _poCol
        .orderBy('createdAt', descending: true)
        .limit(50);
    final latestDocs = branchIds.isEmpty
        ? (await query.get()).docs
        : await BranchQuerySnapshotHelper.getByBranches(
            baseQuery: query,
            branchIds: branchIds,
            operation: 'Purchase order number',
          );

    int maxN = 0;
    for (final d in latestDocs) {
      final po = (d.data()['poNumber'] ?? '').toString();
      if (po.startsWith(prefix)) {
        final n = int.tryParse(po.substring(prefix.length)) ?? 0;
        if (n > maxN) maxN = n;
      }
    }
    return '$prefix${(maxN + 1).toString().padLeft(3, '0')}';
  }

  Future<String> createPurchaseOrder({
    required List<String> branchIds,
    required Map<String, dynamic> data,
    required String? userId,
    required String? userName,
  }) async {
    final doc = _poCol.doc();
    final now = Timestamp.fromDate(DateTime.now());
    await doc.set({
      ...data,
      'branchIds': branchIds,
      'createdAt': now,
      'updatedAt': now,
      'createdById': userId,
      'createdBy': userName,
      'history': FieldValue.arrayUnion([
        {
          'action': 'created',
          'userId': userId,
          'userName': userName,
          'timestamp': now,
        }
      ]),
    });
    return doc.id;
  }

  Future<void> updatePurchaseOrder({
    required String id,
    required Map<String, dynamic> updates,
    required String? userId,
    required String? userName,
  }) async {
    final now = Timestamp.fromDate(DateTime.now());
    await _poCol.doc(id).update({
      ...updates,
      'updatedAt': now,
      'updatedById': userId,
      'updatedBy': userName,
      'history': FieldValue.arrayUnion([
        {
          'action': 'updated',
          'userId': userId,
          'userName': userName,
          'timestamp': now,
          'changes': updates.keys.toList(),
        }
      ]),
    });
  }

  Future<void> deletePurchaseOrder({
    required String id,
    required String? userId,
    required String? userName,
  }) async {
    final now = Timestamp.fromDate(DateTime.now());
    // Log the deletion in history before deleting the document
    // Note: Since we are about to hard-delete, this record will be lost unless we moved it to a separate log.
    // However, to satisfy "id should be saved in logs", I will implement a soft-delete or a separate audit log.
    // In this codebase, let's use a separate 'audit_logs' collection if it exists, or just do a soft-delete status update.
    
    // Changing to soft-delete to preserve history as requested
    await _poCol.doc(id).update({
      'status': 'deleted',
      'updatedAt': now,
      'history': FieldValue.arrayUnion([
        {
          'action': 'deleted',
          'userId': userId,
          'userName': userName,
          'timestamp': now,
        }
      ]),
    });
  }

  Future<void> duplicateAsDraft(
    String poId, {
    required String? userId,
    required String? userName,
  }) async {
    final snap = await _poCol.doc(poId).get();
    if (!snap.exists) throw Exception('Purchase order not found');
    final data = Map<String, dynamic>.from(snap.data()!);
    final newNumber =
        await generatePoNumber(List<String>.from(data['branchIds'] ?? []));
    
    // Remove metadata that should not be duplicated
    data.remove('id');
    data.remove('createdAt');
    data.remove('updatedAt');
    data.remove('history');
    data.remove('receivedDate');
    data.remove('lineItems'); // Optional: should we clear received quantities? Yes.
    
    final lineItems = List<Map<String, dynamic>>.from(snap.data()!['lineItems'] ?? []);
    final resetItems = lineItems.map((item) {
      final newItem = Map<String, dynamic>.from(item);
      newItem['receivedQty'] = 0.0;
      return newItem;
    }).toList();

    await createPurchaseOrder(
      branchIds: List<String>.from(data['branchIds'] ?? []),
      data: {
        ...data,
        'poNumber': newNumber,
        'status': 'draft',
        'lineItems': resetItems,
      },
      userId: userId,
      userName: userName,
    );
  }

  Future<void> receivePurchaseOrder({
    required String poId,
    required String? userId,
    required String? userName,
    required DateTime receivedDate,
    required List<Map<String, dynamic>> receivedItems,
    required bool fullReceipt,
    String? notes,
  }) async {
    await _db.runTransaction((tx) async {
      final recordedBy = userName ?? userId ?? 'system';
      final poRef = _poCol.doc(poId);
      final poSnap = await tx.get(poRef);
      if (!poSnap.exists) throw Exception('Purchase order not found');
      final po = poSnap.data()!;
      final branchIds = List<String>.from(po['branchIds'] ?? []);

      for (final row in receivedItems) {
        final ingredientId = (row['ingredientId'] ?? '').toString();
        if (ingredientId.isEmpty) continue;
        final receivedQty = (row['receivedQty'] as num?)?.toDouble() ?? 0.0;
        final unitCost = (row['unitCost'] as num?)?.toDouble() ?? 0.0;
        if (receivedQty <= 0) continue;

        final ingRef = _ingredientsCol.doc(ingredientId);
        final ingSnap = await tx.get(ingRef);
        if (!ingSnap.exists) continue;
        final ing = ingSnap.data()!;
        final targetBranch = branchIds.isNotEmpty ? branchIds.first : 'default';
        final branchStocks = ing['branchStocks'] as Map<String, dynamic>? ?? {};
        final current = (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;
        final newStock = current + receivedQty;
        final shelfLifeDays = (ing['shelfLifeDays'] as num?)?.toInt();
        final expiry = shelfLifeDays != null
            ? Timestamp.fromDate(
                receivedDate.add(Duration(days: shelfLifeDays)))
            : ing['expiryDate'];

        final updates = <String, dynamic>{
          'branchStocks.$targetBranch': newStock,
          'costPerUnit': unitCost > 0 ? unitCost : (ing['costPerUnit'] ?? 0),
          'updatedAt': Timestamp.fromDate(DateTime.now()),
        };

        if (ing['isPerishable'] == true) {
          final branchBatchesMap = ing['branchExpiryBatches'] as Map<String, dynamic>? ?? {};
          List<dynamic> targetBatchesRaw = branchBatchesMap[targetBranch] as List<dynamic>? ?? [];
          List<Map<String, dynamic>> targetBatches = targetBatchesRaw.map((e) => Map<String, dynamic>.from(e as Map)).toList();

          targetBatches.add({
            'quantity': receivedQty,
            'expiryDate': expiry,
            'poId': poId,
          });
          updates['branchExpiryBatches.$targetBranch'] = targetBatches;
        } else {
          updates['expiryDate'] = expiry;
        }

        tx.update(ingRef, updates);

        final movRef = _movementsCol.doc();
        tx.set(movRef, {
          'branchIds': branchIds,
          'ingredientId': ingredientId,
          'ingredientName': (row['ingredientName'] ?? '').toString(),
          'movementType': 'receiving',
          'quantity': receivedQty,
          'balanceBefore': current,
          'balanceAfter': newStock,
          'referenceId': poId,
          'reason': 'PO receiving',
          'recordedBy': recordedBy,
          'createdAt': Timestamp.fromDate(DateTime.now()),
        });
      }

      tx.update(poRef, {
        'status': fullReceipt ? 'received' : 'partial',
        'lineItems': receivedItems,
        'receivedDate': Timestamp.fromDate(receivedDate),
        'notes': notes,
        'updatedAt': Timestamp.fromDate(DateTime.now()),
        'history': FieldValue.arrayUnion([
          {
            'action': fullReceipt ? 'received' : 'partially_received',
            'userId': userId,
            'userName': userName,
            'timestamp': Timestamp.fromDate(DateTime.now()),
            'notes': notes,
          }
        ]),
      });
    });
  }

  Future<void> directReceive({
    required List<String> branchIds,
    required String recordedBy,
    required List<Map<String, dynamic>> rows,
  }) async {
    await _db.runTransaction((tx) async {
      for (final row in rows) {
        final ingredientId = (row['ingredientId'] ?? '').toString();
        if (ingredientId.isEmpty) continue;
        final qty = (row['receivedQty'] as num?)?.toDouble() ?? 0.0;
        final unitCost = (row['unitCost'] as num?)?.toDouble() ?? 0.0;
        if (qty <= 0) continue;

        final ingRef = _ingredientsCol.doc(ingredientId);
        final ingSnap = await tx.get(ingRef);
        if (!ingSnap.exists) continue;
        final ing = ingSnap.data()!;
        final targetBranch = branchIds.isNotEmpty ? branchIds.first : 'default';
        final stockUnit = UnitUtils.normalize(ing['unit']?.toString());
        final purchaseUnit =
            UnitUtils.normalize((row['unit'] ?? stockUnit).toString());
        final conversion = UnitUtils.conversionFactorToStockUnit(
          purchaseUnit: purchaseUnit,
          stockUnit: stockUnit,
        ) ?? 1.0;
        final stockQty = qty * conversion;
        final stockUnitCost = conversion > 0 ? (unitCost / conversion) : unitCost;
        final branchStocks = ing['branchStocks'] as Map<String, dynamic>? ?? {};
        final current = (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;
        final newStock = current + stockQty;
        final shelfLifeDays = (ing['shelfLifeDays'] as num?)?.toInt();
        final expiry = shelfLifeDays != null
            ? Timestamp.fromDate(
                DateTime.now().add(Duration(days: shelfLifeDays)))
            : ing['expiryDate'];

        final updates = <String, dynamic>{
          'branchStocks.$targetBranch': newStock,
          'costPerUnit': stockUnitCost > 0 ? stockUnitCost : (ing['costPerUnit'] ?? 0),
          'updatedAt': Timestamp.fromDate(DateTime.now()),
        };

        if (ing['isPerishable'] == true) {
          final branchBatchesMap = ing['branchExpiryBatches'] as Map<String, dynamic>? ?? {};
          List<dynamic> targetBatchesRaw = branchBatchesMap[targetBranch] as List<dynamic>? ?? [];
          List<Map<String, dynamic>> targetBatches = targetBatchesRaw.map((e) => Map<String, dynamic>.from(e as Map)).toList();

          targetBatches.add({
            'quantity': stockQty,
            'costPerUnit': stockUnitCost,
            'unit': stockUnit,
            'expiryDate': expiry,
            'poId': 'direct_receive',
          });
          updates['branchExpiryBatches.$targetBranch'] = targetBatches;
        } else {
          updates['expiryDate'] = expiry;
        }

        tx.update(ingRef, updates);

        final movRef = _movementsCol.doc();
        tx.set(movRef, {
          'branchIds': branchIds,
          'ingredientId': ingredientId,
          'ingredientName': (row['ingredientName'] ?? '').toString(),
          'movementType': 'receiving',
          'quantity': qty,
          'balanceBefore': current,
          'balanceAfter': newStock,
          'reason': 'Direct receiving',
          'recordedBy': recordedBy,
          'createdAt': Timestamp.fromDate(DateTime.now()),
        });
      }
    });
  }
}
