import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import '../../Models/inventory/supplier.dart';
import '../../Screens/core/ConnectionUtils.dart';
import 'central_kitchen_service.dart';
import 'inventory_service.dart';
import 'offline_inventory_queue.dart';
import 'production_service.dart';
import 'purchase_order_service.dart';
import 'replenishment_service.dart';
import 'waste_service.dart';
import '../ingredients/ingredient_service.dart';
import '../ingredients/recipe_service.dart';
import '../../utils/safe_firestore_value.dart';
import 'inventory_feature_guard.dart';

class OfflineInventorySyncService extends ChangeNotifier {
  static const int _maxAttempts = 3;
  static const Duration _leaseDuration = Duration(minutes: 5);

  final FirebaseFirestore _db;
  final String _workerId;
  Timer? _debounce;
  bool _isReconciling = false;
  DateTime? _lastRunAt;
  int _lastSyncedCount = 0;
  int _lastFailedCount = 0;

  OfflineInventorySyncService({
    FirebaseFirestore? firestore,
    String? workerId,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _workerId = workerId ??
            'inv_worker_${DateTime.now().microsecondsSinceEpoch}';

  bool get isReconciling => _isReconciling;
  DateTime? get lastRunAt => _lastRunAt;
  int get lastSyncedCount => _lastSyncedCount;
  int get lastFailedCount => _lastFailedCount;

  void scheduleReconcile({
    required List<String> branchIds,
    required String performedBy,
  }) {
    final scope = OfflineInventoryQueue.normalizeBranchIds(branchIds);
    if (scope.isEmpty) return;

    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 4), () {
      reconcilePendingOperations(branchIds: scope, performedBy: performedBy);
    });
  }

