import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../Models/inventory/supplier.dart';
import '../../Models/inventory/purchase_order.dart';
import '../../Models/inventory/supplier_item_price.dart';
import '../../constants.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../utils/perishable_batch_utils.dart';
import '../../utils/safe_firestore_value.dart';
import '../../utils/unit_utils.dart';
import '../ingredients/recipe_service.dart';
import 'offline_inventory_queue.dart';
import 'inventory_branch_query_helper.dart';
import 'supplier_price_service.dart';

class PurchaseOrderService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _poCol =>
      _db.collection(AppConstants.collectionPurchaseOrders);

  CollectionReference<Map<String, dynamic>> get _suppliersCol =>
      _db.collection(AppConstants.collectionSuppliers);

  CollectionReference<Map<String, dynamic>> get _priceCol =>
      _db.collection(AppConstants.collectionSupplierItemPrices);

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
    if (status != 'all') {
      q = q.where('status', isEqualTo: status);
    }
    if (supplierId != null && supplierId.isNotEmpty) {
      q = q.where('supplierId', isEqualTo: supplierId);
    }

    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: q,
      branchIds: normalizedBranchIds,
    ).map(
      (docs) {
        final orders = docs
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

  Future<PurchaseOrder?> getPurchaseOrder(String poId) async {
    final snap = await _poCol.doc(poId).get();
    if (!snap.exists || snap.data() == null) return null;
    return PurchaseOrder.fromMap(snap.id, snap.data()!);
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
    q = q
        .where('orderDate', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('orderDate', isLessThanOrEqualTo: Timestamp.fromDate(end));
    if (statuses != null && statuses.isNotEmpty) {
      q = q.where('status', whereIn: statuses.take(10).toList());
    }
    final docs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: q,
      branchIds: normalizedBranchIds,
    );
    final orders = docs
        .map((d) => PurchaseOrder.fromMap(d.id, d.data()))
        .where((order) => _branchMatches(order.branchIds, normalizedBranchIds))
        .where((order) => !order.isRequest && order.status != 'deleted')
        .toList();

    // Client-side sorting
    orders.sort((a, b) => b.orderDate.compareTo(a.orderDate));

    return orders;
  }

  Future<String> generatePoNumber(List<String> branchIds) async {
    return (await generatePoNumbers(branchIds, 1)).first;
  }

  Future<List<String>> generatePoNumbers(
      List<String> branchIds, int count) async {
    final now = DateTime.now();
    final yyyyMm = '${now.year}${now.month.toString().padLeft(2, '0')}';
    final prefix = 'PO-$yyyyMm-';

    final latestDocs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: _poCol,
      branchIds: _normalizeBranchIds(branchIds),
      isSuperAdmin: branchIds.isEmpty,
    );

    int maxN = 0;
    for (final d in latestDocs) {
      final po = (d.data()['poNumber'] ?? '').toString();
      if (po.startsWith(prefix)) {
        final n = int.tryParse(po.substring(prefix.length)) ?? 0;
        if (n > maxN) maxN = n;
      }
    }
    return List.generate(
      count,
      (index) => '$prefix${(maxN + index + 1).toString().padLeft(3, '0')}',
    );
  }

  Future<String> generateRequestNumber(List<String> branchIds) async {
    final now = DateTime.now();
    final yyyyMm = '${now.year}${now.month.toString().padLeft(2, '0')}';
    final prefix = 'PR-$yyyyMm-';

    final latestDocs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: _poCol,
      branchIds: _normalizeBranchIds(branchIds),
      isSuperAdmin: branchIds.isEmpty,
    );

    int maxN = 0;
    for (final d in latestDocs) {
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
    final payableFields = _paymentTermFieldsForPo(createdData);
    if (payableFields.isNotEmpty) {
      await doc.set(payableFields, SetOptions(merge: true));
      createdData.addAll(payableFields);
    }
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

  Future<List<String>> approvePurchaseRequest({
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
      return const [];
    }

    final requestSnap = await _poCol.doc(id).get();
    if (!requestSnap.exists) throw Exception('Purchase request not found');
    final requestData = requestSnap.data()!;
    final branchIds = _normalizeBranchIds(
      (requestData['branchIds'] as List? ?? [])
          .map((branchId) => branchId.toString()),
    );
    if (branchIds.isEmpty) {
      throw Exception('Purchase request is missing branchIds.');
    }
    final plan = await _prepareApprovalPlan(
      requestData: requestData,
      branchIds: branchIds,
    );
    final poNumbers = await generatePoNumbers(branchIds, plan.groups.length);
    final now = Timestamp.fromDate(DateTime.now());
    final generatedIds = <String>[];

    await _db.runTransaction((tx) async {
      final ref = _poCol.doc(id);
      final snap = await tx.get(ref);
      if (!snap.exists) throw Exception('Purchase request not found');
      final data = snap.data()!;
      final status = (data['status'] ?? '').toString();
      if (status != 'request_pending') {
        throw Exception('Only pending purchase requests can be approved.');
      }

      final transactionPlan = await _approvalPlanFromTransaction(
        tx: tx,
        requestData: data,
        branchIds: branchIds,
      );

      final groupEntries = transactionPlan.groups.entries.toList();
      if (groupEntries.length > poNumbers.length) {
        throw Exception(
          'Purchase request changed while approving. Please retry approval.',
        );
      }
      final generatedNumbers = <String>[];
      final supplierBreakdown = <Map<String, dynamic>>[];
      for (var index = 0; index < groupEntries.length; index++) {
        final entry = groupEntries[index];
        final group = entry.value;
        final poRef = _poCol.doc();
        final poNumber = poNumbers[index];
        generatedIds.add(poRef.id);
        generatedNumbers.add(poNumber);
        supplierBreakdown.add({
          'supplierId': group.supplierId,
          'supplierName': group.supplierName,
          'poId': poRef.id,
          'poNumber': poNumber,
          'itemCount': group.lines.length,
          'totalAmount': group.totalAmount,
        });

        final poData = <String, dynamic>{
          'poNumber': poNumber,
          'supplierId': group.supplierId,
          'supplierName': group.supplierName,
          'lineItems': group.lines,
          'totalAmount': group.totalAmount,
          'status': 'submitted',
          ..._paymentTermFieldsForPo({
            ...data,
            'paymentTerms': group.paymentTerms,
            'orderDate': now,
          }),
          'isPurchaseRequest': false,
          'sourceRequestId': id,
          'sourceRequestNumber':
              (data['requestNumber'] ?? data['poNumber'] ?? '').toString(),
          'sourceRequestCreatedBy':
              (data['requestedBy'] ?? data['createdBy'] ?? '').toString(),
          'branchIds': branchIds,
          'orderDate': now,
          'expectedDeliveryDate': data['expectedDeliveryDate'],
          'receivedDate': null,
          'notes': data['notes'],
          'createdAt': now,
          'updatedAt': now,
          'createdById': userId,
          'createdBy': userName,
          'approvedFromRequestAt': now,
          'approvedFromRequestById': userId,
          'approvedFromRequestBy': userName,
          'history': [
            {
              'action': 'created_from_purchase_request',
              'requestId': id,
              'requestNumber':
                  (data['requestNumber'] ?? data['poNumber'] ?? '').toString(),
              'userId': userId,
              'userName': userName,
              'timestamp': now,
            }
          ],
        };
        tx.set(poRef, poData);
        await _syncPurchaseOrderPayableInTransaction(
          tx: tx,
          poId: poRef.id,
          po: poData,
          branchIds: branchIds,
          dueDate: _timestampToDate(poData['orderDate']) ?? DateTime.now(),
          userId: userId,
          userName: userName,
          notes: (poData['notes'] ?? '').toString(),
          lines: _lineItemsFromPo(poData),
          now: now,
          existingExpense: null,
        );
      }

      tx.update(ref, {
        'status': 'request_approved',
        'requestStatus': 'approved',
        'isPurchaseRequest': true,
        'approvedAt': now,
        'approvedById': userId,
        'approvedBy': userName,
        'generatedPurchaseOrderIds': generatedIds,
        'generatedPurchaseOrderNumbers': generatedNumbers,
        'approvalSupplierBreakdown': supplierBreakdown,
        'approvalCreatesSplitPurchaseOrders': true,
        'updatedAt': now,
        'updatedById': userId,
        'updatedBy': userName,
        'history': FieldValue.arrayUnion([
          {
            'action': 'request_approved',
            'userId': userId,
            'userName': userName,
            'timestamp': now,
            'generatedPurchaseOrderIds': generatedIds,
            'generatedPurchaseOrderNumbers': generatedNumbers,
          }
        ]),
      });
    });
    return generatedIds;
  }

  Future<_ApprovalPlan> _prepareApprovalPlan({
    required Map<String, dynamic> requestData,
    required List<String> branchIds,
  }) async {
    final lines = (requestData['lineItems'] as List? ?? const [])
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
    if (lines.isEmpty) {
      throw Exception('Purchase request has no line items.');
    }

    final supplierIds = <String>{};
    final priceIds = <String>{};
    for (final line in lines) {
      final supplierId = _lineSupplierId(line, requestData);
      if (supplierId.isNotEmpty) supplierIds.add(supplierId);
      final priceId = (line['supplierPriceListId'] ?? '').toString().trim();
      if (priceId.isNotEmpty) priceIds.add(priceId);
    }

    final supplierSnaps = await Future.wait(
      supplierIds.map((supplierId) => _suppliersCol.doc(supplierId).get()),
    );
    final suppliersById = <String, Supplier>{};
    for (final snap in supplierSnaps) {
      if (snap.exists) {
        suppliersById[snap.id] = Supplier.fromMap(snap.id, snap.data()!);
      }
    }

    final priceSnaps = await Future.wait(
      priceIds.map((priceId) => _priceCol.doc(priceId).get()),
    );
    final pricesById = <String, SupplierItemPrice>{};
    for (final snap in priceSnaps) {
      if (snap.exists) {
        pricesById[snap.id] = SupplierItemPrice.fromMap(snap.id, snap.data()!);
      }
    }

    final groups = <String, _ApprovalSupplierGroup>{};
    for (final line in lines) {
      final approvedLine = _validatedApprovalLine(
        line: line,
        requestData: requestData,
        branchIds: branchIds,
        suppliersById: suppliersById,
        pricesById: pricesById,
      );
      final supplierId = approvedLine['supplierId'].toString();
      final supplierName = approvedLine['supplierName'].toString();
      final supplierTerms =
          suppliersById[supplierId]?.paymentTerms.trim().isNotEmpty == true
              ? suppliersById[supplierId]!.paymentTerms
              : (requestData['paymentTerms'] ?? 'Net 30').toString();
      final group = groups.putIfAbsent(
        supplierId,
        () => _ApprovalSupplierGroup(
          supplierId: supplierId,
          supplierName: supplierName,
          paymentTerms: supplierTerms,
        ),
      );
      group.lines.add(approvedLine);
    }

    if (groups.isEmpty) {
      throw Exception('No supplier lines are ready to approve.');
    }
    return _ApprovalPlan(groups: groups);
  }

  Future<_ApprovalPlan> _approvalPlanFromTransaction({
    required Transaction tx,
    required Map<String, dynamic> requestData,
    required List<String> branchIds,
  }) async {
    final lines = (requestData['lineItems'] as List? ?? const [])
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
    final supplierIds = <String>{};
    final priceIds = <String>{};
    for (final line in lines) {
      final supplierId = _lineSupplierId(line, requestData);
      if (supplierId.isNotEmpty) supplierIds.add(supplierId);
      final priceId = (line['supplierPriceListId'] ?? '').toString().trim();
      if (priceId.isNotEmpty) priceIds.add(priceId);
    }
    final suppliersById = <String, Supplier>{};
    for (final supplierId in supplierIds) {
      final snap = await tx.get(_suppliersCol.doc(supplierId));
      if (snap.exists) {
        suppliersById[snap.id] = Supplier.fromMap(snap.id, snap.data()!);
      }
    }
    final pricesById = <String, SupplierItemPrice>{};
    for (final priceId in priceIds) {
      final snap = await tx.get(_priceCol.doc(priceId));
      if (snap.exists) {
        pricesById[snap.id] = SupplierItemPrice.fromMap(snap.id, snap.data()!);
      }
    }
    final groups = <String, _ApprovalSupplierGroup>{};
    for (final line in lines) {
      final approvedLine = _validatedApprovalLine(
        line: line,
        requestData: requestData,
        branchIds: branchIds,
        suppliersById: suppliersById,
        pricesById: pricesById,
      );
      final supplierId = approvedLine['supplierId'].toString();
      final supplierName = approvedLine['supplierName'].toString();
      final supplierTerms =
          suppliersById[supplierId]?.paymentTerms.trim().isNotEmpty == true
              ? suppliersById[supplierId]!.paymentTerms
              : (requestData['paymentTerms'] ?? 'Net 30').toString();
      groups
          .putIfAbsent(
            supplierId,
            () => _ApprovalSupplierGroup(
              supplierId: supplierId,
              supplierName: supplierName,
              paymentTerms: supplierTerms,
            ),
          )
          .lines
          .add(approvedLine);
    }
    return _ApprovalPlan(groups: groups);
  }

  Map<String, dynamic> _validatedApprovalLine({
    required Map<String, dynamic> line,
    required Map<String, dynamic> requestData,
    required List<String> branchIds,
    required Map<String, Supplier> suppliersById,
    required Map<String, SupplierItemPrice> pricesById,
  }) {
    final ingredientId = (line['ingredientId'] ?? '').toString().trim();
    final ingredientName = (line['ingredientName'] ?? '').toString().trim();
    final qty = _safeDouble(line['orderedQty']);
    final unit = (line['unit'] ?? '').toString().trim();
    final supplierId = _lineSupplierId(line, requestData);
    final supplier = suppliersById[supplierId];
    final priceId = (line['supplierPriceListId'] ?? '').toString().trim();
    final price = priceId.isEmpty ? null : pricesById[priceId];
    final priceSource = (line['priceSource'] ?? '').toString().trim();
    final overrideReason = (line['overrideReason'] ?? '').toString().trim();
    final selectedReason = (line['selectedReason'] ?? '').toString().trim();
    final unitCost = _safeDouble(line['unitCost']);

    if (ingredientId.isEmpty || ingredientName.isEmpty || qty <= 0) {
      throw Exception('Every request line must have ingredient and quantity.');
    }
    if (supplierId.isEmpty) {
      throw Exception(
          '$ingredientName needs a selected supplier before approval.');
    }
    if (supplier == null) {
      throw Exception('$ingredientName supplier was not found.');
    }
    if (!supplier.isActive) {
      throw Exception(
          '${supplier.companyName} is inactive for $ingredientName.');
    }
    if (unitCost <= 0 && overrideReason.isEmpty && selectedReason.isEmpty) {
      throw Exception(
        '$ingredientName has zero or invalid unit cost. Please update the price or add an override reason.',
      );
    }

    var warning = (line['priceWarning'] ?? '').toString().trim();
    var approvedUnitCost = unitCost;
    var approvedQty = qty;
    var approvedUnit = unit;
    var normalizedUnitCost = _safeDouble(line['normalizedUnitCost']);
    var quotedUnitCost = _safeDouble(line['quotedUnitCost']);
    var approvedPriceSource =
        priceSource.isEmpty ? 'manual_override' : priceSource;

    if (priceId.isNotEmpty) {
      if (price == null) {
        throw Exception('$ingredientName vendor price no longer exists.');
      }
      final liveWarning = SupplierPriceService.comparisonWarning(
        price: price,
        supplier: supplier,
        now: DateTime.now(),
        requestedQty: qty,
        requestedUnit: unit,
        branchIds: branchIds,
      );
      final quoted = quotedUnitCost > 0 ? quotedUnitCost : approvedUnitCost;
      final changed = (price.pricePerPurchaseUnit - quoted).abs() > 0.009 ||
          (price.normalizedUnitCost - normalizedUnitCost).abs() > 0.009;
      if ((liveWarning.isNotEmpty || changed) && overrideReason.isEmpty) {
        final reason = changed
            ? 'price changed from QAR ${quoted.toStringAsFixed(2)} to QAR ${price.pricePerPurchaseUnit.toStringAsFixed(2)}'
            : liveWarning;
        throw Exception(
          '$ingredientName cannot be approved: $reason. Refresh the request price or add an override reason.',
        );
      }
      warning = liveWarning.isNotEmpty
          ? liveWarning
          : changed
              ? 'Price changed after request'
              : '';
      approvedQty = SupplierPriceService.purchaseQtyForRequest(
        price: price,
        requestedQty: qty,
        requestedUnit: unit,
      );
      approvedUnit =
          price.purchaseUnit.trim().isEmpty ? unit : price.purchaseUnit.trim();
      approvedUnitCost = price.pricePerPurchaseUnit;
      normalizedUnitCost = price.normalizedUnitCost;
      quotedUnitCost = quoted > 0 ? quoted : price.pricePerPurchaseUnit;
      approvedPriceSource = 'supplier_price_list';
    } else if (overrideReason.isEmpty && selectedReason.isEmpty) {
      warning = warning.isEmpty ? 'Manual vendor price' : warning;
    }

    return {
      ...line,
      'supplierId': supplierId,
      'supplierName': supplier.companyName,
      'supplierPriceListId': priceId,
      'orderedQty': approvedQty,
      'receivedQty': 0.0,
      'unit': approvedUnit,
      'unitCost': approvedUnitCost,
      'quotedUnitCost': quotedUnitCost > 0 ? quotedUnitCost : approvedUnitCost,
      'normalizedUnitCost':
          normalizedUnitCost > 0 ? normalizedUnitCost : approvedUnitCost,
      'priceSource': approvedPriceSource,
      'selectedReason': selectedReason.isEmpty
          ? (approvedPriceSource == 'supplier_price_list'
              ? 'Selected from vendor price list'
              : 'Manual price override')
          : selectedReason,
      'overrideReason': overrideReason,
      'priceWarning': warning,
      'lineTotal': approvedQty * approvedUnitCost,
      'approvedPriceSnapshotAt': Timestamp.fromDate(DateTime.now()),
    };
  }

  String _lineSupplierId(
    Map<String, dynamic> line,
    Map<String, dynamic> requestData,
  ) {
    final lineSupplier = (line['supplierId'] ?? '').toString().trim();
    if (lineSupplier.isNotEmpty) return lineSupplier;
    final documentSupplier =
        (requestData['supplierId'] ?? '').toString().trim();
    return documentSupplier == 'multiple_vendors' ? '' : documentSupplier;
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
    await _db.runTransaction((tx) async {
      final ref = _poCol.doc(id);
      final snap = await tx.get(ref);
      if (!snap.exists) throw Exception('Purchase request not found');
      final data = snap.data()!;
      final status = (data['status'] ?? '').toString();
      if (status != 'request_pending') {
        throw Exception('Only pending purchase requests can be rejected.');
      }
      tx.update(ref, {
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
      final payableFields = _paymentTermFieldsForPo(data);
      if (payableFields.isNotEmpty) {
        await _poCol.doc(id).set(payableFields, SetOptions(merge: true));
        data.addAll(payableFields);
      }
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
    final snap = await _poCol.doc(id).get();
    if (snap.exists) {
      final status = (snap.data()?['status'] ?? '').toString().toLowerCase();
      if (status == 'received' ||
          status == 'partial' ||
          status == 'partially_received') {
        throw StateError(
          'Cannot delete purchase order "$id" because it has already been received. '
          'Inventory stock has already been updated. Use inventory write-offs or adjustments instead.',
        );
      }
    }

    final now = Timestamp.fromDate(DateTime.now());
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

  Future<String> duplicateAsDraft(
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
      newItem['priceWarning'] = '';
      return newItem;
    }).toList();

    return await createPurchaseOrder(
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
    Map<String, dynamic>? supplierRating,
    String? receiptOperationId,
    String? photoUrl,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'purchase_order.receive',
        createdBy: userName ?? userId,
        description: 'Receive purchase order $poId',
        idempotencyKey:
            'po_receive_${poId}_${receiptOperationId ?? DateTime.now().millisecondsSinceEpoch.toString()}',
        payload: {
          'poId': poId,
          'userId': userId,
          'userName': userName,
          'receivedDate': receivedDate,
          'receivedItems': receivedItems,
          'fullReceipt': fullReceipt,
          'notes': notes,
          'supplierRating': supplierRating,
          'receiptOperationId': receiptOperationId,
          'photoUrl': photoUrl,
        },
      );
      return;
    }
    final operationTime = DateTime.now();
    final operationTs = Timestamp.fromDate(operationTime);
    final operationId = (receiptOperationId ?? '').trim().isNotEmpty
        ? receiptOperationId!.trim()
        : 'po_receive_${poId}_${operationTime.millisecondsSinceEpoch}';
    final costChangedIngredientIds = <String>{};

    // Pre-fetch contracted master prices for this PO's supplier
    final Map<String, double> contractPricesByIngredient = {};
    try {
      final poSnapPre = await _poCol.doc(poId).get();
      final preSupplierId = (poSnapPre.data()?['supplierId'] ?? '').toString();
      if (preSupplierId.isNotEmpty) {
        final priceDocs = await _priceCol
            .where('supplierId', isEqualTo: preSupplierId)
            .where('isActive', isEqualTo: true)
            .get();
        for (final doc in priceDocs.docs) {
          final pData = doc.data();
          final ingId = (pData['ingredientId'] ?? '').toString();
          final cost = SafeFirestoreValue.number(
            pData['normalizedUnitCost'] ?? pData['pricePerPurchaseUnit'],
            fallback: 0.0,
          );
          if (ingId.isNotEmpty && cost > 0) {
            contractPricesByIngredient[ingId] = cost;
          }
        }
      }
    } catch (e) {
      debugPrint('⚠️ Contract master prices pre-fetch bypassed: $e');
    }

    await _db.runTransaction((tx) async {
      final recordedBy = userName ?? userId ?? 'system';
      final poRef = _poCol.doc(poId);
      final poSnap = await tx.get(poRef);
      if (!poSnap.exists) throw Exception('Purchase order not found');
      final po = poSnap.data()!;
      final lastOpId = (po['lastReceiptOperationId'] ?? '').toString();
      if (lastOpId.isNotEmpty && lastOpId == operationId) {
        return; // Idempotent skip if already processed
      }
      final status = (po['status'] ?? '').toString().toLowerCase();
      const receivableStatuses = {
        'submitted',
        'partial',
        'partially_received',
        'approved',
        'request_approved',
        'ordered',
      };
      if (!receivableStatuses.contains(status)) {
        throw Exception(
          'This purchase order (status: "$status") is no longer receivable. Refresh and try again.',
        );
      }
      final branchIds = _normalizeBranchIds(
        (po['branchIds'] as List? ?? []).map((id) => id.toString()),
      );
      final targetBranch = InventoryBranchQueryHelper.requireSingleBranchId(
        branchIds,
        action: 'receiving this purchase order',
      );
      final expenseRef =
          _db.collection(AppConstants.collectionExpenses).doc('po_$poId');
      final existingExpense = (await tx.get(expenseRef)).data();
      final previousReceivedByLine = <int, double>{};
      final previousReceivedByIngredient = <String, double>{};
      final existingLineItems = po['lineItems'] as List? ?? const [];
      for (var i = 0; i < existingLineItems.length; i++) {
        final raw = existingLineItems[i];
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final ingredientId = (item['ingredientId'] ?? '').toString();
        final received = _safeDouble(item['receivedQty']);
        previousReceivedByLine[i] = received;
        if (ingredientId.isEmpty) continue;
        previousReceivedByIngredient[ingredientId] =
            (previousReceivedByIngredient[ingredientId] ?? 0.0) + received;
      }

      final ratingSnapshot = _buildSupplierRatingSnapshot(
        poId: poId,
        po: po,
        branchIds: branchIds,
        supplierRating: supplierRating,
        receivedDate: receivedDate,
        receivedById: userId,
        receivedByName: userName,
        createdAt: operationTs,
        createdAtMs: operationTime.millisecondsSinceEpoch,
        receiptOperationId: operationId,
      );
      DocumentReference<Map<String, dynamic>>? supplierRefForRating;
      DocumentSnapshot<Map<String, dynamic>>? supplierSnapForRating;
      DocumentReference<Map<String, dynamic>>? ratingRef;
      DocumentSnapshot<Map<String, dynamic>>? ratingSnap;
      if (ratingSnapshot != null) {
        final supplierId = (ratingSnapshot['supplierId'] ?? '').toString();
        supplierRefForRating = _suppliersCol.doc(supplierId);
        supplierSnapForRating = await tx.get(supplierRefForRating);
        if (!supplierSnapForRating.exists) {
          throw Exception(
            'Supplier was not found, so the vendor rating could not be saved.',
          );
        }
        ratingRef = _db
            .collection(AppConstants.collectionSupplierRatings)
            .doc('${poId}_${_safeDocSegment(operationId)}');
        ratingSnap = await tx.get(ratingRef);
      }

      double receiptExpenseTotal = 0.0;
      double totalReceivedDelta = 0.0;
      final receiptExpenseLines = <Map<String, dynamic>>[];
      final normalizedRows = <Map<String, dynamic>>[];
      final ingredientRefs =
          <String, DocumentReference<Map<String, dynamic>>>{};

      for (var rowIndex = 0; rowIndex < receivedItems.length; rowIndex++) {
        final row = receivedItems[rowIndex];
        final ingredientId = (row['ingredientId'] ?? '').toString().trim();
        if (ingredientId.isEmpty) continue;
        final previousReceived = previousReceivedByLine[rowIndex] ??
            previousReceivedByIngredient[ingredientId] ??
            0.0;
        final rawReceived = _safeDouble(row['receivedQty']);
        final thisDelivery = row['thisDeliveryQty'] != null
            ? _safeDouble(row['thisDeliveryQty'])
            : null;
        final receivedQty = (thisDelivery != null && thisDelivery >= 0)
            ? (previousReceived + thisDelivery)
            : rawReceived;

        if (!receivedQty.isFinite || receivedQty < 0) {
          throw Exception(
            'Received quantity for ${row['ingredientName'] ?? ingredientId} must be zero or greater.',
          );
        }
        final rawExp = row['expiryDate'];
        final expDate = rawExp is Timestamp
            ? rawExp
            : (rawExp is DateTime
                ? Timestamp.fromDate(rawExp)
                : (rawExp is String && DateTime.tryParse(rawExp) != null
                    ? Timestamp.fromDate(DateTime.parse(rawExp))
                    : null));
        final vendorBatch =
            (row['vendorBatchNumber'] ?? row['lotNumber'])?.toString().trim();
        normalizedRows.add({
          ...row,
          'ingredientId': ingredientId,
          'receivedQty': receivedQty,
          if (thisDelivery != null) 'thisDeliveryQty': thisDelivery,
          if (expDate != null) 'expiryDate': expDate,
          if (vendorBatch != null && vendorBatch.isNotEmpty)
            'vendorBatchNumber': vendorBatch,
          'unit': UnitUtils.normalize((row['unit'] ?? '').toString()).isEmpty
              ? (row['unit'] ?? '').toString()
              : UnitUtils.normalize((row['unit'] ?? '').toString()),
        });
        ingredientRefs.putIfAbsent(
          ingredientId,
          () => _ingredientsCol.doc(ingredientId),
        );
      }

      final ingredientSnaps =
          <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final entry in ingredientRefs.entries) {
        ingredientSnaps[entry.key] = await tx.get(entry.value);
      }

      for (var rowIndex = 0; rowIndex < normalizedRows.length; rowIndex++) {
        final row = normalizedRows[rowIndex];
        final ingredientId = (row['ingredientId'] ?? '').toString();
        final receivedQty = _safeDouble(row['receivedQty']);
        final previousReceived = previousReceivedByLine[rowIndex] ??
            previousReceivedByIngredient[ingredientId] ??
            0.0;
        if (receivedQty + 0.0001 < previousReceived) {
          throw Exception(
              'Received quantity for ${row['ingredientName'] ?? ingredientId} cannot be less than the already received quantity ($previousReceived).');
        }
        final orderedQty = _safeDouble(row['quantity'] ?? row['orderedQty']);
        if (orderedQty > 0 && receivedQty > orderedQty * 1.5) {
          throw Exception(
            'Received quantity for ${row['ingredientName'] ?? ingredientId} ($receivedQty) exceeds ordered quantity ($orderedQty) by more than 50% limit. Over-receipt must be managed as a new purchase order or direct receive.',
          );
        }
        final deltaQty = receivedQty - previousReceived;
        if (deltaQty <= 0.0001) continue;
        totalReceivedDelta += deltaQty;

        final ingRef = _ingredientsCol.doc(ingredientId);
        final ingSnap = ingredientSnaps[ingredientId];
        if (ingSnap == null) continue;
        if (!ingSnap.exists) continue;
        final ing = ingSnap.data()!;
        final stockUnit = UnitUtils.normalize(ing['unit']?.toString());
        final purchaseUnit =
            UnitUtils.normalize((row['unit'] ?? stockUnit).toString());
        final conversion = UnitUtils.conversionFactorToStockUnit(
          purchaseUnit: purchaseUnit,
          stockUnit: stockUnit,
        );
        if (conversion == null) {
          throw Exception(
            'Cannot receive ${row['ingredientName'] ?? ingredientId}: unit "$purchaseUnit" is incompatible with inventory unit "$stockUnit".',
          );
        }
        final stockDeltaQty = deltaQty * conversion;
        final rowUnitCost = _safeDouble(row['unitCost']);
        final purchasePricePerUnit =
            rowUnitCost > 0 ? rowUnitCost : (_safeDouble(ing['costPerUnit']) * conversion);
        final stockUnitCost = conversion > 0
            ? (purchasePricePerUnit / conversion)
            : (rowUnitCost > 0 ? rowUnitCost : _safeDouble(ing['costPerUnit']));
        final branchStocks = ing['branchStocks'] as Map<String, dynamic>? ?? {};
        final current = (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;
        final newStock = current + stockDeltaQty;
        final shelfLifeDays = _safeInt(ing['shelfLifeDays']);
        final defaultExpiryDate = PerishableBatchUtils.expiryFromShelfLife(
          receivedAt: receivedDate,
          shelfLifeDays: shelfLifeDays,
        );
        final rawExpiry = row['expiryDate'];
        final explicitExpiryDate = rawExpiry is Timestamp
            ? rawExpiry.toDate()
            : (rawExpiry is DateTime
                ? rawExpiry
                : (rawExpiry is String ? DateTime.tryParse(rawExpiry) : null));
        final expiryDate = explicitExpiryDate ?? defaultExpiryDate;
        final vendorBatchNumber =
            (row['vendorBatchNumber'] ?? row['lotNumber'] ?? '').toString().trim();
        var batchAllocations = <Map<String, dynamic>>[];
        final currentCost = (ing['costPerUnit'] as num?)?.toDouble() ?? 0.0;
        if (stockUnitCost > 0 && (currentCost - stockUnitCost).abs() > 0.0001) {
          costChangedIngredientIds.add(ingredientId);
        }

        // ── PURCHASE PRICE VARIANCE (PPV) & CONTRACT OVERRUN AUDIT ──
        final supplierId = (po['supplierId'] ?? '').toString();
        final contractPrice = contractPricesByIngredient[ingredientId] ?? 0.0;
        double priceVariancePercent = 0.0;
        bool hasContractOverrun = false;

        if (contractPrice > 0 && stockUnitCost > contractPrice * 1.02) {
          hasContractOverrun = true;
          priceVariancePercent =
              ((stockUnitCost - contractPrice) / contractPrice) * 100;

          // Record Contract Price Overrun Alert in inventory_alerts
          final alertRef = _db.collection('inventory_alerts').doc();
          tx.set(alertRef, {
            'branchIds': branchIds,
            'type': 'contract_price_overrun',
            'severity': 'critical',
            'supplierId': supplierId,
            'supplierName': po['supplierName'] ?? '',
            'ingredientId': ingredientId,
            'ingredientName': row['ingredientName'] ?? ingredientId,
            'poId': poId,
            'poNumber': po['poNumber'] ?? '',
            'contractedPrice': contractPrice,
            'invoicedPrice': stockUnitCost,
            'priceVariancePercent': priceVariancePercent,
            'financialImpact': (stockUnitCost - contractPrice) * stockDeltaQty,
            'createdAt': operationTs,
            'status': 'open',
          });
        }

        final updates = <String, dynamic>{
          'branchStocks.$targetBranch': newStock,
          'costPerUnit': stockUnitCost > 0 ? stockUnitCost : (ing['costPerUnit'] ?? 0),
          'updatedAt': Timestamp.fromDate(DateTime.now()),
        };

        if (ing['isPerishable'] == true) {
          final mutation = PerishableBatchUtils.addBatch(
            PerishableBatchUtils.batchesForBranch(ing, targetBranch),
            quantity: stockDeltaQty,
            branchId: targetBranch,
            unit: stockUnit,
            costPerUnit: stockUnitCost,
            receivedAt: receivedDate,
            sourceType: 'purchase_order',
            sourceId: poId,
            expiryDate: expiryDate,
            vendorBatchNumber:
                vendorBatchNumber.isNotEmpty ? vendorBatchNumber : null,
            shelfLifeDaysSnapshot: shelfLifeDays > 0 ? shelfLifeDays : null,
            batchId:
                'po_${poId}_${_safeDocSegment(operationId)}_${rowIndex}_$ingredientId',
          );
          batchAllocations = mutation.allocations;
          updates['branchExpiryBatches.$targetBranch'] = mutation.batches;
          if (expiryDate != null) {
            updates['expiryDate'] = Timestamp.fromDate(expiryDate);
          }
        } else {
          updates['expiryDate'] = expiryDate != null
              ? Timestamp.fromDate(expiryDate)
              : ing['expiryDate'];
        }

        tx.update(ingRef, updates);

        final movRef = _movementsCol.doc();
        tx.set(movRef, {
          'branchIds': branchIds,
          'ingredientId': ingredientId,
          'ingredientName': (row['ingredientName'] ?? '').toString(),
          'movementType': 'receiving',
          'operationId':
              '${_safeDocSegment(operationId)}_${rowIndex}_$ingredientId',
          'sourceType': 'purchase_order',
          'sourceScreen': 'procurement_receiving',
          'quantity': stockDeltaQty,
          'unit': stockUnit,
          'unitCost': stockUnitCost,
          if (contractPrice > 0) 'contractMasterPrice': contractPrice,
          if (hasContractOverrun) 'hasContractOverrun': true,
          if (priceVariancePercent > 0)
            'priceVariancePercent': priceVariancePercent,
          'purchaseQuantity': deltaQty,
          'purchaseUnit': purchaseUnit,
          'purchaseUnitCost': purchasePricePerUnit,
          'balanceBefore': current,
          'balanceAfter': newStock,
          'referenceId': poId,
          'referenceNumber': (po['poNumber'] ?? '').toString(),
          'reason': 'PO receiving',
          'recordedBy': recordedBy,
          'createdAt': operationTs,
          if (vendorBatchNumber.isNotEmpty) 'vendorBatchNumber': vendorBatchNumber,
          if (expiryDate != null) 'expiryDate': Timestamp.fromDate(expiryDate),
          if (batchAllocations.isNotEmpty) 'batchAllocations': batchAllocations,
        });

        final lineCost = deltaQty * purchasePricePerUnit;
        if (lineCost > 0) {
          receiptExpenseTotal += lineCost;
          receiptExpenseLines.add({
            'ingredientId': ingredientId,
            'ingredientName': (row['ingredientName'] ?? '').toString(),
            'quantity': deltaQty,
            'unit': (row['unit'] ?? '').toString(),
            'unitCost': purchasePricePerUnit,
            'normalizedUnitCost': stockUnitCost,
            'lineTotal': lineCost,
          });
        }
      }

      if (totalReceivedDelta <= 0.0001) {
        throw Exception(
          'No new received quantity was entered. Increase at least one line before confirming receipt.',
        );
      }

      bool allLinesFulfilled = normalizedRows.isNotEmpty;
      for (final row in normalizedRows) {
        final ord = _safeDouble(row['quantity'] ?? row['orderedQty']);
        final rec = _safeDouble(row['receivedQty']);
        if (ord > 0 && rec + 0.0001 < ord) {
          allLinesFulfilled = false;
          break;
        }
      }
      final effectiveStatus = (fullReceipt && allLinesFulfilled) ? 'received' : 'partial';

      if (_shouldSyncPayable({
        ...po,
        'status': effectiveStatus,
      })) {
        await _syncPurchaseOrderPayableInTransaction(
          tx: tx,
          poId: poId,
          po: {
            ...po,
            'status': effectiveStatus,
            'lineItems': normalizedRows,
            'receivedDate': Timestamp.fromDate(receivedDate),
            'notes': notes,
          },
          branchIds: [targetBranch],
          dueDate: receivedDate,
          userId: userId,
          userName: userName,
          notes: notes,
          lines: receiptExpenseLines,
          now: operationTs,
          existingExpense: existingExpense,
        );
      }

      tx.update(poRef, {
        'status': effectiveStatus,
        'lineItems': normalizedRows,
        'receivedDate': Timestamp.fromDate(receivedDate),
        'notes': notes,
        if (ratingSnapshot != null) 'latestSupplierRating': ratingSnapshot,
        'expenseSynced': true,
        'expenseSyncedAt': operationTs,
        'lastReceiptOperationId': operationId,
        if (photoUrl != null) 'deliveryNotePhotoUrl': photoUrl,
        'updatedAt': operationTs,
        'history': FieldValue.arrayUnion([
          {
            'action': fullReceipt ? 'received' : 'partially_received',
            'userId': userId,
            'userName': userName,
            'timestamp': operationTs,
            'notes': notes,
            'expenseAmount': receiptExpenseTotal,
            if (photoUrl != null) 'photoUrl': photoUrl,
            if (ratingSnapshot != null) 'supplierRating': ratingSnapshot,
          }
        ]),
      });

      if (ratingSnapshot != null &&
          supplierRefForRating != null &&
          supplierSnapForRating != null &&
          ratingRef != null &&
          ratingSnap?.exists != true) {
        tx.set(ratingRef, ratingSnapshot);
        tx.set(
          supplierRefForRating,
          _supplierRatingAggregateUpdate(
            supplierSnapForRating.data() ?? const <String, dynamic>{},
            ratingSnapshot,
            operationTs,
          ),
          SetOptions(merge: true),
        );
      }
    });

    for (final ingId in costChangedIngredientIds) {
      unawaited(
        RecipeService()
            .recalculateCosts(targetIngredientId: ingId)
            .catchError((e) {
          debugPrint('⚠️ [PO Receive] Cost recalc failed for $ingId: $e');
          return 0;
        }),
      );
    }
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
      final expenseRef =
          _db.collection(AppConstants.collectionExpenses).doc('po_$poId');
      final existingExpense = (await tx.get(expenseRef)).data();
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
        existingExpense: existingExpense,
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
    required Map<String, dynamic>? existingExpense,
  }) async {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    final amount = _purchaseOrderAmount(po);
    if (normalizedBranchIds.isEmpty || amount <= 0) return;

    final poNumber = (po['poNumber'] ?? '').toString().trim();
    final supplierId = (po['supplierId'] ?? '').toString().trim();
    final supplierName = (po['supplierName'] ?? 'Unknown Supplier').toString();
    final expenseRef =
        _db.collection(AppConstants.collectionExpenses).doc('po_$poId');
    final existing = existingExpense;
    final existingPayments = existing?['paymentHistory'] as List? ?? const [];
    final paidTotal = existingPayments.fold<double>(0.0, (total, raw) {
      if (raw is! Map) return total;
      return total + _safeDouble(raw['amount']);
    });
    final isFullyPaid = paidTotal + 0.0001 >= amount;
    final balanceDue = amount - paidTotal;
    final paymentFields = _paymentTermFieldsForPo(
      po,
      existingExpense: existing,
      fallbackAnchorDate: dueDate,
    );
    final dueAt = paymentFields['paymentDueDate'] is Timestamp
        ? paymentFields['paymentDueDate'] as Timestamp
        : Timestamp.fromDate(dueDate);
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
        ...paymentFields,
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
    tx.set(
      _poCol.doc(poId),
      {
        ...paymentFields,
        'linkedExpenseId': expenseRef.id,
        'expenseSynced': true,
        'expenseSyncedAt': now,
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
    await _db.runTransaction((transaction) async {
      final snap = await transaction.get(expenseRef);
      if (!snap.exists) return;
      final data = snap.data()!;
      final currentStatus = (data['status'] ?? '').toString().toLowerCase();
      final payableStatus =
          (data['payableStatus'] ?? '').toString().toLowerCase();
      if (currentStatus == 'cancelled' ||
          payableStatus == 'cancelled' ||
          payableStatus == 'voided') {
        return;
      }

      final paymentHistory = data['paymentHistory'] as List? ?? const [];
      final paidTotal = paymentHistory.fold<double>(0.0, (acc, raw) {
        if (raw is! Map) return acc;
        return acc + _safeDouble(raw['amount']);
      });
      if (paidTotal > 0.01) {
        transaction.set(
            expenseRef,
            {
              'payableStatus': 'manager_review_required',
              'sourceCancellationStatus': 'manager_review_required',
              'sourceCancellationReason':
                  'Purchase order was cancelled or deleted after payments were recorded.',
              'sourceCancelledAt': FieldValue.serverTimestamp(),
              'sourceCancelledBy': userId ?? '',
              'sourceCancelledByName': userName ?? '',
              'paidAmount': paidTotal,
              'balanceDue': (_safeDouble(data['amount']) - paidTotal)
                  .clamp(0.0, double.infinity)
                  .toDouble(),
              'updatedAt': FieldValue.serverTimestamp(),
            },
            SetOptions(merge: true));
        return;
      }
      transaction.set(
          expenseRef,
          {
            'status': 'cancelled',
            'payableStatus': 'cancelled',
            'balanceDue': 0.0,
            'cancelledAt': FieldValue.serverTimestamp(),
            'cancelledBy': userId ?? '',
            'cancelledByName': userName ?? '',
            'voidReason': 'Purchase order was cancelled or deleted.',
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true));
    });
  }

  bool _shouldSyncPayable(Map<String, dynamic> po) {
    final status = (po['status'] ?? '').toString().toLowerCase();
    final isRequest = po['isPurchaseRequest'] == true ||
        status.startsWith('request_') ||
        (po['requestStatus'] ?? '').toString().isNotEmpty;
    if (isRequest) return false;
    return status == 'submitted' ||
        status == 'approved' ||
        status == 'partial' ||
        status == 'received' ||
        status == 'closed' ||
        status == 'completed';
  }

  double _purchaseOrderAmount(Map<String, dynamic> po) {
    final status = (po['status'] ?? '').toString().toLowerCase();
    if (status == 'partial' ||
        status == 'received' ||
        status == 'closed' ||
        status == 'completed') {
      final receivedTotal = _lineItemsFromPo(po).fold<double>(
        0.0,
        (runningTotal, line) => runningTotal + _safeDouble(line['lineTotal']),
      );
      if (receivedTotal > 0) return receivedTotal;
    }
    final total = _safeDouble(po['totalAmount']);
    if (total > 0) return total;
    return _lineItemsFromPo(po).fold<double>(
      0.0,
      (runningTotal, line) => runningTotal + _safeDouble(line['lineTotal']),
    );
  }

  List<Map<String, dynamic>> _lineItemsFromPo(Map<String, dynamic> po) {
    final rows = <Map<String, dynamic>>[];
    final status = (po['status'] ?? '').toString().toLowerCase();
    final isReceiptStatus = status == 'partial' ||
        status == 'received' ||
        status == 'closed' ||
        status == 'completed';
    for (final raw in po['lineItems'] as List? ?? const []) {
      if (raw is! Map) continue;
      final row = Map<String, dynamic>.from(raw);
      final orderedQty = _safeDouble(row['orderedQty']);
      final receivedQty = _safeDouble(row['receivedQty']);
      final qty =
          receivedQty > 0 ? receivedQty : (isReceiptStatus ? 0.0 : orderedQty);
      final unitCost = _safeDouble(row['unitCost']);
      rows.add({
        'ingredientId': (row['ingredientId'] ?? '').toString(),
        'ingredientName': (row['ingredientName'] ?? '').toString(),
        'quantity': qty,
        'orderedQty': orderedQty,
        'receivedQty': receivedQty,
        'unit': (row['unit'] ?? '').toString(),
        'unitCost': unitCost,
        'lineTotal': qty * unitCost,
      });
    }
    return rows;
  }

  DateTime? _timestampToDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  Map<String, dynamic> _paymentTermFieldsForPo(
    Map<String, dynamic> po, {
    Map<String, dynamic>? existingExpense,
    DateTime? fallbackAnchorDate,
  }) {
    final paymentTerms = _cleanPaymentTerms(
      po['paymentTerms'] ??
          existingExpense?['paymentTerms'] ??
          po['supplierPaymentTerms'] ??
          'Net 30',
    );
    if (paymentTerms.isEmpty) return const {};

    final parsed = _parsePaymentTerms(paymentTerms);
    final existingTerm = _cleanPaymentTerms(existingExpense?['paymentTerms']);

    final poStatus = (po['status'] ?? '').toString().toLowerCase();
    final isReceived = poStatus == 'received' || poStatus == 'partial';
    final receivedDate = _timestampToDate(po['receivedDate']);

    final existingDueDate = _timestampToDate(
      existingExpense?['paymentDueDate'] ?? existingExpense?['nextDueDate'],
    );
    if (existingDueDate != null &&
        existingTerm == parsed.label &&
        (!isReceived || receivedDate == null)) {
      return {
        'paymentTerms': parsed.label,
        'paymentTermType': parsed.type,
        'paymentTermDays': parsed.days,
        'paymentDueDate': Timestamp.fromDate(existingDueDate),
        'dueDate': Timestamp.fromDate(existingDueDate),
      };
    }

    final explicitDueDate = _timestampToDate(po['paymentDueDate']);
    final anchor = (isReceived && receivedDate != null)
        ? receivedDate
        : _timestampToDate(po['orderDate']) ??
            _timestampToDate(po['createdAt']) ??
            fallbackAnchorDate ??
            DateTime.now();
    final dueDate = parsed.type == 'custom' && explicitDueDate != null
        ? explicitDueDate
        : DateTime(anchor.year, anchor.month, anchor.day)
            .add(Duration(days: parsed.days));

    return {
      'paymentTerms': parsed.label,
      'paymentTermType': parsed.type,
      'paymentTermDays': parsed.days,
      'paymentDueDate': Timestamp.fromDate(dueDate),
      'dueDate': Timestamp.fromDate(dueDate),
    };
  }

  static String _cleanPaymentTerms(dynamic value) {
    final term = (value ?? '').toString().trim();
    if (term.isEmpty) return '';
    return term.replaceAll(RegExp(r'\s+'), ' ');
  }

  static _PaymentTermInfo _parsePaymentTerms(String raw) {
    final term = _cleanPaymentTerms(raw);
    final lower = term.toLowerCase();
    if (lower.contains('prepaid') || lower.contains('advance')) {
      return _PaymentTermInfo(label: term, type: 'prepaid', days: 0);
    }
    if (lower == 'cod' ||
        lower.contains('cash on delivery') ||
        lower.contains('due on receipt') ||
        lower.contains('immediate')) {
      return _PaymentTermInfo(label: term, type: 'due_on_receipt', days: 0);
    }
    final netMatch = RegExp(r'net\s*[- ]?(\d{1,3})').firstMatch(lower);
    if (netMatch != null) {
      final days = int.tryParse(netMatch.group(1) ?? '') ?? 30;
      return _PaymentTermInfo(
        label: 'Net $days',
        type: 'net',
        days: days.clamp(0, 365).toInt(),
      );
    }
    final daysMatch = RegExp(r'(\d{1,3})\s*day').firstMatch(lower);
    if (daysMatch != null) {
      final days = int.tryParse(daysMatch.group(1) ?? '') ?? 30;
      return _PaymentTermInfo(
        label: term,
        type: 'net',
        days: days.clamp(0, 365).toInt(),
      );
    }
    if (DateTime.tryParse(term) != null) {
      return _PaymentTermInfo(label: term, type: 'custom', days: 0);
    }
    return _PaymentTermInfo(label: term, type: 'custom', days: 30);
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

  static int _safeInt(dynamic value) {
    if (value is num && value.isFinite) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  Map<String, dynamic>? _buildSupplierRatingSnapshot({
    required String poId,
    required Map<String, dynamic> po,
    required List<String> branchIds,
    required Map<String, dynamic>? supplierRating,
    required DateTime receivedDate,
    required String? receivedById,
    required String? receivedByName,
    required Timestamp createdAt,
    required int createdAtMs,
    required String receiptOperationId,
  }) {
    if (supplierRating == null || supplierRating.isEmpty) return null;

    final etaRating = _safeInt(supplierRating['etaRating']);
    final qualityRating = _safeInt(supplierRating['qualityRating']);
    final rawReview = (supplierRating['review'] ?? '').toString().trim();
    final review = rawReview.length > AppConstants.maxNotesLength
        ? rawReview.substring(0, AppConstants.maxNotesLength)
        : rawReview;
    final hasAnyRating =
        etaRating > 0 || qualityRating > 0 || review.isNotEmpty;
    if (!hasAnyRating) return null;
    if (etaRating < 1 ||
        etaRating > 5 ||
        qualityRating < 1 ||
        qualityRating > 5) {
      throw Exception(
        'Select both ETA and Quality ratings from 1 to 5, or clear the vendor rating.',
      );
    }

    final supplierId = (po['supplierId'] ?? '').toString().trim();
    if (supplierId.isEmpty || supplierId == 'multiple_vendors') {
      throw Exception(
        'Vendor rating can only be saved when this purchase order has one supplier.',
      );
    }
    final supplierName = (po['supplierName'] ?? '').toString().trim();
    final overallRating = (etaRating + qualityRating) / 2.0;
    final expectedDeliveryDate = po['expectedDeliveryDate'];

    return {
      'supplierId': supplierId,
      'supplierName': supplierName,
      'purchaseOrderId': poId,
      'poId': poId,
      'poNumber': (po['poNumber'] ?? '').toString(),
      'branchIds': branchIds,
      'receiptOperationId': receiptOperationId,
      'etaRating': etaRating,
      'qualityRating': qualityRating,
      'overallRating': overallRating,
      'review': review,
      'receivedAt': Timestamp.fromDate(receivedDate),
      if (expectedDeliveryDate is Timestamp ||
          expectedDeliveryDate is DateTime ||
          expectedDeliveryDate is String)
        'expectedDeliveryDate': expectedDeliveryDate is DateTime
            ? Timestamp.fromDate(expectedDeliveryDate)
            : expectedDeliveryDate,
      'receivedById': receivedById ?? '',
      'receivedByName': receivedByName ?? '',
      'createdAt': createdAt,
      'createdAtMs': createdAtMs,
    };
  }

  Map<String, dynamic> _supplierRatingAggregateUpdate(
    Map<String, dynamic> supplier,
    Map<String, dynamic> rating,
    Timestamp now,
  ) {
    final overall =
        _safeDouble(rating['overallRating']).clamp(1.0, 5.0).toDouble();
    final eta = _safeDouble(rating['etaRating']).clamp(1.0, 5.0).toDouble();
    final quality =
        _safeDouble(rating['qualityRating']).clamp(1.0, 5.0).toDouble();
    var oldCount = _safeInt(supplier['ratingCount']);
    var oldOverallAvg = _safeDouble(supplier['ratingAvg']);
    var oldEtaAvg = _safeDouble(supplier['etaRatingAvg']);
    var oldQualityAvg = _safeDouble(supplier['qualityRatingAvg']);

    final newCount = oldCount + 1;
    final ratingAvg = ((oldOverallAvg * oldCount) + overall) / newCount;
    final etaRatingAvg = ((oldEtaAvg * oldCount) + eta) / newCount;
    final qualityRatingAvg = ((oldQualityAvg * oldCount) + quality) / newCount;

    return {
      'rating': ratingAvg.round().clamp(1, 5).toInt(),
      'ratingAvg': ratingAvg,
      'etaRatingAvg': etaRatingAvg,
      'qualityRatingAvg': qualityRatingAvg,
      'ratingCount': newCount,
      'lastRatedAt': now,
      'updatedAt': now,
    };
  }

  Future<void> directReceive({
    required List<String> branchIds,
    required String recordedBy,
    required List<Map<String, dynamic>> rows,
  }) async {
    final normalizedBranchIds = _normalizeBranchIds(branchIds);
    final targetBranch = InventoryBranchQueryHelper.requireSingleBranchId(
      normalizedBranchIds,
      action: 'receiving supplier stock',
    );
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'purchase_order.direct_receive',
        branchIds: [targetBranch],
        createdBy: recordedBy,
        description: 'Direct supplier receiving',
        idempotencyKey:
            'direct_receive_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'branchIds': [targetBranch],
          'recordedBy': recordedBy,
          'rows': rows,
        },
      );
      return;
    }
    final operationTime = DateTime.now();
    final operationTs = Timestamp.fromDate(operationTime);
    final directReceiveId =
        'direct_receive_${operationTime.millisecondsSinceEpoch}';
    final directCostChangedIngredientIds = <String>{};
    await _db.runTransaction((tx) async {
      final normalizedRows = <Map<String, dynamic>>[];
      final ingredientRefs =
          <String, DocumentReference<Map<String, dynamic>>>{};
      for (final row in rows) {
        final ingredientId = (row['ingredientId'] ?? '').toString().trim();
        if (ingredientId.isEmpty) continue;
        final qty = _safeDouble(row['receivedQty']);
        if (!qty.isFinite || qty <= 0) continue;
        normalizedRows.add({
          ...row,
          'ingredientId': ingredientId,
          'receivedQty': qty,
        });
        ingredientRefs.putIfAbsent(
          ingredientId,
          () => _ingredientsCol.doc(ingredientId),
        );
      }
      final ingredientSnaps =
          <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final entry in ingredientRefs.entries) {
        ingredientSnaps[entry.key] = await tx.get(entry.value);
      }

      final payableGroups = <String, Map<String, dynamic>>{};
      var rowIndex = 0;
      for (final row in normalizedRows) {
        rowIndex += 1;
        final ingredientId = (row['ingredientId'] ?? '').toString();
        if (ingredientId.isEmpty) continue;
        final qty = _safeDouble(row['receivedQty']);
        final unitCost = _safeDouble(row['unitCost']);
        if (qty <= 0) continue;

        final ingRef = _ingredientsCol.doc(ingredientId);
        final ingSnap = ingredientSnaps[ingredientId];
        if (ingSnap == null) continue;
        if (!ingSnap.exists) continue;
        final ing = ingSnap.data()!;
        final stockUnit = UnitUtils.normalize(ing['unit']?.toString());
        final purchaseUnit =
            UnitUtils.normalize((row['unit'] ?? stockUnit).toString());
        final conversion = UnitUtils.conversionFactorToStockUnit(
          purchaseUnit: purchaseUnit,
          stockUnit: stockUnit,
        );
        if (conversion == null) {
          throw Exception(
            'Cannot receive ${row['ingredientName'] ?? ingredientId}: unit "$purchaseUnit" is incompatible with inventory unit "$stockUnit".',
          );
        }
        final stockQty = qty * conversion;
        final stockUnitCost = conversion > 0 ? (unitCost / conversion) : unitCost;
        final branchStocks = ing['branchStocks'] as Map<String, dynamic>? ?? {};
        final current = (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;
        final newStock = current + stockQty;
        final shelfLifeDays = _safeInt(ing['shelfLifeDays']);
        final expiryDate = PerishableBatchUtils.expiryFromShelfLife(
          receivedAt: operationTime,
          shelfLifeDays: shelfLifeDays,
        );
        var batchAllocations = <Map<String, dynamic>>[];
        final currentCost = (ing['costPerUnit'] as num?)?.toDouble() ?? 0.0;
        if (stockUnitCost > 0 && (currentCost - stockUnitCost).abs() > 0.0001) {
          directCostChangedIngredientIds.add(ingredientId);
        }

        final updates = <String, dynamic>{
          'branchStocks.$targetBranch': newStock,
          'costPerUnit': stockUnitCost > 0 ? stockUnitCost : (ing['costPerUnit'] ?? 0),
          'updatedAt': operationTs,
        };

        if (ing['isPerishable'] == true) {
          final mutation = PerishableBatchUtils.addBatch(
            PerishableBatchUtils.batchesForBranch(ing, targetBranch),
            quantity: stockQty,
            branchId: targetBranch,
            unit: stockUnit,
            costPerUnit: stockUnitCost,
            receivedAt: operationTime,
            sourceType: 'direct_receive',
            sourceId: directReceiveId,
            expiryDate: expiryDate,
            shelfLifeDaysSnapshot: shelfLifeDays > 0 ? shelfLifeDays : null,
            batchId: '${directReceiveId}_${rowIndex}_$ingredientId',
          );
          batchAllocations = mutation.allocations;
          updates['branchExpiryBatches.$targetBranch'] = mutation.batches;
        } else {
          updates['expiryDate'] = expiryDate != null
              ? Timestamp.fromDate(expiryDate)
              : ing['expiryDate'];
        }

        tx.update(ingRef, updates);

        final supplierId = (row['supplierId'] ?? '').toString().trim();
        final supplierName =
            (row['supplierName'] ?? row['vendorName'] ?? '').toString().trim();
        final lineTotal = qty * unitCost;
        final hasFinancialSupplier =
            supplierId.isNotEmpty && supplierName.isNotEmpty && lineTotal > 0;

        final movRef = _movementsCol.doc();
        tx.set(movRef, {
          'branchIds': [targetBranch],
          'ingredientId': ingredientId,
          'ingredientName': (row['ingredientName'] ?? '').toString(),
          'movementType': 'receiving',
          'operationId':
              'direct_receive_${operationTime.millisecondsSinceEpoch}_${rowIndex}_$ingredientId',
          'sourceType': 'direct_receive',
          'sourceScreen': 'procurement_direct_receive',
          'quantity': stockQty,
          'unit': stockUnit,
          'unitCost': stockUnitCost,
          'purchaseQuantity': qty,
          'purchaseUnit': purchaseUnit,
          'purchaseUnitCost': unitCost,
          'balanceBefore': current,
          'balanceAfter': newStock,
          'reason': 'Direct receiving',
          'recordedBy': recordedBy,
          'createdAt': operationTs,
          'financialLinkStatus':
              hasFinancialSupplier ? 'linked_payable' : 'unlinked',
          if (!hasFinancialSupplier)
            'financialWarning':
                'Direct receiving has no supplier payable because supplier or unit cost was missing.',
          if (hasFinancialSupplier) 'linkedDirectReceiveId': directReceiveId,
          if (hasFinancialSupplier) 'supplierId': supplierId,
          if (hasFinancialSupplier) 'supplierName': supplierName,
          if (hasFinancialSupplier) 'unitCost': unitCost,
          if (hasFinancialSupplier) 'lineTotal': lineTotal,
          if (batchAllocations.isNotEmpty) 'batchAllocations': batchAllocations,
        });

        if (hasFinancialSupplier) {
          final group = payableGroups.putIfAbsent(supplierId, () {
            return {
              'directReceiveId': directReceiveId,
              'supplierId': supplierId,
              'supplierName': supplierName,
              'amount': 0.0,
              'lines': <Map<String, dynamic>>[],
            };
          });
          group['amount'] = _safeDouble(group['amount']) + lineTotal;
          (group['lines'] as List<Map<String, dynamic>>).add({
            'ingredientId': ingredientId,
            'ingredientName': (row['ingredientName'] ?? '').toString(),
            'quantity': qty,
            'unit': purchaseUnit,
            'stockQuantity': stockQty,
            'stockUnit': stockUnit,
            'unitCost': unitCost,
            'lineTotal': lineTotal,
          });
        }
      }

      var groupIndex = 0;
      for (final group in payableGroups.values) {
        final amount = _safeDouble(group['amount']);
        if (amount <= 0) continue;
        final supplierId = group['supplierId'].toString();
        final supplierName = group['supplierName'].toString();
        final directReceiveId = group['directReceiveId'].toString();
        final expenseRef = _db.collection(AppConstants.collectionExpenses).doc(
              '${directReceiveId}_${_safeDocSegment(supplierId)}_${groupIndex++}',
            );
        tx.set(expenseRef, {
          'title': 'Direct Supplier Receiving - $supplierName',
          'description':
              'Auto-created supplier payable for direct stock receiving.',
          'category': 'supplies',
          'frequency': 'oneTime',
          'amount': amount,
          'status': 'active',
          'startDate': operationTs,
          'nextDueDate': operationTs,
          'lastPaidDate': null,
          'branchIds': [targetBranch],
          'createdBy': recordedBy,
          'createdByName': recordedBy,
          'createdAt': operationTs,
          'updatedAt': operationTs,
          'paymentHistory': <Map<String, dynamic>>[],
          'vendorName': supplierName,
          'tags': ['supplier', 'direct_receive'],
          'isRecurring': false,
          'sourceType': 'direct_receive',
          'payableSource': 'procurement',
          'payableStatus': 'payable',
          'linkedDirectReceiveId': directReceiveId,
          'supplierId': supplierId,
          'supplierName': supplierName,
          'purchaseOrderLines': group['lines'],
          'paidAmount': 0.0,
          'balanceDue': amount,
          'syncedAt': operationTs,
        });
      }
    });

    for (final ingId in directCostChangedIngredientIds) {
      unawaited(
        RecipeService()
            .recalculateCosts(targetIngredientId: ingId)
            .catchError((e) {
          debugPrint('⚠️ [DirectReceive] Cost recalc failed for $ingId: $e');
          return 0;
        }),
      );
    }
  }

  static String _safeDocSegment(String value) {
    final safe = value
        .trim()
        .replaceAll(RegExp(r'[/\\.#$\[\]]'), '_')
        .replaceAll(RegExp(r'\s+'), '_');
    return safe.isEmpty ? 'unknown' : safe;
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

class _ApprovalPlan {
  final Map<String, _ApprovalSupplierGroup> groups;

  const _ApprovalPlan({required this.groups});
}

class _ApprovalSupplierGroup {
  final String supplierId;
  final String supplierName;
  final String paymentTerms;
  final List<Map<String, dynamic>> lines = [];

  _ApprovalSupplierGroup({
    required this.supplierId,
    required this.supplierName,
    required this.paymentTerms,
  });

  double get totalAmount => lines.fold<double>(
        0.0,
        (total, line) {
          final raw = line['lineTotal'];
          if (raw is num) return total + raw.toDouble();
          return total + (double.tryParse(raw?.toString() ?? '') ?? 0.0);
        },
      );
}

class _PaymentTermInfo {
  final String label;
  final String type;
  final int days;

  const _PaymentTermInfo({
    required this.label,
    required this.type,
    required this.days,
  });
}
