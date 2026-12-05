import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../inventory/inventory_service.dart';
import 'offline_pos_storage_queue.dart';
import 'pos_deduplication_service.dart';
import 'pos_firestore_mutation_service.dart';
import 'pos_order_lifecycle.dart';
import 'pos_register_service.dart';

class OfflinePosSyncService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final InventoryService _inventoryService = InventoryService();
  final PosRegisterService _registerService = PosRegisterService();
  Timer? _debounce;
  bool _isReconciling = false;
  DateTime? _lastRunAt;
  int _lastSyncedCount = 0;

  bool get isReconciling => _isReconciling;
  DateTime? get lastRunAt => _lastRunAt;
  int get lastSyncedCount => _lastSyncedCount;

  void scheduleReconcile({
    required List<String> branchIds,
    required String performedBy,
  }) {
    final scope = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (scope.isEmpty) return;

    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 3), () {
      reconcilePendingOrders(branchIds: scope, performedBy: performedBy);
    });
  }

  Future<void> reconcilePendingOrders({
    required List<String> branchIds,
    required String performedBy,
  }) async {
    if (_isReconciling) return;
    _isReconciling = true;
    notifyListeners();

    var synced = 0;
    final branchesToRecompute = <String>{};
    try {
      final allowedBranches = branchIds.toSet();

      final operationSnap = await _db
          .collection(PosFirestoreMutationService.operationsCollection)
          .where('syncStatus', isEqualTo: 'pending')
          .limit(500)
          .get();
      final operations = operationSnap.docs.where((doc) {
        final opBranches = _stringList(doc.data()['branchIds']);
        return opBranches.isNotEmpty &&
            opBranches.any(allowedBranches.contains);
      }).toList()
        ..sort((a, b) =>
            _operationSortMs(a.data()).compareTo(_operationSortMs(b.data())));

      for (final operation in operations) {
        try {
          final opBranches = _stringList(operation.data()['branchIds'])
              .where(allowedBranches.contains);
          branchesToRecompute.addAll(opBranches);

          await _reconcileOperation(
            operationRef: operation.reference,
            operationData: operation.data(),
            allowedBranches: allowedBranches,
            performedBy: performedBy,
          );
          synced++;
          // Rate-limiting throttle: 150ms delay protects against Firestore write contention
          await Future.delayed(const Duration(milliseconds: 150));
        } catch (error) {
          await _markOperationFailed(operation.reference, error);
          debugPrint(
              'Offline POS operation reconcile skipped ${operation.id}: $error');
        }
      }

      synced += await _reconcileLegacyPendingOrders(
        allowedBranches: allowedBranches,
        performedBy: performedBy,
      );

      // Reconcile disk-persisted vault orders with duplicate detection
      synced += await _reconcileVaultOrders(
        allowedBranches: allowedBranches,
        performedBy: performedBy,
      );

      // QUOTA SHIELD: Recompute register totals ONLY ONCE after the entire queue drains,
      // avoiding up to 500,000 redundant order queries in large offline batches.
      if (branchesToRecompute.isNotEmpty) {
        await _recomputeRegisterTotals(branchesToRecompute);
      }
    } catch (error) {
      debugPrint('Offline POS reconcile failed: $error');
    } finally {
      _lastRunAt = DateTime.now();
      _lastSyncedCount = synced;
      _isReconciling = false;
      notifyListeners();
    }
  }

  Future<int> _reconcileVaultOrders({
    required Set<String> allowedBranches,
    required String performedBy,
  }) async {
    var cleaned = 0;
    try {
      final vaultOrders = await OfflinePosStorageQueue.getPendingOrders();
      for (final queued in vaultOrders) {
        if (!allowedBranches.contains(queued.branchId)) continue;

        final check =
            await PosDeduplicationService.instance.checkOrderCollision(queued);
        if (check.isAlreadyUploaded) {
          // Idempotent duplicate: already on server, safe to prune from disk
          await OfflinePosStorageQueue.removeOrder(queued.localVaultId);
          cleaned++;
          continue;
        }

        // Cashier manual verification: orders are held in the vault so the cashier
        // explicitly verifies and confirms each ticket via the recovery popup.
        debugPrint(
            '📋 [OfflinePosSyncService] Holding vault order ${queued.localVaultId} for cashier manual verification.');
      }
    } catch (e) {
      debugPrint('⚠️ [OfflinePosSyncService] Error in vault reconcile: $e');
    }
    return cleaned;
  }

  Future<int> _reconcileLegacyPendingOrders({
    required Set<String> allowedBranches,
    required String performedBy,
  }) async {
    var synced = 0;
    final needsNumberSnap = await _db
        .collection(AppConstants.collectionOrders)
        .where('requiresOrderNumberReconciliation', isEqualTo: true)
        .limit(200)
        .get();

    for (final doc in needsNumberSnap.docs) {
      final data = doc.data();
      final orderBranchIds = _stringList(data['branchIds']);
      if (orderBranchIds.isEmpty ||
          !orderBranchIds.any(allowedBranches.contains)) {
        continue;
      }
      try {
        await _assignOrderNumber(
          orderRef: doc.reference,
          branchId: orderBranchIds.first,
          performedBy: performedBy,
        );
        await _reconcileTableForOrder(doc.reference, performedBy);
        await _deductInventoryIfReady(doc.reference, performedBy);
        synced++;
      } catch (error) {
        debugPrint('Offline POS order reconcile skipped ${doc.id}: $error');
      }
    }

    final pendingSnap = await _db
        .collection(AppConstants.collectionOrders)
        .where('offlineSyncStatus', isEqualTo: 'pending_upload')
        .limit(50)
        .get();
    for (final doc in pendingSnap.docs) {
      final data = doc.data();
      if (data['requiresOrderNumberReconciliation'] == true) continue;
      final orderBranchIds = _stringList(data['branchIds']);
      if (orderBranchIds.isEmpty ||
          !orderBranchIds.any(allowedBranches.contains)) {
        continue;
      }
      try {
        await _reconcileTableForOrder(doc.reference, performedBy);
        await _deductInventoryIfReady(doc.reference, performedBy);
        await doc.reference.update({
          'offlineSyncStatus': 'synced',
          'offlineSyncedAt': FieldValue.serverTimestamp(),
          'offlineSyncedBy': performedBy,
        });
        synced++;
      } catch (error) {
        debugPrint('Offline POS sync marker skipped ${doc.id}: $error');
      }
    }
    return synced;
  }

  Future<void> _reconcileOperation({
    required DocumentReference<Map<String, dynamic>> operationRef,
    required Map<String, dynamic> operationData,
    required Set<String> allowedBranches,
    required String performedBy,
  }) async {
    final type = operationData['type']?.toString() ?? 'unknown';
    final branchIds = _stringList(operationData['branchIds'])
        .where(allowedBranches.contains)
        .toList(growable: false);
    final orderIds = _stringList(operationData['orderIds']);
    if (branchIds.isEmpty) return;

    final conflictReason = await _conflictReasonForOperation(
      type: type,
      orderIds: orderIds,
    );
    if (conflictReason != null) {
      await _markOperationConflict(
        operationRef: operationRef,
        orderIds: orderIds,
        reason: conflictReason,
        performedBy: performedBy,
      );
      return;
    }

    for (final orderId in orderIds) {
      final orderRef =
          _db.collection(AppConstants.collectionOrders).doc(orderId);
      final snap = await orderRef.get();
      if (!snap.exists) continue;
      final data = snap.data() ?? <String, dynamic>{};
      final orderBranchIds = _stringList(data['branchIds']);
      final branchId =
          orderBranchIds.isNotEmpty ? orderBranchIds.first : branchIds.first;
      if ((type == 'order_create' || type == 'order_append') &&
          _needsOfficialOrderNumber(data)) {
        await _assignOrderNumber(
          orderRef: orderRef,
          branchId: branchId,
          performedBy: performedBy,
        );
      }
      await _reconcileTableForOrder(orderRef, performedBy);
      await _deductInventoryIfReady(orderRef, performedBy);
      await orderRef.update({
        'offlineSyncStatus': 'synced',
        'offlineUpdated': false,
        'offlineSyncedAt': FieldValue.serverTimestamp(),
        'offlineSyncedBy': performedBy,
      });
    }

    await operationRef.set({
      'syncStatus': 'synced',
      'status': 'synced',
      'conflictReason': FieldValue.delete(),
      'lastSyncAttemptAt': FieldValue.serverTimestamp(),
      'syncedAt': FieldValue.serverTimestamp(),
      'syncedBy': performedBy,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<String?> _conflictReasonForOperation({
    required String type,
    required List<String> orderIds,
  }) async {
    for (final orderId in orderIds) {
      final snap = await _db
          .collection(AppConstants.collectionOrders)
          .doc(orderId)
          .get();
      if (!snap.exists) return 'missing_order:$orderId';
      final data = snap.data() ?? <String, dynamic>{};
      if (data['posSyncConflict'] == true ||
          data['requiresManagerReview'] == true) {
        return 'order_already_flagged:$orderId';
      }
      if (type == 'payment_finalize') {
        if (!PosOrderLifecycle.isPaymentCaptured(data)) {
          return 'payment_not_captured:$orderId';
        }
        final total = PosOrderLifecycle.totalAmountFromData(data);
        final paid = PosOrderLifecycle.paidAmountFromData(data);
        final excess = paid - total;
        if (excess > 0.01) {
          final paymentMethod = data['paymentMethod']?.toString();
          final isCash = AppConstants.isCashPayment(paymentMethod);
          final tip = (data['tipAmount'] as num?)?.toDouble() ?? 0.0;
          if (!isCash && tip <= 0.0) {
            // If not cash and no explicit tip recorded, permit minor rounding errors (e.g., up to $2.00) 
            // or standard tips up to 30% of the bill, flagging only major card payment anomalies.
            final isAnomalousOverpayment = excess > 50.0 || (total > 0 && excess / total > 0.3);
            if (isAnomalousOverpayment) {
              return 'payment_over_applied:$orderId';
            }
          }
        }
      }
    }
    return null;
  }

  Future<void> _markOperationConflict({
    required DocumentReference<Map<String, dynamic>> operationRef,
    required List<String> orderIds,
    required String reason,
    required String performedBy,
  }) async {
    final batch = _db.batch();
    batch.set(
      operationRef,
      {
        'syncStatus': 'conflict',
        'status': 'conflict',
        'conflictReason': reason,
        'requiresManagerReview': true,
        'lastSyncAttemptAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
    for (final orderId in orderIds) {
      batch.set(
        _db.collection(AppConstants.collectionOrders).doc(orderId),
        {
          'posSyncConflict': true,
          'requiresManagerReview': true,
          'posSyncConflictReason': reason,
          'posSyncConflictAt': FieldValue.serverTimestamp(),
          'posSyncConflictBy': performedBy,
          'offlineSyncStatus': 'conflict',
        },
        SetOptions(merge: true),
      );
    }
    await batch.commit();
  }

  Future<void> _markOperationFailed(
    DocumentReference<Map<String, dynamic>> operationRef,
    Object error,
  ) async {
    await operationRef.set({
      'syncStatus': 'failed',
      'status': 'failed',
      'lastError': error.toString(),
      'retryCount': FieldValue.increment(1),
      'attempts': FieldValue.increment(1),
      'lastSyncAttemptAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> _assignOrderNumber({
    required DocumentReference<Map<String, dynamic>> orderRef,
    required String branchId,
    required String performedBy,
  }) {
    final counterRef =
        _db.collection(AppConstants.collectionOrderCounters).doc(branchId);

    return _db.runTransaction<void>((tx) async {
      final orderSnap = await tx.get(orderRef);
      if (!orderSnap.exists) return;
      final order = orderSnap.data() ?? <String, dynamic>{};
      if (!_needsOfficialOrderNumber(order)) {
        tx.update(orderRef, {
          'offlineSyncStatus': 'synced',
          'requiresOrderNumberReconciliation': false,
          'offlineSyncedAt': FieldValue.serverTimestamp(),
        });
        return;
      }

      final counterSnap = await tx.get(counterRef);
      final current = (counterSnap.data()?['counter'] as num?)?.toInt() ?? 0;
      final next = current + 1;
      tx.set(
          counterRef,
          {
            'counter': next,
            'lastUpdated': FieldValue.serverTimestamp(),
            'lastUpdatedBy': performedBy,
          },
          SetOptions(merge: true));
      tx.update(orderRef, {
        'orderNumber': next,
        'dailyOrderNumber': next.toString(),
        'offlineSyncStatus': 'synced',
        'requiresOrderNumberReconciliation': false,
        'offlineSyncedAt': FieldValue.serverTimestamp(),
        'offlineSyncedBy': performedBy,
      });
    });
  }

  Future<void> _reconcileTableForOrder(
    DocumentReference<Map<String, dynamic>> orderRef,
    String performedBy,
  ) async {
    final snap = await orderRef.get();
    if (!snap.exists) return;
    final data = snap.data() ?? <String, dynamic>{};
    if (!AppConstants.isDineInOrder(
      data['Order_type']?.toString() ?? data['orderType']?.toString(),
    )) {
      return;
    }
    final branchIds = _stringList(data['branchIds']);
    final branchId = branchIds.isNotEmpty
        ? branchIds.first
        : data['branchId']?.toString().trim() ?? '';
    final tableId = data['tableId']?.toString().trim() ?? '';
    if (branchId.isEmpty || tableId.isEmpty) return;

    final tableName =
        data['tableName']?.toString() ?? data['tableNumber']?.toString();
    final activeSnap = await _db
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContains: branchId)
        .where('Order_type', isEqualTo: AppConstants.orderTypeDineIn)
        .where('tableId', isEqualTo: tableId)
        .limit(100)
        .get();
    final active = activeSnap.docs.where((doc) {
      return PosOrderLifecycle.isActiveDineInTableOccupant(
        doc.data(),
        tableId: tableId,
        tableName: tableName,
      );
    }).toList(growable: false);

    final branchRef =
        _db.collection(AppConstants.collectionBranch).doc(branchId);
    final branchSnap = await branchRef.get();
    final tableRoot =
        branchSnap.data()?.containsKey('tables') == true ? 'tables' : 'Tables';
    if (active.isEmpty) {
      await branchRef.set({
        '$tableRoot.$tableId.status': 'dirty',
        '$tableRoot.$tableId.occupiedSource': FieldValue.delete(),
        '$tableRoot.$tableId.currentOrderId': FieldValue.delete(),
        '$tableRoot.$tableId.activeOrderIds': <String>[],
        '$tableRoot.$tableId.dirtyAt': FieldValue.serverTimestamp(),
        '$tableRoot.$tableId.lastTableReconciledAt':
            FieldValue.serverTimestamp(),
        '$tableRoot.$tableId.lastTableReconcileReason': 'offline_pos_sync',
        '$tableRoot.$tableId.lastTableReconciledBy': performedBy,
      }, SetOptions(merge: true));
      return;
    }

    await branchRef.set({
      '$tableRoot.$tableId.status': 'occupied',
      '$tableRoot.$tableId.occupiedSource': 'pos_order',
      '$tableRoot.$tableId.currentOrderId': active.first.id,
      '$tableRoot.$tableId.activeOrderIds':
          active.map((doc) => doc.id).toList(),
      '$tableRoot.$tableId.lastTableReconciledAt': FieldValue.serverTimestamp(),
      '$tableRoot.$tableId.lastTableReconcileReason': 'offline_pos_sync',
      '$tableRoot.$tableId.lastTableReconciledBy': performedBy,
    }, SetOptions(merge: true));
  }

  Future<void> _deductInventoryIfReady(
    DocumentReference<Map<String, dynamic>> orderRef,
    String performedBy,
  ) async {
    final snap = await orderRef.get();
    if (!snap.exists) return;
    final data = snap.data() ?? <String, dynamic>{};
    if (data['inventoryDeducted'] == true) return;
    final status = data['status']?.toString().trim().toLowerCase() ?? '';
    const terminalForDeduction = {
      'delivered',
      'paid',
      'collected',
      'served',
      'completed',
      'preparing',
      'accepted',
    };
    final isTerminal = terminalForDeduction.contains(status);
    final isPaid = PosOrderLifecycle.isPaymentCaptured(data);
    final isCompleted = PosOrderLifecycle.isCompleted(data);
    if (!isPaid && !isCompleted && !isTerminal) {
      return;
    }
    final branchIds = _stringList(data['branchIds']);
    if (branchIds.isEmpty) return;

    await orderRef.set({
      'inventoryDeductionStatus': 'pending',
      'inventoryDeductionPendingAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    await _inventoryService.deductForOrder(
      orderId: orderRef.id,
      branchIds: branchIds,
      recordedBy: performedBy,
    );
    final fresh = await orderRef.get();
    final deducted = fresh.data()?['inventoryDeducted'] == true;
    await orderRef.set({
      'inventoryDeductionStatus': deducted ? 'synced' : 'pending_review',
      'inventoryDeductionSyncedAt':
          deducted ? FieldValue.serverTimestamp() : FieldValue.delete(),
      if (!deducted) 'requiresInventoryReview': true,
    }, SetOptions(merge: true));
  }

  Future<void> _recomputeRegisterTotals(Iterable<String> branchIds) async {
    for (final branchId in branchIds.toSet()) {
      final openSnap = await _db
          .collection('pos_registers')
          .where('branchIds', arrayContains: branchId)
          .where('closedAt', isNull: true)
          .limit(10)
          .get();

      final todaySnap = await _db
          .collection('pos_registers')
          .where('branchIds', arrayContains: branchId)
          .where('date', isEqualTo: _todayString())
          .limit(10)
          .get();

      final seenIds = <String>{};
      final docsToRecompute = <QueryDocumentSnapshot<Map<String, dynamic>>>[];

      for (final doc in [...openSnap.docs, ...todaySnap.docs]) {
        if (seenIds.add(doc.id)) {
          docsToRecompute.add(doc);
        }
      }

      for (final doc in docsToRecompute) {
        final data = doc.data();
        final openedAt = _timestampToDate(data['openedAt']);
        if (openedAt == null) continue;
        final metrics = await _registerService.computeSessionMetrics(
          branchId,
          openedAt,
          sessionId: doc.id,
        );
        final openingBalance =
            (data['openingBalance'] as num?)?.toDouble() ?? 0.0;
        await doc.reference.set({
          'totalOrders': metrics.totalOrders,
          'totalCancelled': metrics.totalCancelled,
          'totalCashSales': metrics.totalCashSales,
          'totalCardSales': metrics.totalCardSales,
          'totalOnlineSales': metrics.totalOnlineSales,
          'totalRefunds': metrics.totalRefunds,
          'expectedBalance': double.parse(
            (openingBalance + metrics.totalCashSales).toStringAsFixed(2),
          ),
          'lastRecomputedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      }
    }
  }

  static bool _needsOfficialOrderNumber(Map<String, dynamic> data) {
    final value = data['orderNumber'];
    final parsed = value is int ? value : int.tryParse(value?.toString() ?? '');
    return data['requiresOrderNumberReconciliation'] == true ||
        parsed == null ||
        parsed <= 0;
  }

  static int _operationSortMs(Map<String, dynamic> data) {
    for (final key in const ['clientCreatedAt', 'createdAt', 'updatedAt']) {
      final value = data[key];
      final date = _timestampToDate(value);
      if (date != null) return date.millisecondsSinceEpoch;
    }
    return 0;
  }

  static DateTime? _timestampToDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is num && value > 0) {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt());
    }
    return null;
  }

  static List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((entry) => entry.toString().trim())
          .where((entry) => entry.isNotEmpty)
          .toSet()
          .toList(growable: false);
    }
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? const <String>[] : <String>[text];
  }

  static String _todayString() {
    final now = TimeUtils.nowQatar();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }
}
