import 'package:cloud_firestore/cloud_firestore.dart';
import '../../Models/inventory/supplier.dart';
import '../../Models/inventory/purchase_order.dart';
import '../../constants.dart';
import '../../Screens/core/ConnectionUtils.dart';
import 'offline_inventory_queue.dart';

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
    return q.limit(200).snapshots().map(
      (snap) {
        final suppliers =
            snap.docs.map((d) => Supplier.fromMap(d.id, d.data())).toList();

        // Client-side sorting to avoid composite index requirement
        suppliers.sort((a, b) =>
            a.companyName.toLowerCase().compareTo(b.companyName.toLowerCase()));

        return suppliers;
      },
    );
  }

  Future<void> saveSupplier(Supplier supplier) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'supplier.save',
        branchIds: supplier.branchIds,
        description: 'Save supplier ${supplier.companyName}',
        idempotencyKey:
            'supplier_save_${supplier.id}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'id': supplier.id,
          'data': _supplierPayload(supplier),
        },
      );
      return;
    }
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
    bool includeRequests = false,
  }) {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) return Stream.value([]);
    Query<Map<String, dynamic>> q = _poCol;
    if (normalizedBranchIds.length == 1) {
      q = q.where('branchIds', arrayContains: normalizedBranchIds.first);
    } else if (normalizedBranchIds.length <= 10) {
      q = q.where('branchIds', arrayContainsAny: normalizedBranchIds);
    }
    if (status != 'all') {
      q = q.where('status', isEqualTo: status);
    }
    if (supplierId != null && supplierId.isNotEmpty) {
      q = q.where('supplierId', isEqualTo: supplierId);
    }

    return q.limit(200).snapshots().map(
      (snap) {
        final orders = snap.docs
            .map((d) => PurchaseOrder.fromMap(d.id, d.data()))
            .where(
                (order) => _branchMatches(order.branchIds, normalizedBranchIds))
            .where((order) => order.status != 'deleted')
            .where((order) => includeRequests || !order.isRequest)
            .toList();

        // Client-side sorting to avoid composite index requirement
        orders.sort((a, b) => b.createdAt.compareTo(a.createdAt));

        return orders;
      },
    );
  }

  Stream<List<PurchaseOrder>> streamPurchaseRequests(
    List<String> branchIds, {
    String status = 'request_pending',
  }) {
    return streamPurchaseOrders(
      branchIds,
      includeRequests: true,
    ).map((orders) => orders
        .where((order) =>
            order.isRequest && (status == 'all' || order.status == status))
        .toList());
  }

  Future<List<PurchaseOrder>> getPurchaseOrdersByRange(
    List<String> branchIds, {
    required DateTime start,
    required DateTime end,
    List<String>? statuses,
  }) async {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) return [];
    Query<Map<String, dynamic>> q = _poCol;
    if (normalizedBranchIds.length == 1) {
      q = q.where('branchIds', arrayContains: normalizedBranchIds.first);
    } else if (normalizedBranchIds.length <= 10) {
      q = q.where('branchIds', arrayContainsAny: normalizedBranchIds);
    }
    q = q
        .where('orderDate', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('orderDate', isLessThanOrEqualTo: Timestamp.fromDate(end));
    if (statuses != null && statuses.isNotEmpty) {
      q = q.where('status', whereIn: statuses.take(10).toList());
    }
    final snap = await q.get();
    final orders = snap.docs
        .map((d) => PurchaseOrder.fromMap(d.id, d.data()))
        .where((order) => _branchMatches(order.branchIds, normalizedBranchIds))
        .where((order) => !order.isRequest && order.status != 'deleted')
        .toList();

    // Client-side sorting
    orders.sort((a, b) => b.orderDate.compareTo(a.orderDate));

    return orders;
  }

  Future<String> generatePoNumber(List<String> branchIds) async {
    final now = DateTime.now();
    final yyyyMm = '${now.year}${now.month.toString().padLeft(2, '0')}';
    final prefix = 'PO-$yyyyMm-';

    Query<Map<String, dynamic>> query = _poCol;
    if (branchIds.isNotEmpty) {
      query = query.where('branchIds',
          arrayContainsAny: branchIds.take(10).toList());
    }

    final latest =
        await query.orderBy('createdAt', descending: true).limit(50).get();

    int maxN = 0;
    for (final d in latest.docs) {
      final po = (d.data()['poNumber'] ?? '').toString();
      if (po.startsWith(prefix)) {
        final n = int.tryParse(po.substring(prefix.length)) ?? 0;
        if (n > maxN) maxN = n;
      }
    }
    return '$prefix${(maxN + 1).toString().padLeft(3, '0')}';
  }

  Future<String> generateRequestNumber(List<String> branchIds) async {
    final now = DateTime.now();
    final yyyyMm = '${now.year}${now.month.toString().padLeft(2, '0')}';
    final prefix = 'PR-$yyyyMm-';

    Query<Map<String, dynamic>> query = _poCol;
    if (branchIds.isNotEmpty) {
      query = query.where('branchIds',
          arrayContainsAny: branchIds.take(10).toList());
    }

    final latest =
        await query.orderBy('createdAt', descending: true).limit(50).get();

    int maxN = 0;
    for (final d in latest.docs) {
      final requestNumber =
          (d.data()['requestNumber'] ?? d.data()['poNumber'] ?? '').toString();
      if (requestNumber.startsWith(prefix)) {
        final n = int.tryParse(requestNumber.substring(prefix.length)) ?? 0;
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
    if (!await ConnectionUtils.hasInternetConnection()) {
      return OfflineInventoryQueue.queueOperation(
        type: 'purchase_order.create',
        branchIds: branchIds,
        createdBy: userName ?? userId,
        description: 'Create purchase order',
        idempotencyKey:
            'po_create_${DateTime.now().millisecondsSinceEpoch}_${userId ?? ''}',
        payload: {
          'branchIds': branchIds,
          'data': data,
          'userId': userId,
          'userName': userName,
        },
      );
    }
    final doc = _poCol.doc();
    final now = Timestamp.fromDate(DateTime.now());
    final status = (data['status'] ?? '').toString();
    final isRequest = status.startsWith('request_');
    await doc.set({
      ...data,
      'branchIds': branchIds,
      'createdAt': now,
      'updatedAt': now,
      'createdById': userId,
      'createdBy': userName,
      'history': FieldValue.arrayUnion([
        {
          'action': isRequest ? 'request_created' : 'created',
          'userId': userId,
          'userName': userName,
          'timestamp': now,
        }
      ]),
    });
    final createdData = {
      ...data,
      'branchIds': branchIds,
      'createdAt': now,
      'updatedAt': now,
      'createdById': userId,
      'createdBy': userName,
    };
    if (_shouldSyncPayable(createdData)) {
      await _syncPurchaseOrderPayable(
        poId: doc.id,
        po: createdData,
        userId: userId,
        userName: userName,
      );
    }
    return doc.id;
  }

  Future<void> approvePurchaseRequest({
    required String id,
    required String? userId,
    required String? userName,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'purchase_request.approve',
        createdBy: userName ?? userId,
        description: 'Approve purchase request $id',
        idempotencyKey:
            'purchase_request_approve_${id}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'id': id,
          'userId': userId,
          'userName': userName,
        },
      );
      return;
    }

    final requestSnap = await _poCol.doc(id).get();
    if (!requestSnap.exists) throw Exception('Purchase request not found');
    final requestData = requestSnap.data()!;
    final branchIds = _normalizeBranchIds(
      (requestData['branchIds'] as List? ?? [])
          .map((branchId) => branchId.toString()),
    );
    final poNumber = await generatePoNumber(branchIds);
    final now = Timestamp.fromDate(DateTime.now());
    await _db.runTransaction((tx) async {
      final ref = _poCol.doc(id);
      final snap = await tx.get(ref);
      if (!snap.exists) throw Exception('Purchase request not found');
      final data = snap.data()!;
      final status = (data['status'] ?? '').toString();
      if (status != 'request_pending') {
        throw Exception('Only pending purchase requests can be approved.');
      }
      tx.update(ref, {
        'status': 'submitted',
        'requestStatus': 'approved',
        'isPurchaseRequest': false,
        'poNumber': poNumber,
        'approvedAt': now,
        'approvedById': userId,
        'approvedBy': userName,
        'updatedAt': now,
        'updatedById': userId,
        'updatedBy': userName,
        'history': FieldValue.arrayUnion([
          {
            'action': 'request_approved',
            'userId': userId,
            'userName': userName,
            'timestamp': now,
            'poNumber': poNumber,
          }
        ]),
      });
    });
    final approvedSnap = await _poCol.doc(id).get();
    if (approvedSnap.exists) {
      await _syncPurchaseOrderPayable(
        poId: id,
        po: approvedSnap.data()!,
        userId: userId,
        userName: userName,
      );
    }
  }

  Future<void> rejectPurchaseRequest({
    required String id,
    required String? userId,
    required String? userName,
    String reason = '',
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'purchase_request.reject',
        createdBy: userName ?? userId,
        description: 'Reject purchase request $id',
        idempotencyKey:
            'purchase_request_reject_${id}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'id': id,
          'userId': userId,
          'userName': userName,
          'reason': reason,
        },
      );
      return;
    }

    final now = Timestamp.fromDate(DateTime.now());
    await _poCol.doc(id).update({
      'status': 'request_rejected',
      'requestStatus': 'rejected',
      'isPurchaseRequest': true,
      'rejectedAt': now,
      'rejectedById': userId,
      'rejectedBy': userName,
      'rejectionReason': reason.trim(),
      'updatedAt': now,
      'updatedById': userId,
      'updatedBy': userName,
      'history': FieldValue.arrayUnion([
        {
          'action': 'request_rejected',
          'userId': userId,
          'userName': userName,
          'timestamp': now,
          'reason': reason.trim(),
        }
      ]),
    });
  }

  Future<void> updatePurchaseOrder({
    required String id,
    required Map<String, dynamic> updates,
    required String? userId,
    required String? userName,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'purchase_order.update',
        createdBy: userName ?? userId,
        description: 'Update purchase order $id',
        idempotencyKey:
            'po_update_${id}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'id': id,
          'updates': updates,
          'userId': userId,
          'userName': userName,
        },
      );
      return;
    }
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
    final updatedSnap = await _poCol.doc(id).get();
    if (updatedSnap.exists) {
      final data = updatedSnap.data()!;
      if (_shouldSyncPayable(data)) {
        await _syncPurchaseOrderPayable(
          poId: id,
          po: data,
          userId: userId,
          userName: userName,
        );
      } else {
        await _cancelPurchaseOrderPayable(
          poId: id,
          userId: userId,
          userName: userName,
        );
      }
    }
  }

  Future<void> deletePurchaseOrder({
    required String id,
    required String? userId,
    required String? userName,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'purchase_order.delete',
        createdBy: userName ?? userId,
        description: 'Delete purchase order $id',
        idempotencyKey: 'po_delete_$id',
        payload: {
          'id': id,
          'userId': userId,
          'userName': userName,
        },
      );
      return;
    }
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
    await _cancelPurchaseOrderPayable(
      poId: id,
      userId: userId,
      userName: userName,
    );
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
    data.remove(
        'lineItems'); // Optional: should we clear received quantities? Yes.

    final lineItems =
        List<Map<String, dynamic>>.from(snap.data()!['lineItems'] ?? []);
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
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'purchase_order.receive',
        createdBy: userName ?? userId,
        description: 'Receive purchase order $poId',
        idempotencyKey:
            'po_receive_${poId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'poId': poId,
          'userId': userId,
          'userName': userName,
          'receivedDate': receivedDate,
          'receivedItems': receivedItems,
          'fullReceipt': fullReceipt,
          'notes': notes,
        },
      );
      return;
    }
    final operationTime = DateTime.now();
    final operationTs = Timestamp.fromDate(operationTime);
    await _db.runTransaction((tx) async {
      final recordedBy = userName ?? userId ?? 'system';
      final poRef = _poCol.doc(poId);
      final poSnap = await tx.get(poRef);
      if (!poSnap.exists) throw Exception('Purchase order not found');
      final po = poSnap.data()!;
      final branchIds = _normalizeBranchIds(
        (po['branchIds'] as List? ?? []).map((id) => id.toString()),
      );
      final targetBranch = branchIds.isNotEmpty ? branchIds.first : 'default';
      final previousReceivedByIngredient = <String, double>{};
      for (final raw in po['lineItems'] as List? ?? const []) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final ingredientId = (item['ingredientId'] ?? '').toString();
        if (ingredientId.isEmpty) continue;
        previousReceivedByIngredient[ingredientId] =
            (item['receivedQty'] as num?)?.toDouble() ?? 0.0;
      }

      double receiptExpenseTotal = 0.0;
      final receiptExpenseLines = <Map<String, dynamic>>[];

      for (final row in receivedItems) {
        final ingredientId = (row['ingredientId'] ?? '').toString();
        if (ingredientId.isEmpty) continue;
        final receivedQty = (row['receivedQty'] as num?)?.toDouble() ?? 0.0;
        final previousReceived =
            previousReceivedByIngredient[ingredientId] ?? 0.0;
        if (receivedQty + 0.0001 < previousReceived) {
          throw Exception(
              'Received quantity for ${row['ingredientName'] ?? ingredientId} cannot be less than the already received quantity.');
        }
        final deltaQty = receivedQty - previousReceived;
        if (deltaQty <= 0.0001) continue;

        final ingRef = _ingredientsCol.doc(ingredientId);
        final ingSnap = await tx.get(ingRef);
        if (!ingSnap.exists) continue;
        final ing = ingSnap.data()!;
        final rowUnitCost = _safeDouble(row['unitCost']);
        final unitCost =
            rowUnitCost > 0 ? rowUnitCost : _safeDouble(ing['costPerUnit']);
        final branchStocks = ing['branchStocks'] as Map<String, dynamic>? ?? {};
        final current = (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;
        final newStock = current + deltaQty;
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
          final branchBatchesMap =
              ing['branchExpiryBatches'] as Map<String, dynamic>? ?? {};
          List<dynamic> targetBatchesRaw =
              branchBatchesMap[targetBranch] as List<dynamic>? ?? [];
          List<Map<String, dynamic>> targetBatches = targetBatchesRaw
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList();

          targetBatches.add({
            'quantity': deltaQty,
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
          'quantity': deltaQty,
          'balanceBefore': current,
          'balanceAfter': newStock,
          'referenceId': poId,
          'referenceNumber': (po['poNumber'] ?? '').toString(),
          'reason': 'PO receiving',
          'recordedBy': recordedBy,
          'createdAt': operationTs,
        });

        final lineCost = deltaQty * unitCost;
        if (lineCost > 0) {
          receiptExpenseTotal += lineCost;
          receiptExpenseLines.add({
            'ingredientId': ingredientId,
            'ingredientName': (row['ingredientName'] ?? '').toString(),
            'quantity': deltaQty,
            'unit': (row['unit'] ?? '').toString(),
            'unitCost': unitCost,
            'lineTotal': lineCost,
          });
        }
      }

      if (_shouldSyncPayable(po)) {
        await _syncPurchaseOrderPayableInTransaction(
          tx: tx,
          poId: poId,
          po: {
            ...po,
            'status': fullReceipt ? 'received' : 'partial',
            'lineItems': receivedItems,
            'receivedDate': Timestamp.fromDate(receivedDate),
            'notes': notes,
          },
          branchIds: branchIds.isNotEmpty ? branchIds : [targetBranch],
          dueDate: receivedDate,
          userId: userId,
          userName: userName,
          notes: notes,
          lines: receiptExpenseLines,
          now: operationTs,
        );
      }

      tx.update(poRef, {
        'status': fullReceipt ? 'received' : 'partial',
        'lineItems': receivedItems,
        'receivedDate': Timestamp.fromDate(receivedDate),
        'notes': notes,
        'expenseSynced': true,
        'expenseSyncedAt': operationTs,
        'updatedAt': operationTs,
        'history': FieldValue.arrayUnion([
          {
            'action': fullReceipt ? 'received' : 'partially_received',
            'userId': userId,
            'userName': userName,
            'timestamp': operationTs,
            'notes': notes,
            'expenseAmount': receiptExpenseTotal,
          }
        ]),
      });
    });
  }

  Future<void> _syncPurchaseOrderPayable({
    required String poId,
    required Map<String, dynamic> po,
    required String? userId,
    required String? userName,
  }) async {
    final branchIds = _normalizeBranchIds(
      (po['branchIds'] as List? ?? const []).map((id) => id.toString()),
    );
    if (branchIds.isEmpty || !_shouldSyncPayable(po)) return;
    await _db.runTransaction((tx) async {
      await _syncPurchaseOrderPayableInTransaction(
        tx: tx,
        poId: poId,
        po: po,
        branchIds: branchIds,
        dueDate: _timestampToDate(po['expectedDeliveryDate']) ??
            _timestampToDate(po['orderDate']) ??
            DateTime.now(),
        userId: userId,
        userName: userName,
        notes: (po['notes'] ?? '').toString(),
        lines: _lineItemsFromPo(po),
        now: Timestamp.fromDate(DateTime.now()),
      );
    });
  }

  Future<void> _syncPurchaseOrderPayableInTransaction({
    required Transaction tx,
    required String poId,
    required Map<String, dynamic> po,
    required List<String> branchIds,
    required DateTime dueDate,
    required String? userId,
    required String? userName,
    required String? notes,
    required List<Map<String, dynamic>> lines,
    required Timestamp now,
  }) async {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    final amount = _purchaseOrderAmount(po);
    if (normalizedBranchIds.isEmpty || amount <= 0) return;

    final poNumber = (po['poNumber'] ?? '').toString().trim();
    final supplierId = (po['supplierId'] ?? '').toString().trim();
    final supplierName = (po['supplierName'] ?? 'Unknown Supplier').toString();
    final expenseRef =
        _db.collection(AppConstants.collectionExpenses).doc('po_$poId');
    final existingSnap = await tx.get(expenseRef);
    final existing = existingSnap.data();
    final existingPayments = existing?['paymentHistory'] as List? ?? const [];
    final paidTotal = existingPayments.fold<double>(0.0, (total, raw) {
      if (raw is! Map) return total;
      return total + _safeDouble(raw['amount']);
    });
    final isFullyPaid = paidTotal + 0.0001 >= amount;
    final balanceDue = amount - paidTotal;
    final dueAt = Timestamp.fromDate(dueDate);
    final poStatus = (po['status'] ?? '').toString();
    final isReceiptSync = poStatus == 'received' || poStatus == 'partial';

    tx.set(
      expenseRef,
      {
        'title': poNumber.isEmpty
            ? 'Supplier Purchase $poId'
            : 'Supplier Purchase $poNumber',
        'description':
            'Auto-created as the supplier payable for this purchase order.',
        'category': 'supplies',
        'frequency': 'oneTime',
        'amount': amount,
        'status': isFullyPaid ? 'completed' : 'active',
        'startDate': existing?['startDate'] ?? dueAt,
        'nextDueDate': isFullyPaid ? null : dueAt,
        'branchIds': normalizedBranchIds,
        'createdBy': existing?['createdBy'] ?? userId ?? '',
        'createdByName': existing?['createdByName'] ?? userName ?? 'System',
        'createdAt': existing?['createdAt'] ?? now,
        'updatedAt': now,
        if (!isFullyPaid) 'lastPaidDate': existing?['lastPaidDate'],
        'receiptUrl': existing?['receiptUrl'],
        'attachments': existing?['attachments'] ?? <Map<String, dynamic>>[],
        'vendorName': supplierName,
        'vendorContact': (po['supplierEmail'] ?? '').toString(),
        'tags': FieldValue.arrayUnion(['purchase_order', 'supplier']),
        'isRecurring': false,
        'sourceType': 'purchase_order',
        'linkedPurchaseOrderId': poId,
        'linkedPurchaseOrderNumber': poNumber,
        'supplierId': supplierId,
        'supplierName': supplierName,
        'purchaseOrderLines': lines,
        if (isReceiptSync) 'receiptLines': FieldValue.arrayUnion(lines),
        'payableSource': 'procurement',
        'payableStatus': isFullyPaid ? 'paid' : 'payable',
        'purchaseOrderStatus': poStatus,
        'paidAmount': paidTotal,
        'balanceDue': balanceDue > 0 ? balanceDue : 0,
        'syncedAt': now,
      },
      SetOptions(merge: true),
    );
  }

  Future<void> _cancelPurchaseOrderPayable({
    required String poId,
    required String? userId,
    required String? userName,
  }) async {
    final expenseRef =
        _db.collection(AppConstants.collectionExpenses).doc('po_$poId');
    final snap = await expenseRef.get();
    if (!snap.exists) return;
    final data = snap.data()!;
    final paymentHistory = data['paymentHistory'] as List? ?? const [];
    if (paymentHistory.isNotEmpty) return;
    await expenseRef.set({
      'status': 'cancelled',
      'payableStatus': 'cancelled',
      'cancelledAt': FieldValue.serverTimestamp(),
      'cancelledBy': userId ?? '',
      'cancelledByName': userName ?? '',
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  bool _shouldSyncPayable(Map<String, dynamic> po) {
    final status = (po['status'] ?? '').toString().toLowerCase();
    return !status.startsWith('request_') &&
        status != 'draft' &&
        status != 'deleted' &&
        status != 'cancelled' &&
        status != 'canceled';
  }

  double _purchaseOrderAmount(Map<String, dynamic> po) {
    final total = _safeDouble(po['totalAmount']);
    if (total > 0) return total;
    return _lineItemsFromPo(po).fold<double>(
      0.0,
      (runningTotal, line) => runningTotal + _safeDouble(line['lineTotal']),
    );
  }

  List<Map<String, dynamic>> _lineItemsFromPo(Map<String, dynamic> po) {
    final rows = <Map<String, dynamic>>[];
    for (final raw in po['lineItems'] as List? ?? const []) {
      if (raw is! Map) continue;
      final row = Map<String, dynamic>.from(raw);
      final orderedQty = _safeDouble(row['orderedQty']);
      final receivedQty = _safeDouble(row['receivedQty']);
      final qty = receivedQty > 0 ? receivedQty : orderedQty;
      final unitCost = _safeDouble(row['unitCost']);
      rows.add({
        'ingredientId': (row['ingredientId'] ?? '').toString(),
        'ingredientName': (row['ingredientName'] ?? '').toString(),
        'quantity': qty,
        'orderedQty': orderedQty,
        'receivedQty': receivedQty,
        'unit': (row['unit'] ?? '').toString(),
        'unitCost': unitCost,
        'lineTotal': _safeDouble(row['lineTotal']) > 0
            ? _safeDouble(row['lineTotal'])
            : orderedQty * unitCost,
      });
    }
    return rows;
  }

  DateTime? _timestampToDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }

  static List<String> _normalizeBranchIds(Iterable<String> branchIds) {
    return branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  static bool _branchMatches(
    Iterable<String> recordBranchIds,
    Iterable<String> filterBranchIds,
  ) {
    final record = _normalizeBranchIds(recordBranchIds);
    final filter = _normalizeBranchIds(filterBranchIds);
    if (record.isEmpty || filter.isEmpty) return false;
    return record.any(filter.contains);
  }

  static double _safeDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
    }
    return 0.0;
  }

  Future<void> directReceive({
    required List<String> branchIds,
    required String recordedBy,
    required List<Map<String, dynamic>> rows,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'purchase_order.direct_receive',
        branchIds: branchIds,
        createdBy: recordedBy,
        description: 'Direct supplier receiving',
        idempotencyKey:
            'direct_receive_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'branchIds': branchIds,
          'recordedBy': recordedBy,
          'rows': rows,
        },
      );
      return;
    }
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
        final branchStocks = ing['branchStocks'] as Map<String, dynamic>? ?? {};
        final current = (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;
        final newStock = current + qty;
        final shelfLifeDays = (ing['shelfLifeDays'] as num?)?.toInt();
        final expiry = shelfLifeDays != null
            ? Timestamp.fromDate(
                DateTime.now().add(Duration(days: shelfLifeDays)))
            : ing['expiryDate'];

        final updates = <String, dynamic>{
          'branchStocks.$targetBranch': newStock,
          'costPerUnit': unitCost > 0 ? unitCost : (ing['costPerUnit'] ?? 0),
          'updatedAt': Timestamp.fromDate(DateTime.now()),
        };

        if (ing['isPerishable'] == true) {
          final branchBatchesMap =
              ing['branchExpiryBatches'] as Map<String, dynamic>? ?? {};
          List<dynamic> targetBatchesRaw =
              branchBatchesMap[targetBranch] as List<dynamic>? ?? [];
          List<Map<String, dynamic>> targetBatches = targetBatchesRaw
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList();

          targetBatches.add({
            'quantity': qty,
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

  static Map<String, dynamic> _supplierPayload(Supplier supplier) {
    return {
      'companyName': supplier.companyName,
      'contactPerson': supplier.contactPerson,
      'phone': supplier.phone,
      'email': supplier.email,
      'address': supplier.address,
      'notes': supplier.notes,
      'branchIds': supplier.branchIds,
      'ingredientIds': supplier.ingredientIds,
      'supplierCategories': supplier.supplierCategories,
      'paymentTerms': supplier.paymentTerms,
      'rating': supplier.rating,
      'isActive': supplier.isActive,
      'createdAt': supplier.createdAt,
      'updatedAt': supplier.updatedAt,
    };
  }
}
