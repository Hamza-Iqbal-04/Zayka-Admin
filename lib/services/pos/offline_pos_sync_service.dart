import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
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
  Map<String, Duration> _oldestPendingAgeByBranch = const {};

  bool get isReconciling => _isReconciling;
  DateTime? get lastRunAt => _lastRunAt;
  int get lastSyncedCount => _lastSyncedCount;
  Map<String, Duration> get oldestPendingAgeByBranch => _oldestPendingAgeByBranch;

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
    final oldestPendingMsByBranch = <String, int>{};
    try {
      final normalizedScope = branchIds
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty)
          .toSet();
      if (normalizedScope.isEmpty) {
        _oldestPendingAgeByBranch = const {};
        return;
      }

      // Query each branch independently with a page cursor so an unscoped
      // global query is never rejected by branch-scoped list rules and a
      // large backlog on one branch cannot starve another branch (POS-04).
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      for (final branchId in normalizedScope) {
        DocumentSnapshot<Map<String, dynamic>>? cursor;
        var indexReady = true;
        while (true) {
          Query<Map<String, dynamic>> q = _db
              .collection(PosFirestoreMutationService.operationsCollection)
              .where('branchIds', arrayContains: branchId)
              .where('syncStatus', isEqualTo: 'pending');
          if (indexReady) {
            q = q.orderBy('createdAt');
          }
          q = q.limit(200);
          if (cursor != null) {
            q = q.startAfterDocument(cursor);
          }
          QuerySnapshot<Map<String, dynamic>> snap;
          try {
            snap = await q.get();
          } on FirebaseException catch (fe) {
            // Fallback without orderBy if composite index is still building.
            if (fe.code == 'failed-precondition' && indexReady) {
              indexReady = false;
              cursor = null;
              continue;
            }
            rethrow;
          }
          if (snap.docs.isEmpty) break;
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
            final createdMs = _operationSortMs(doc.data());
            if (createdMs > 0) {
              final prev = oldestPendingMsByBranch[branchId];
              if (prev == null || createdMs < prev) {
                oldestPendingMsByBranch[branchId] = createdMs;
              }
            }
          }
          cursor = snap.docs.last;
          if (snap.docs.length < 200) break;
        }

        // Also sweep transient 'failed' operations below max retry threshold.
        try {
          final failedSnap = await _db
              .collection(PosFirestoreMutationService.operationsCollection)
              .where('branchIds', arrayContains: branchId)
              .where('syncStatus', isEqualTo: 'failed')
              .limit(100)
              .get();
          for (final doc in failedSnap.docs) {
            final retries = (doc.data()['retryCount'] as num?)?.toInt() ?? 0;
            if (retries >= 5) continue;
            docsById[doc.id] = doc;
            final createdMs = _operationSortMs(doc.data());
            if (createdMs > 0) {
              final prev = oldestPendingMsByBranch[branchId];
              if (prev == null || createdMs < prev) {
                oldestPendingMsByBranch[branchId] = createdMs;
              }
            }
          }
        } catch (e) {
          debugPrint('Offline failed op sweep skipped for $branchId: $e');
        }
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      _oldestPendingAgeByBranch = oldestPendingMsByBranch.map(
        (branch, oldestMs) => MapEntry(
          branch,
          Duration(milliseconds: (nowMs - oldestMs).clamp(0, nowMs)),
        ),
      );

      final operations = docsById.values.toList()
        ..sort((a, b) =>
            _operationSortMs(a.data()).compareTo(_operationSortMs(b.data())));

      for (final operation in operations) {
        try {
          final opBranches = _stringList(operation.data()['branchIds'])
              .where(normalizedScope.contains);
          branchesToRecompute.addAll(opBranches);

          await _reconcileOperation(
            operationRef: operation.reference,
            operationData: operation.data(),
            allowedBranches: normalizedScope,
            performedBy: performedBy,
          );
          synced++;
          // Rate-limiting throttle: 150ms delay protects against Firestore write contention
          await Future.delayed(const Duration(milliseconds: 150));
        } catch (error) {
          final currentRetries =
              (operation.data()['retryCount'] as num?)?.toInt() ?? 0;
          await _markOperationFailed(
            operation.reference,
            error,
            currentRetryCount: currentRetries,
          );
          debugPrint(
              'Offline POS operation reconcile skipped ${operation.id}: $error');
        }
      }

      synced += await _reconcileLegacyPendingOrders(
        allowedBranches: normalizedScope,
        performedBy: performedBy,
      );

      // Reconcile disk-persisted vault orders with duplicate detection
      synced += await _reconcileVaultOrders(
        allowedBranches: normalizedScope,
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
    if (allowedBranches.isEmpty) return 0;
    var synced = 0;
    final branchList = allowedBranches.toList(growable: false);
    final needsNumberById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    final pendingById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};

    for (var i = 0; i < branchList.length; i += 10) {
      final chunk = branchList.sublist(
        i,
        i + 10 > branchList.length ? branchList.length : i + 10,
      );
      final needsNumberSnap = await _db
          .collection(AppConstants.collectionOrders)
          .where('branchIds', arrayContainsAny: chunk)
          .where('requiresOrderNumberReconciliation', isEqualTo: true)
          .limit(200)
          .get();
      for (final doc in needsNumberSnap.docs) {
        needsNumberById[doc.id] = doc;
      }

      final pendingSnap = await _db
          .collection(AppConstants.collectionOrders)
          .where('branchIds', arrayContainsAny: chunk)
          .where('offlineSyncStatus', isEqualTo: 'pending_upload')
          .limit(200)
          .get();
      for (final doc in pendingSnap.docs) {
        pendingById[doc.id] = doc;
      }
    }

    for (final doc in needsNumberById.values) {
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

    for (final doc in pendingById.values) {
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

    if (orderIds.isEmpty &&
        (type == 'register_open' ||
            type == 'register_force_close' ||
            type == 'register_close')) {
      final rawPayload = operationData['payload'];
      final sessionId = rawPayload is Map
          ? (rawPayload['sessionId']?.toString().trim() ?? '')
          : '';
      if (sessionId.isNotEmpty) {
        final regRef = _db.collection('pos_registers').doc(sessionId);
        final regSnap = await regRef.get();
        if (regSnap.exists) {
          await regRef.update({
            'offlineUpdated': false,
            'offlineSyncStatus': 'synced',
            'offlineSyncedAt': FieldValue.serverTimestamp(),
            'offlineSyncedBy': performedBy,
          });
        }
      }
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
        final paymentStatus =
            data['paymentStatus']?.toString().trim().toLowerCase() ?? '';
        final paid = PosOrderLifecycle.paidAmountFromData(data);
        final isPartial = paymentStatus == 'partial' || paid > 0.0;
        if (!PosOrderLifecycle.isPaymentCaptured(data) && !isPartial) {
          return 'payment_not_captured:$orderId';
        }
        final total = PosOrderLifecycle.totalAmountFromData(data);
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
    Object error, {
    int currentRetryCount = 0,
  }) async {
    final nextRetry = currentRetryCount + 1;
    final terminal = nextRetry >= 5;
    await operationRef.set({
      'syncStatus': terminal ? 'failed' : 'pending',
      'status': terminal ? 'failed' : 'pending',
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
    final now = TimeUtils.nowQatar();
    final year = now.year.toString();
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    final today = '$year-$month-$day';
    final counterRef =
        _db.collection('Counters').doc('branch_${branchId}_$today');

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
      final current = (counterSnap.data()?['count'] as num?)?.toInt() ?? 0;
      final next = current + 1;
      final formatted = '$year$month$day${next.toString().padLeft(3, '0')}';
      tx.set(
          counterRef,
          {
            'count': next,
            'branchId': branchId,
            'branchIds': [branchId],
            'date': today,
            'lastUpdated': FieldValue.serverTimestamp(),
            'lastUpdatedBy': performedBy,
          },
          SetOptions(merge: true));
      tx.update(orderRef, {
        'orderNumber': int.parse(formatted),
        'dailyOrderNumber': formatted,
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
    if (!branchSnap.exists) return;
    final tableRoot = _resolveTableRoot(branchSnap.data(), tableId);
    if (active.isEmpty) {
      final branchData = branchSnap.data();
      final rawRoot = branchData?[tableRoot];
      final rootMap = rawRoot is Map
          ? Map<String, dynamic>.from(rawRoot)
          : const <String, dynamic>{};
      final rawTable = rootMap[tableId];
      final tableData = rawTable is Map
          ? Map<String, dynamic>.from(rawTable)
          : const <String, dynamic>{};
      final currentTableStatus =
          (tableData['status'] ?? 'available').toString().toLowerCase();
      final hasReservationHold =
          (tableData['reservationId']?.toString().trim().isNotEmpty == true) ||
              currentTableStatus == 'reserved';
      final hasSeatingHold =
          (tableData['seatingHoldId']?.toString().trim().isNotEmpty == true);
      if (hasReservationHold ||
          hasSeatingHold ||
          currentTableStatus == 'available' ||
          currentTableStatus == 'dirty') {
        return;
      }
      await branchRef.update({
        '$tableRoot.$tableId.status': 'dirty',
        '$tableRoot.$tableId.occupiedSource': FieldValue.delete(),
        '$tableRoot.$tableId.currentOrderId': FieldValue.delete(),
        '$tableRoot.$tableId.activeOrderIds': <String>[],
        '$tableRoot.$tableId.dirtyAt': FieldValue.serverTimestamp(),
        '$tableRoot.$tableId.lastTableReconciledAt':
            FieldValue.serverTimestamp(),
        '$tableRoot.$tableId.lastTableReconcileReason': 'offline_pos_sync',
        '$tableRoot.$tableId.lastTableReconciledBy': performedBy,
      });
      return;
    }

    await branchRef.update({
      '$tableRoot.$tableId.status': 'occupied',
      '$tableRoot.$tableId.occupiedSource': 'pos_order',
      '$tableRoot.$tableId.currentOrderId': active.first.id,
      '$tableRoot.$tableId.activeOrderIds':
          active.map((doc) => doc.id).toList(),
      '$tableRoot.$tableId.lastTableReconciledAt': FieldValue.serverTimestamp(),
      '$tableRoot.$tableId.lastTableReconcileReason': 'offline_pos_sync',
      '$tableRoot.$tableId.lastTableReconciledBy': performedBy,
    });
  }

  static String _resolveTableRoot(Map<String, dynamic>? branchData, String tableId) {
    if (branchData == null) return 'Tables';
    for (final key in const ['Tables', 'DineInTables', 'tables']) {
      final raw = branchData[key];
      if (raw is Map && raw.containsKey(tableId)) {
        return key;
      }
    }
    if (branchData['Tables'] is Map) return 'Tables';
    if (branchData['DineInTables'] is Map) return 'DineInTables';
    if (branchData['tables'] is Map) return 'tables';
    return 'Tables';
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
    await _db
        .collection(PosFirestoreMutationService.inventoryOutboxCollection)
        .doc(orderRef.id)
        .set({
      'orderId': orderRef.id,
      'branchIds': branchIds,
      'action': 'deduct',
      'status': 'pending',
      'attempts': 0,
      'recordedBy': performedBy,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    try {
      await FirebaseFunctions.instanceFor(region: 'us-central1')
          .httpsCallable('posProcessInventoryOutboxNow')
          .call({'orderId': orderRef.id}).timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('posProcessInventoryOutboxNow sync fallback for ${orderRef.id}: $e');
    }
    var fresh = await orderRef.get();
    var deducted = fresh.data()?['inventoryDeducted'] == true;
    if (!deducted) {
      await _inventoryService.deductForOrder(
        orderId: orderRef.id,
        branchIds: branchIds,
        recordedBy: performedBy,
      );
      fresh = await orderRef.get();
      deducted = fresh.data()?['inventoryDeducted'] == true;
    }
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
          .where('branchId', isEqualTo: branchId)
          .where('closedAt', isNull: true)
          .limit(10)
          .get();

      final todaySnap = await _db
          .collection('pos_registers')
          .where('branchId', isEqualTo: branchId)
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
        final expectedBalance = openingBalance +
            metrics.totalCashSales +
            metrics.totalPaidIns -
            metrics.totalCashDrops -
            metrics.totalPaidOuts -
            metrics.totalRefunds;
        await doc.reference.set({
          'totalOrders': metrics.totalOrders,
          'totalCancelled': metrics.totalCancelled,
          'totalCashSales': metrics.totalCashSales,
          'totalCardSales': metrics.totalCardSales,
          'totalOnlineSales': metrics.totalOnlineSales,
          'totalRefunds': metrics.totalRefunds,
          'totalCashDrops': metrics.totalCashDrops,
          'totalPaidOuts': metrics.totalPaidOuts,
          'totalPaidIns': metrics.totalPaidIns,
          'expectedBalance': double.parse(expectedBalance.toStringAsFixed(2)),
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