  Future<void> reconcilePendingOperations({
    required List<String> branchIds,
    required String performedBy,
  }) async {
    if (_isReconciling) return;
    if (!await ConnectionUtils.hasInternetConnection()) return;

    _isReconciling = true;
    notifyListeners();

    var synced = 0;
    var failed = 0;
    try {
      final scope = OfflineInventoryQueue.normalizeBranchIds(branchIds);
      if (scope.isEmpty) return;
      final allowedBranches = scope.toSet();
      final col = _db.collection(OfflineInventoryQueue.collection);
      final fiveMinutesAgo =
          DateTime.now().subtract(_leaseDuration);

      // 1. Reclaim or quarantine stale processing leases per branch scope (INV-07)
      for (final chunk in _chunks(scope, 10)) {
        try {
          final staleProcessingSnap = await col
              .where('branchIds', arrayContainsAny: chunk)
              .where('status', isEqualTo: OfflineInventoryQueue.processing)
              .limit(50)
              .get();
          for (final doc in staleProcessingSnap.docs) {
            final procTime = SafeFirestoreValue.timestamp(
                doc.data()['leaseUntil'] ??
                    doc.data()['processingAt'] ??
                    doc.data()['updatedAt']);
            final leaseExpired = doc.data()['leaseUntil'] != null
                ? SafeFirestoreValue.timestamp(doc.data()['leaseUntil'])
                        ?.isBefore(DateTime.now()) ??
                    false
                : (procTime != null && procTime.isBefore(fiveMinutesAgo));
            if (!leaseExpired) continue;

            await _db.runTransaction<void>((tx) async {
              final fresh = await tx.get(doc.reference);
              if (!fresh.exists) return;
              final d = fresh.data() ?? const <String, dynamic>{};
              if (d['status'] != OfflineInventoryQueue.processing) return;
              final attempts = (d['attempts'] as num?)?.toInt() ?? 0;
              if (attempts >= _maxAttempts) {
                // Never blindly replay a job that repeatedly crashes mid-processing.
                tx.update(doc.reference, {
                  'status': OfflineInventoryQueue.needsReview,
                  'lastError':
                      'Processing lease expired after $attempts attempts; manual review required to avoid duplicate replay.',
                  'quarantinedAt': FieldValue.serverTimestamp(),
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              } else {
                tx.update(doc.reference, {
                  'status': OfflineInventoryQueue.pending,
                  'leaseOwner': null,
                  'leaseUntil': null,
                  'reclaimedAt': FieldValue.serverTimestamp(),
                  'reclaimReason': 'Stale processing lease expired (>5m)',
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              }
            });
          }
        } catch (staleErr) {
          debugPrint('⚠️ Stale processing check failed (continuing): $staleErr');
        }
      }

      // 2. Branch-scoped queries for pending records (INV-01 / list rule safety)
      final pendingById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      for (final chunk in _chunks(scope, 10)) {
        final snap = await col
            .where('branchIds', arrayContainsAny: chunk)
            .where('status', isEqualTo: OfflineInventoryQueue.pending)
            .limit(100)
            .get();
        for (final doc in snap.docs) {
          pendingById[doc.id] = doc;
        }
      }

      final docs = pendingById.values.toList()
        ..sort((a, b) {
          final da = SafeFirestoreValue.timestamp(a.data()['createdAt']) ??
              DateTime(0);
          final db = SafeFirestoreValue.timestamp(b.data()['createdAt']) ??
              DateTime(0);
          return da.compareTo(db);
        });

      for (final doc in docs) {
        final data = doc.data();
        final opBranches =
            OfflineInventoryQueue.normalizeBranchIds(data['branchIds'] ?? []);
        if (opBranches.isNotEmpty &&
            !opBranches.any(allowedBranches.contains)) {
          continue;
        }

        final ok = await _processOperation(
          doc.reference,
          data,
          performedBy: performedBy,
        );
        if (ok) {
          synced++;
        } else {
          failed++;
        }
      }
    } catch (e) {
      debugPrint('⚠️ Offline inventory reconcile failed: $e');
    } finally {
      _lastRunAt = DateTime.now();
      _lastSyncedCount = synced;
      _lastFailedCount = failed;
      _isReconciling = false;
      notifyListeners();
    }
  }

  Future<String> _claimOperationLease(
    DocumentReference<Map<String, dynamic>> ref, {
    required String performedBy,
  }) async {
    return _db.runTransaction<String>((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) return 'missing';
      final live = snap.data() ?? const <String, dynamic>{};
      final status = live['status']?.toString() ?? '';
      if (status == OfflineInventoryQueue.completed ||
          status == OfflineInventoryQueue.skippedFeatureDisabled) {
        return 'already_done';
      }
      if (status == OfflineInventoryQueue.needsReview) {
        return 'needs_review';
      }
      final now = DateTime.now();
      if (status == OfflineInventoryQueue.processing) {
        final leaseUntil = SafeFirestoreValue.timestamp(live['leaseUntil']);
        final owner = live['leaseOwner']?.toString() ?? '';
        if (owner != _workerId &&
            leaseUntil != null &&
            leaseUntil.isAfter(now)) {
          return 'already_claimed';
        }
      } else if (status != OfflineInventoryQueue.pending) {
        return 'not_pending';
      }

      final attempts = (live['attempts'] as num?)?.toInt() ?? 0;
      if (attempts >= _maxAttempts) {
        tx.update(ref, {
          'status': OfflineInventoryQueue.needsReview,
          'lastError': 'Exceeded max attempts ($attempts); review required.',
          'updatedAt': FieldValue.serverTimestamp(),
        });
        return 'needs_review';
      }

      final nowTs = Timestamp.fromDate(now);
      final leaseTs = Timestamp.fromDate(now.add(_leaseDuration));
      tx.update(ref, {
        'status': OfflineInventoryQueue.processing,
        'attempts': attempts + 1,
        'leaseOwner': _workerId,
        'leaseUntil': leaseTs,
        'processingAt': nowTs,
        'processingBy': performedBy,
        'updatedAt': nowTs,
        'lastError': null,
      });
      return 'claimed';
    });
  }

  Future<bool> _processOperation(
    DocumentReference<Map<String, dynamic>> ref,
    Map<String, dynamic> data, {
    required String performedBy,
  }) async {
    final attempts = (data['attempts'] as num?)?.toInt() ?? 0;
    final nextAttempt = attempts + 1;
    final now = Timestamp.fromDate(DateTime.now());
    final type = data['type']?.toString() ?? '';

    // 1. Check feature configuration before claiming lease (INV-02).
    // A confirmed disabled feature marks skipped_feature_disabled;
    // a transient config-unavailable error keeps the operation pending.
    final skip = await InventoryFeatureGuard.offlineSkipForType(type);
    if (skip != null) {
      if (skip.isTerminal) {
        await ref.update({
          'status': OfflineInventoryQueue.skippedFeatureDisabled,
          'skipReason': skip.reason,
          'skipMessage': skip.message,
          'skippedAt': now,
          'updatedAt': now,
          'lastError': null,
        });
        return true;
      }
      await ref.update({
        'status': OfflineInventoryQueue.pending,
        'lastError': skip.message,
        'skipReason': skip.reason,
        'updatedAt': now,
      });
      return false;
    }

    // 2. Atomically claim processing lease inside Firestore transaction (INV-07)
    final claimState = await _claimOperationLease(
      ref,
      performedBy: performedBy,
    );
    if (claimState != 'claimed') {
      return claimState == 'already_done';
    }

    try {
      final payload = _map(data['payload']);
      payload['_operationId'] = ref.id;
      await _applyOperation(type, payload);

      await ref.update({
        'status': OfflineInventoryQueue.completed,
        'leaseOwner': null,
        'leaseUntil': null,
        'completedAt': FieldValue.serverTimestamp(),
        'completedBy': performedBy,
        'updatedAt': FieldValue.serverTimestamp(),
        'lastError': null,
      });
      return true;
    } catch (e, stack) {
      debugPrint('⚠️ Offline inventory operation ${ref.id} failed: $e\n$stack');
      final shouldRetry = nextAttempt < _maxAttempts && _isRetryable(e);
      await ref.update({
        'status': shouldRetry
            ? OfflineInventoryQueue.pending
            : OfflineInventoryQueue.failed,
        'leaseOwner': null,
        'leaseUntil': null,
        'lastError': e.toString(),
        'failedAt': shouldRetry ? null : FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return false;
    }
  }

  static List<List<T>> _chunks<T>(List<T> items, int size) {
    final chunks = <List<T>>[];
    for (var i = 0; i < items.length; i += size) {
      chunks.add(items.sublist(i, i + size > items.length ? items.length : i + size));
    }
    return chunks;
  }

  Future<bool> retryFailedOperation({
    required String operationId,
    required String performedBy,
  }) async {
    final ref =
        _db.collection(OfflineInventoryQueue.collection).doc(operationId);
    final snap = await ref.get();
    if (!snap.exists) return false;
    final data = snap.data()!;
    await ref.update({
      'status': OfflineInventoryQueue.pending,
      'attempts': 0,
      'lastError': null,
      'retriedBy': performedBy,
      'retriedAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    return await _processOperation(ref, data, performedBy: performedBy);
  }

  Future<void> _applyOperation(
    String type,
    Map<String, dynamic> payload,
  ) async {
    switch (type) {
      case 'inventory.manual_adjust_stock':
        await InventoryService().manualAdjustStock(
          ingredientId: _str(payload['ingredientId']),
          branchIds: _stringList(payload['branchIds']),
          delta: _double(payload['delta'], allowNegative: true),
          reason: _str(payload['reason']),
          recordedBy: _str(payload['recordedBy']),
          recordedByName: _optionalStr(payload['recordedByName']),
          recordedByEmail: _optionalStr(payload['recordedByEmail']),
          recordedByUid: _optionalStr(payload['recordedByUid']),
          note: _optionalStr(payload['note']),
        );
        return;
      case 'inventory.apply_stocktake':
        await InventoryService().applyStocktake(
          stocktakeIdOverride: _optionalStr(payload['stocktakeId']),
          branchIds: _stringList(payload['branchIds']),
          recordedBy: _str(payload['recordedBy']),
          recordedByName: _optionalStr(payload['recordedByName']),
          recordedByEmail: _optionalStr(payload['recordedByEmail']),
          recordedByUid: _optionalStr(payload['recordedByUid']),
          actualCounts: _doubleMap(payload['actualCounts']),
          reasons: _stringMap(payload['reasons']),
          notes: _stringMap(payload['notes']),
        );
        return;
      case 'inventory.approve_stocktake':
        await InventoryService().approveStocktake(
          _str(payload['stocktakeId']),
          _str(payload['approvedBy']),
          approvedByName: _optionalStr(payload['approvedByName']),
          approvedByEmail: _optionalStr(payload['approvedByEmail']),
          approvedByUid: _optionalStr(payload['approvedByUid']),
        );
        return;
      case 'inventory.reject_stocktake':
        await InventoryService().rejectStocktake(
          _str(payload['stocktakeId']),
          _str(payload['rejectedBy']),
          _str(payload['reason']),
          rejectedByName: _optionalStr(payload['rejectedByName']),
          rejectedByEmail: _optionalStr(payload['rejectedByEmail']),
          rejectedByUid: _optionalStr(payload['rejectedByUid']),
        );
        return;
      case 'inventory.deduct_order':
        await InventoryService().deductForOrder(
          orderId: _str(payload['orderId']),
          branchIds: _stringList(payload['branchIds']),
          recordedBy: _str(payload['recordedBy']),
        );
        return;
      case 'inventory.restore_order':
        await InventoryService().restoreForOrder(
          orderId: _str(payload['orderId']),
          branchIds: _stringList(payload['branchIds']),
          recordedBy: _str(payload['recordedBy']),
        );
        return;
      case 'ingredient.add':
        await IngredientService().addIngredient(
          IngredientModel.fromMap(_str(payload['id']), _map(payload['data'])),
          recordedBy: _optionalStr(payload['recordedBy']),
          recordedByName: _optionalStr(payload['recordedByName']),
          recordedByEmail: _optionalStr(payload['recordedByEmail']),
          recordedByUid: _optionalStr(payload['recordedByUid']),
        );
        return;
      case 'ingredient.update':
        await IngredientService().updateIngredient(
          IngredientModel.fromMap(_str(payload['id']), _map(payload['data'])),
          _stringList(payload['previousSupplierIds']),
          recordedBy: _optionalStr(payload['recordedBy']),
          recordedByName: _optionalStr(payload['recordedByName']),
          recordedByEmail: _optionalStr(payload['recordedByEmail']),
          recordedByUid: _optionalStr(payload['recordedByUid']),
        );
        return;
      case 'ingredient.delete':
        await IngredientService().deleteIngredient(
          _str(payload['id']),
          _stringList(payload['supplierIds']),
        );
        return;
      case 'ingredient.adjust_stock':
        await IngredientService().adjustStock(
          ingredientId: _str(payload['ingredientId']),
          branchIds: _stringList(payload['branchIds']),
          delta: _double(payload['delta'], allowNegative: true),
          movementType: _str(payload['movementType']),
          recordedBy: _str(payload['recordedBy']),
          recordedByName: _optionalStr(payload['recordedByName']),
          recordedByEmail: _optionalStr(payload['recordedByEmail']),
          recordedByUid: _optionalStr(payload['recordedByUid']),
          referenceId: _optionalStr(payload['referenceId']),
          reason: _optionalStr(payload['reason']),
          expiryDate: _dateOrNull(payload['expiryDate']),
        );
        return;
      case 'recipe.add':
        await RecipeService().addRecipe(
          RecipeModel.fromMap(_str(payload['id']), _map(payload['data'])),
        );
        return;
      case 'recipe.update':
        await RecipeService().updateRecipe(
          RecipeModel.fromMap(_str(payload['id']), _map(payload['data'])),
          previousLinkedMenuItemId:
              _optionalStr(payload['previousLinkedMenuItemId']),
        );
        return;
      case 'recipe.delete':
        await RecipeService().deleteRecipe(_str(payload['id']));
        return;
      case 'supplier.save':
        await PurchaseOrderService().saveSupplier(
          Supplier.fromMap(_str(payload['id']), _map(payload['data'])),
        );
        return;
      case 'purchase_order.create':
        await PurchaseOrderService().createPurchaseOrder(
          branchIds: _stringList(payload['branchIds']),
          data: _map(payload['data']),
          userId: _optionalStr(payload['userId']),
          userName: _optionalStr(payload['userName']),
        );
        return;
      case 'purchase_request.approve':
        await PurchaseOrderService().approvePurchaseRequest(
          id: _str(payload['id']),
          userId: _optionalStr(payload['userId']),
          userName: _optionalStr(payload['userName']),
        );
        return;
      case 'purchase_request.reject':
        await PurchaseOrderService().rejectPurchaseRequest(
          id: _str(payload['id']),
          userId: _optionalStr(payload['userId']),
          userName: _optionalStr(payload['userName']),
          reason: _str(payload['reason']),
        );
        return;
      case 'purchase_order.update':
        await PurchaseOrderService().updatePurchaseOrder(
          id: _str(payload['id']),
          updates: _map(payload['updates']),
          userId: _optionalStr(payload['userId']),
          userName: _optionalStr(payload['userName']),
        );
        return;
      case 'purchase_order.delete':
        await PurchaseOrderService().deletePurchaseOrder(
          id: _str(payload['id']),
          userId: _optionalStr(payload['userId']),
          userName: _optionalStr(payload['userName']),
        );
        return;
      case 'purchase_order.receive':
        await PurchaseOrderService().receivePurchaseOrder(
          poId: _str(payload['poId']),
          userId: _optionalStr(payload['userId']),
          userName: _optionalStr(payload['userName']),
          receivedDate: _date(payload['receivedDate']),
          receivedItems: _mapList(payload['receivedItems']),
          fullReceipt: payload['fullReceipt'] == true,
          notes: _optionalStr(payload['notes']),
          supplierRating: payload['supplierRating'] is Map
              ? _map(payload['supplierRating'])
              : null,
          receiptOperationId: _optionalStr(payload['receiptOperationId']),
          photoUrl: _optionalStr(payload['photoUrl']),
        );
        return;
      case 'purchase_order.direct_receive':
        await PurchaseOrderService().directReceive(
          branchIds: _stringList(payload['branchIds']),
          recordedBy: _str(payload['recordedBy']),
          rows: _mapList(payload['rows']),
        );
        return;
      case 'central_kitchen.create_transfer':
        await CentralKitchenService().createTransfer(
          sourceBranchId: _str(payload['sourceBranchId']),
          sourceBranchName: _str(payload['sourceBranchName']),
          destinationBranchId: _str(payload['destinationBranchId']),
          destinationBranchName: _str(payload['destinationBranchName']),
          transferType: _str(payload['transferType']),
          items: _mapList(payload['items']),
          createdBy: _str(payload['createdBy']),
          notes: _optionalStr(payload['notes']),
          operationId: _optionalStr(payload['operationId']),
        );
        return;
      case 'central_kitchen.approve_dispatch':
        await CentralKitchenService().approveAndDispatch(
          transferId: _str(payload['transferId']),
          approvedBy: _str(payload['approvedBy']),
          operationId: _optionalStr(payload['operationId']),
        );
        return;
      case 'central_kitchen.receive':
        await CentralKitchenService().receiveTransfer(
          transferId: _str(payload['transferId']),
          receivedBy: _str(payload['receivedBy']),
          notes: _optionalStr(payload['notes']),
          receivedItems: payload['receivedItems'] is List
              ? _mapList(payload['receivedItems'])
              : null,
          operationId: _optionalStr(payload['operationId']),
        );
        return;
      case 'central_kitchen.cancel':
        await CentralKitchenService().cancelTransfer(
          transferId: _str(payload['transferId']),
          cancelledBy: _str(payload['cancelledBy']),
          reason: _optionalStr(payload['reason']),
          operationId: _optionalStr(payload['operationId']),
        );
        return;
      case 'central_kitchen.branch_request':
        await CentralKitchenService().createBranchRequest(
          requestingBranchId: _str(payload['requestingBranchId']),
          requestingBranchName: _str(payload['requestingBranchName']),
          centralKitchenId: _str(payload['centralKitchenId']),
          centralKitchenName: _str(payload['centralKitchenName']),
          items: _mapList(payload['items']),
          requestedBy: _str(payload['requestedBy']),
          notes: _optionalStr(payload['notes']),
        );
        return;
      case 'waste.add':
        await WasteService().addWasteEntry(
          branchIds: _stringList(payload['branchIds']),
          itemType: _str(payload['itemType']),
          itemId: _str(payload['itemId']),
          itemName: _str(payload['itemName']),
          unit: _str(payload['unit']),
          quantity: _double(payload['quantity']),
          reason: _str(payload['reason']),
          reasonNote: _optionalStr(payload['reasonNote']),
          estimatedLoss: _double(payload['estimatedLoss']),
          wasteDate: _date(payload['wasteDate']),
          recordedBy: _str(payload['recordedBy']),
          notes: _optionalStr(payload['notes']),
          photoUrls: _stringList(payload['photoUrls']),
        );
        return;
      case 'waste.delete':
        await WasteService().deleteWasteEntry(
          _str(payload['wasteEntryId']),
          deletedBy: _optionalStr(payload['deletedBy']),
        );
        return;
      case 'production.create_batch':
        await ProductionService().createBatch(
          branchId: _primaryBranchId(payload),
          branchName: _str(payload['branchName']),
          inputs: _mapList(payload['inputs']),
          outputs: _mapList(payload['outputs']),
          createdBy: _str(payload['createdBy']),
          productionDate: _date(payload['productionDate']),
          expectedYield: _double(payload['expectedYield']),
          notes: _optionalStr(payload['notes']),
        );
        return;
      case 'production.start':
        await ProductionService().startProduction(
          batchId: _str(payload['batchId']),
          startedBy: _str(payload['startedBy']),
        );
        return;
      case 'production.complete':
        await ProductionService().completeProduction(
          batchId: _str(payload['batchId']),
          completedBy: _str(payload['completedBy']),
          actualInputs: _mapList(payload['actualInputs']),
          actualOutputs: _mapList(payload['actualOutputs']),
          actualYield: _double(payload['actualYield']),
        );
        return;
      case 'production.cancel':
        await ProductionService().cancelBatch(
          batchId: _str(payload['batchId']),
          cancelledBy: _str(payload['cancelledBy']),
          reason: _optionalStr(payload['reason']),
        );
        return;
      case 'replenishment.create_branch_order':
        await ReplenishmentService().createBranchOrder(
          branchId: _primaryBranchId(payload),
          branchName: _str(payload['branchName']),
          targetSourceId: _str(payload['targetSourceId']),
          targetSourceName: _str(payload['targetSourceName']),
          items: _mapList(payload['items']),
          createdBy: _str(payload['createdBy']),
          notes: _optionalStr(payload['notes']),
        );
        return;
      case 'replenishment.submit_branch_order':
        await ReplenishmentService().submitBranchOrder(
          orderId: _str(payload['orderId']),
          submittedBy: _str(payload['submittedBy']),
        );
        return;
      case 'replenishment.approve_branch_order':
        await ReplenishmentService().approveBranchOrder(
          orderId: _str(payload['orderId']),
          approvedBy: _str(payload['approvedBy']),
        );
        return;
      case 'replenishment.reject_branch_order':
        await ReplenishmentService().rejectBranchOrder(
          orderId: _str(payload['orderId']),
          rejectedBy: _str(payload['rejectedBy']),
          reason: _optionalStr(payload['reason']),
        );
        return;
      case 'replenishment.fulfill_branch_order':
        await ReplenishmentService().fulfillBranchOrder(
          orderId: _str(payload['orderId']),
          transferId: _str(payload['transferId']),
        );
        return;
      case 'replenishment.update_par_level':
        await ReplenishmentService().updateParLevel(
          ingredientId: _str(payload['ingredientId']),
          branchId: _primaryBranchId(payload),
          parLevel: _double(payload['parLevel']),
        );
        return;
      case 'replenishment.batch_update_par_levels':
        await ReplenishmentService().batchUpdateParLevels(
          branchId: _primaryBranchId(payload),
          parLevels: _doubleMap(payload['parLevels']),
        );
        return;
      default:
        throw Exception('Unknown offline inventory operation: $type');
    }
  }

  bool _isRetryable(Object error) {
    if (error is FirebaseException) {
      return const {
        'aborted',
        'cancelled',
        'deadline-exceeded',
        'internal',
        'resource-exhausted',
        'unavailable',
        'unknown',
      }.contains(error.code);
    }
    return ConnectionUtils.isOfflineError(error) ||
        error.toString().toLowerCase().contains('network');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }
}

Map<String, dynamic> _map(dynamic value) {
  if (value is Map<String, dynamic>) return Map<String, dynamic>.from(value);
  if (value is Map) return value.map((k, v) => MapEntry(k.toString(), v));
  return <String, dynamic>{};
}

List<Map<String, dynamic>> _mapList(dynamic value) {
  if (value is! Iterable) return <Map<String, dynamic>>[];
  return value.whereType<Map>().map((e) => _map(e)).toList();
}

Map<String, double> _doubleMap(dynamic value) {
  final result = <String, double>{};
  if (value is Map) {
    value.forEach((key, child) {
      final id = key.toString().trim();
      if (id.isNotEmpty) result[id] = _double(child, allowNegative: true);
    });
  }
  return result;
}

Map<String, String> _stringMap(dynamic value) {
  final result = <String, String>{};
  if (value is Map) {
    value.forEach((key, child) {
      final id = key.toString().trim();
      final text = child?.toString() ?? '';
      if (id.isNotEmpty) result[id] = text;
    });
  }
  return result;
}

List<String> _stringList(dynamic value) {
  if (value is Iterable) {
    return value
        .map((id) => id.toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
  }
  final single = value?.toString().trim() ?? '';
  return single.isEmpty ? <String>[] : <String>[single];
}

String _primaryBranchId(Map<String, dynamic> payload) {
  final branchIds = _stringList(payload['branchIds']);
  return branchIds.isEmpty ? '' : branchIds.first;
}

String _str(dynamic value) => value?.toString() ?? '';

String? _optionalStr(dynamic value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

double _double(dynamic value, {bool allowNegative = false}) {
  double parsed;
  if (value is num) {
    parsed = value.toDouble();
  } else if (value is String) {
    final strVal = value.replaceAll(',', '').trim();
    if (strVal.isEmpty) {
      parsed = 0.0;
    } else {
      final val = double.tryParse(strVal);
      if (val == null) {
        throw FormatException('Invalid number format: "$value"');
      }
      parsed = val;
    }
  } else {
    parsed = 0.0;
  }
  if (!parsed.isFinite) return 0.0;
  if (!allowNegative && parsed < 0) return 0.0;
  return parsed;
}

DateTime _date(dynamic value) {
  return _dateOrNull(value) ?? DateTime.now();
}

DateTime? _dateOrNull(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}
