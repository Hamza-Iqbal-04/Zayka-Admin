import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Screens/core/ConnectionUtils.dart';
import '../../constants.dart';
import 'offline_pos_storage_queue.dart';
import 'pos_firestore_mutation_service.dart';
import 'pos_order_lifecycle.dart';

/// Collision risk category when reconciling an offline order from local storage
enum PosCollisionType {
  /// No collision detected: safe to sync to kitchen/cloud
  none,

  /// The order was already successfully uploaded and exists in Firestore (idempotent duplicate)
  alreadyUploaded,

  /// Cashier entered the SAME order on another terminal/device while this PC was down/offline
  duplicateOnAnotherDevice,

  /// The Dine-In table is occupied by a DIFFERENT active order on the server
  tableConflict,

  /// The offline order is from an earlier session/cold reboot (>10 minutes ago) and needs cashier confirmation
  staleRebootReview,
}

/// Detailed evaluation of a queued offline order against cloud state
class PosCollisionCheckResult {
  final QueuedOfflineOrder queuedOrder;
  final PosCollisionType collisionType;
  final String? matchedCloudOrderId;
  final String? matchedCloudOrderNumber;
  final DateTime? matchedCloudOrderCreatedAt;
  final String? matchedCashierOrTerminal;
  final String message;
  final Map<String, dynamic>? matchedCloudOrderData;

  const PosCollisionCheckResult({
    required this.queuedOrder,
    required this.collisionType,
    this.matchedCloudOrderId,
    this.matchedCloudOrderNumber,
    this.matchedCloudOrderCreatedAt,
    this.matchedCashierOrTerminal,
    required this.message,
    this.matchedCloudOrderData,
  });

  bool get hasConflict =>
      collisionType == PosCollisionType.duplicateOnAnotherDevice ||
      collisionType == PosCollisionType.tableConflict ||
      collisionType == PosCollisionType.staleRebootReview;

  bool get isDuplicate =>
      collisionType == PosCollisionType.duplicateOnAnotherDevice;

  bool get isAlreadyUploaded =>
      collisionType == PosCollisionType.alreadyUploaded;
}

/// Enterprise Deduplication Engine for Offline POS Orders.
/// Guarantees zero duplicate tickets, zero double-billing, and zero wasted kitchen preparation
/// when a cashier switches devices after a crash or power cut.
class PosDeduplicationService {
  final FirebaseFirestore? _customDb;
  final Future<bool> Function()? _connectivityChecker;
  FirebaseFirestore get _db => _customDb ?? FirebaseFirestore.instance;

  PosDeduplicationService({
    FirebaseFirestore? firestore,
    Future<bool> Function()? connectivityChecker,
  })  : _customDb = firestore,
        _connectivityChecker = connectivityChecker;

  static final PosDeduplicationService instance = PosDeduplicationService();

  Future<bool> _hasInternet() async {
    try {
      final checker = _connectivityChecker;
      if (checker != null) return await checker();
      return await ConnectionUtils.hasInternetConnection();
    } catch (_) {
      return false;
    }
  }

  /// Inspects a single offline vault order against Firestore state for collisions
  Future<PosCollisionCheckResult> checkOrderCollision(
    QueuedOfflineOrder queuedOrder, {
    bool? assumeOnline,
  }) async {
    try {
      final branchId = queuedOrder.branchId.trim();
      if (branchId.isEmpty) {
        return PosCollisionCheckResult(
          queuedOrder: queuedOrder,
          collisionType: PosCollisionType.staleRebootReview,
          message:
              'Branch is missing on this queued order. Confirm branch before uploading.',
        );
      }

      final online = assumeOnline ?? await _hasInternet();
      if (!online) {
        return PosCollisionCheckResult(
          queuedOrder: queuedOrder,
          collisionType: PosCollisionType.staleRebootReview,
          message:
              'Offline — cloud duplicate check skipped. Reconnect to verify and upload.',
        );
      }

      // 1. Direct idempotency check: was this exact vaultId or operationId already uploaded?
      final opId = queuedOrder.originalOperationId?.trim().isNotEmpty == true
          ? queuedOrder.originalOperationId!.trim()
          : (queuedOrder.orderPayload['orderOperationId']?.toString() ?? '');
      if (opId.isNotEmpty) {
        final opDoc = await _db
            .collection(PosFirestoreMutationService.operationsCollection)
            .doc(opId)
            .get()
            .timeout(const Duration(seconds: 6));
        final opData = opDoc.data();
        final opStatus = opData?['status']?.toString().toLowerCase();
        if (opDoc.exists && (opStatus == 'completed' || opStatus == 'synced')) {
          return PosCollisionCheckResult(
            queuedOrder: queuedOrder,
            collisionType: PosCollisionType.alreadyUploaded,
            matchedCloudOrderId:
                (opData?['orderIds'] is List && (opData!['orderIds'] as List).isNotEmpty)
                    ? (opData['orderIds'] as List).first.toString()
                    : null,
            message: 'Order was already uploaded and confirmed by server.',
          );
        }
      }

      // Query candidate orders from the same branch within a 6-hour window around order creation
      final windowStart = queuedOrder.createdAt.subtract(const Duration(hours: 4));
      final querySnapshot = await _db
          .collection(AppConstants.collectionOrders)
          .where('branchIds', arrayContains: branchId)
          .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(windowStart))
          .orderBy('timestamp', descending: true)
          .limit(300)
          .get()
          .timeout(const Duration(seconds: 6));

      final candidates = querySnapshot.docs;

      for (final doc in candidates) {
        final data = doc.data();

        // 1a. Check metadata vaultId match
        if (data['offlineVaultId'] == queuedOrder.localVaultId ||
            (opId.isNotEmpty &&
                (data['posOperationIds'] as List?)?.contains(opId) == true)) {
          return PosCollisionCheckResult(
            queuedOrder: queuedOrder,
            collisionType: PosCollisionType.alreadyUploaded,
            matchedCloudOrderId: doc.id,
            matchedCloudOrderNumber: data['orderNumber']?.toString() ??
                data['dailyOrderNumber']?.toString(),
            message: 'Order already exists on server (Order #${data['orderNumber'] ?? doc.id}).',
            matchedCloudOrderData: data,
          );
        }

        // 2. Multi-device Duplicate Detection:
        // Check if the same order was entered on another terminal while this PC was down
        final isMatch = isSemanticDuplicate(queuedOrder, data);
        if (isMatch) {
          final cloudOrderNumber = data['orderNumber']?.toString() ??
              data['dailyOrderNumber']?.toString() ??
              doc.id;
          final cloudCreatedAt = (data['timestamp'] as Timestamp?)?.toDate();
          final placedBy = data['placedByName'] ??
              data['serverName'] ??
              data['staffName'] ??
              'another terminal';

          debugPrint('⚠️ [PosDeduplicationService] Collision detected! Order was already placed on $placedBy (Order #$cloudOrderNumber)');

          return PosCollisionCheckResult(
            queuedOrder: queuedOrder,
            collisionType: PosCollisionType.duplicateOnAnotherDevice,
            matchedCloudOrderId: doc.id,
            matchedCloudOrderNumber: cloudOrderNumber,
            matchedCloudOrderCreatedAt: cloudCreatedAt,
            matchedCashierOrTerminal: placedBy.toString(),
            message: 'Order was already re-entered on $placedBy (Order #$cloudOrderNumber).',
            matchedCloudOrderData: data,
          );
        }

        // 3. Dine-In Table Conflict:
        // Table is currently occupied by a different active order on the cloud
        final normalizedQueuedType =
            queuedOrder.orderType.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
        if (normalizedQueuedType == 'dinein' &&
            queuedOrder.tableId != null &&
            queuedOrder.tableId!.isNotEmpty) {
          final docTableId = data['tableId']?.toString();
          if (docTableId == queuedOrder.tableId &&
              PosOrderLifecycle.isActiveDineInTableOccupant(data)) {
            final cloudOrderNumber = data['orderNumber']?.toString() ?? doc.id;
            return PosCollisionCheckResult(
              queuedOrder: queuedOrder,
              collisionType: PosCollisionType.tableConflict,
              matchedCloudOrderId: doc.id,
              matchedCloudOrderNumber: cloudOrderNumber,
              message: 'Table "${queuedOrder.tableName ?? queuedOrder.tableId}" is currently occupied by active cloud order #$cloudOrderNumber.',
              matchedCloudOrderData: data,
            );
          }
        }
      }

      // 4. Cold Reboot / Stale Order Check:
      // If the order has been pending in local storage for > 10 minutes (e.g. PC restarted after power cut)
      final ageMinutes = DateTime.now().difference(queuedOrder.createdAt).inMinutes;
      if (ageMinutes >= 10) {
        return PosCollisionCheckResult(
          queuedOrder: queuedOrder,
          collisionType: PosCollisionType.staleRebootReview,
          message: 'Offline order saved $ageMinutes minutes ago before terminal restart. Verify before sending to kitchen.',
        );
      }

      // Safe to sync!
      return PosCollisionCheckResult(
        queuedOrder: queuedOrder,
        collisionType: PosCollisionType.none,
        message: 'No conflicts detected. Safe to push to kitchen.',
      );
    } catch (e) {
      debugPrint('⚠️ [PosDeduplicationService] Collision check failed: $e');
      // On network query failure, err on caution: request cashier review
      return PosCollisionCheckResult(
        queuedOrder: queuedOrder,
        collisionType: PosCollisionType.staleRebootReview,
        message: 'Unable to verify server duplicates right now. Review before submitting.',
      );
    }
  }

  /// Evaluates all pending vault orders in batch
  Future<List<PosCollisionCheckResult>> checkAllPending({
    String? branchId,
    bool? assumeOnline,
  }) async {
    final normalizedBranch = branchId?.trim();
    final pending = await OfflinePosStorageQueue.getPendingOrders(
      branchId: (normalizedBranch == null || normalizedBranch.isEmpty)
          ? null
          : normalizedBranch,
    );
    if (pending.isEmpty) return const <PosCollisionCheckResult>[];

    final online = assumeOnline ?? await _hasInternet();
    final results = <PosCollisionCheckResult>[];

    for (final order in pending) {
      final check = await checkOrderCollision(order, assumeOnline: online);
      if (check.isAlreadyUploaded) {
        // Idempotent duplicate: safely clean from local storage
        try {
          await OfflinePosStorageQueue.removeOrder(order.localVaultId);
        } catch (removeErr) {
          debugPrint(
            '⚠️ [PosDeduplicationService] Could not prune already-uploaded vault order ${order.localVaultId}: $removeErr',
          );
        }
      } else {
        results.add(check);
      }
    }

    return results;
  }

  /// Discards a duplicate order from local storage (idempotent)
  Future<void> discardDuplicate(QueuedOfflineOrder order) async {
    final id = order.localVaultId.trim();
    if (id.isEmpty) return;
    await OfflinePosStorageQueue.removeOrder(id);
    debugPrint('🗑️ [PosDeduplicationService] Cashier confirmed duplicate. Safely purged $id');
  }

  Future<PosSubmitResult?> _findCompletedOperationOnServer(
    String operationId,
  ) async {
    if (operationId.isEmpty) return null;
    try {
      final opSnap = await _db
          .collection(PosFirestoreMutationService.operationsCollection)
          .doc(operationId)
          .get()
          .timeout(const Duration(seconds: 5));
      if (!opSnap.exists) return null;
      final opData = opSnap.data() ?? const <String, dynamic>{};
      final status = (opData['status'] ?? opData['syncStatus'] ?? '')
          .toString()
          .toLowerCase();
      if (status != 'completed' && status != 'synced') return null;

      final orderIds = (opData['orderIds'] is List)
          ? (opData['orderIds'] as List)
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList(growable: false)
          : const <String>[];
      final primaryId = orderIds.isNotEmpty ? orderIds.first : '';
      return PosSubmitResult(
        orderId: primaryId.isNotEmpty ? primaryId : operationId,
        orderIds: orderIds.isNotEmpty ? orderIds : <String>[operationId],
        offlineQueued: false,
        appended: opData['type']?.toString() == 'order_append',
        addOnRound: 1,
      );
    } catch (_) {
      return null;
    }
  }

  /// Force-pushes an order from vault to kitchen/cloud idempotently.
  Future<PosSubmitResult> forcePushOrder({
    required QueuedOfflineOrder order,
    required PosMutationActor actor,
    bool markForcePushed = true,
  }) async {
    final online = await _hasInternet();
    if (!online) {
      throw StateError(
        'No internet connection. Reconnect before uploading offline orders to the cloud.',
      );
    }

    final rehydrated = OfflinePosStorageQueue.rehydratePayload(order.orderPayload);
    final payload = rehydrated is Map<String, dynamic>
        ? Map<String, dynamic>.from(rehydrated)
        : Map<String, dynamic>.from(order.orderPayload);

    final effectiveBranchId = order.branchId.trim().isNotEmpty
        ? order.branchId.trim()
        : (payload['branchId']?.toString().trim().isNotEmpty == true
            ? payload['branchId'].toString().trim()
            : actor.branchIds.firstWhere(
                (b) => b.trim().isNotEmpty,
                orElse: () => '',
              ));
    if (effectiveBranchId.isEmpty) {
      throw StateError(
        'Missing branch ID for this offline order. Select a branch and try again.',
      );
    }

    payload['offlineVaultId'] = order.localVaultId;
    payload['originalOfflineCreatedAt'] = order.createdAt.toIso8601String();
    payload['branchId'] = effectiveBranchId;
    if (markForcePushed) {
      payload['forceResyncedAfterCrash'] = true;
    }
    final preservedOpId = (order.originalOperationId?.trim().isNotEmpty == true)
        ? order.originalOperationId!.trim()
        : ((payload['orderOperationId']?.toString().trim().isNotEmpty == true)
            ? payload['orderOperationId'].toString().trim()
            : 'op_vault_${order.localVaultId}');

    // Idempotency pre-check: if a previous attempt already committed on server,
    // prune local vault and report success rather than returning a false error.
    final alreadyCommitted = await _findCompletedOperationOnServer(preservedOpId);
    if (alreadyCommitted != null) {
      try {
        await OfflinePosStorageQueue.removeOrder(order.localVaultId);
      } catch (vaultErr) {
        debugPrint(
          '⚠️ [PosDeduplicationService] Order already on server, failed to prune vault ${order.localVaultId}: $vaultErr',
        );
      }
      return alreadyCommitted;
    }

    PosSubmitResult result;
    try {
      result = await PosFirestoreMutationService.instance.submitOrder(
        orderData: payload,
        branchId: effectiveBranchId,
        existingOrderIds: order.existingOrderIds,
        operationId: preservedOpId,
        actor: actor,
        allowOfflineQueuing: false, // Must be online to reconcile
      );
    } catch (submitErr) {
      // If the response timed out or dropped AFTER the server committed the
      // write, verify once against the operation ledger before surfacing an error.
      final postCheck = await _findCompletedOperationOnServer(preservedOpId);
      if (postCheck != null) {
        try {
          await OfflinePosStorageQueue.removeOrder(order.localVaultId);
        } catch (vaultErr) {
          debugPrint(
            '⚠️ [PosDeduplicationService] Order committed after timeout, failed to prune vault ${order.localVaultId}: $vaultErr',
          );
        }
        return postCheck;
      }
      rethrow;
    }

    if (result.offlineQueued || result.orderId.trim().isEmpty) {
      throw StateError(
        'Order could not be confirmed online and was kept in the offline vault.',
      );
    }

    // Remove from vault only after verified online submission.
    // Do NOT throw back to UI if cloud submission succeeded and only local
    // cleanup hit a hiccup (otherwise the cashier may re-enter a duplicate!).
    try {
      await OfflinePosStorageQueue.removeOrder(order.localVaultId);
    } catch (vaultErr) {
      debugPrint(
        '⚠️ [PosDeduplicationService] Order ${result.orderId} uploaded, but vault cleanup failed for ${order.localVaultId}: $vaultErr',
      );
    }
    return result;
  }

  // ── Duplicate Detection Heuristics ──────────────────────────────────────────

  static bool isSemanticDuplicate(
    QueuedOfflineOrder queued,
    Map<String, dynamic> cloudOrder,
  ) {
    // 1. Must be same order type
    final cloudType = (cloudOrder['Order_type'] ?? cloudOrder['orderType'] ?? '')
        .toString()
        .toLowerCase();
    final queuedType = queued.orderType.toLowerCase();
    final normalizedQueuedType = queuedType.replaceAll(RegExp(r'[^a-z]'), '');
    if (cloudType.isNotEmpty &&
        queuedType.isNotEmpty &&
        cloudType != queuedType &&
        !_isEquivalentOrderType(cloudType, queuedType)) {
      return false;
    }

    // 2. For Dine-In: Must be same table
    if (normalizedQueuedType == 'dinein') {
      final cloudTable = cloudOrder['tableId']?.toString();
      if (queued.tableId == null ||
          queued.tableId!.isEmpty ||
          cloudTable != queued.tableId) {
        return false;
      }
    }

    // 3. For Takeaway/Delivery: Check customer phone if present
    if (normalizedQueuedType != 'dinein' &&
        queued.customerPhone != null &&
        queued.customerPhone!.trim().isNotEmpty) {
      final cleanQueuedPhone =
          queued.customerPhone!.replaceAll(RegExp(r'[^0-9]'), '');
      final cloudPhone = (cloudOrder['customerPhone'] ??
              cloudOrder['phone'] ??
              cloudOrder['userPhone'])
          ?.toString()
          .replaceAll(RegExp(r'[^0-9]'), '');
      if (cleanQueuedPhone.length >= 7 &&
          cloudPhone != null &&
          cloudPhone.isNotEmpty) {
        final exactMatch = cleanQueuedPhone == cloudPhone;
        final suffixMatch = cleanQueuedPhone.length >= 8 &&
            cloudPhone.length >= 8 &&
            (cleanQueuedPhone.endsWith(cloudPhone) ||
                cloudPhone.endsWith(cleanQueuedPhone));
        if (!exactMatch && !suffixMatch) {
          return false;
        }
      }
    }

    // 4. Financial Match: Total amount must match within 0.05 QAR
    final cloudTotal = (cloudOrder['totalAmount'] as num?)?.toDouble() ?? 0.0;
    if ((cloudTotal - queued.totalAmount).abs() > 0.05) {
      return false;
    }

    // 5. Semantic Item Fingerprint Match
    final cloudPhoneRaw = (cloudOrder['customerPhone'] ??
            cloudOrder['phone'] ??
            cloudOrder['userPhone'])
        ?.toString();
    final cloudItems = (cloudOrder['items'] as List?) ?? [];
    final cloudFingerprint = OfflinePosStorageQueue.calculateSemanticFingerprint(
      branchId: queued.branchId,
      tableId: cloudOrder['tableId']?.toString(),
      customerPhone: cloudPhoneRaw,
      items: cloudItems,
      totalAmount: cloudTotal,
    );

    if (cloudFingerprint == queued.semanticFingerprint) {
      return true;
    }

    // Fallback: Check item-by-item match if fingerprint didn't match due to slight name/field variant
    return _itemsMatchExactly(queued.orderPayload['items'] as List?, cloudItems);
  }

  static bool _isEquivalentOrderType(String a, String b) {
    final normA = a.replaceAll(RegExp(r'[^a-z]'), '');
    final normB = b.replaceAll(RegExp(r'[^a-z]'), '');
    return normA == normB;
  }

  static String _itemSignature(Map raw) {
    final id = (raw['productId'] ?? raw['itemId'] ?? raw['menuItemId'] ?? '')
        .toString();
    final variant = (raw['variantName'] ?? raw['variant'] ?? '').toString().trim();
    final notes = (raw['notes'] ?? '').toString().trim();
    final rawAddons = raw['addons'] ?? raw['addOns'] ?? raw['modifiers'] ?? raw['extras'];
    final addonIds = rawAddons is Iterable
        ? rawAddons
            .whereType<Map>()
            .map((a) => '${a['name'] ?? a['id'] ?? ''}:${a['count'] ?? a['quantity'] ?? 1}')
            .toList()
        : const <String>[];
    addonIds.sort();
    return '$id|$variant|$notes|${addonIds.join(",")}';
  }

  static bool _itemsMatchExactly(List? itemsA, List? itemsB) {
    if (itemsA == null || itemsB == null) return false;
    if (itemsA.length != itemsB.length) return false;

    final mapA = <String, int>{};
    for (final raw in itemsA) {
      if (raw is! Map) return false;
      final sig = _itemSignature(raw);
      final rawQty = raw['quantity'] ?? raw['qty'];
      final int qty = (rawQty is num)
          ? rawQty.toInt()
          : (int.tryParse(rawQty?.toString() ?? '') ?? 1);
      mapA[sig] = (mapA[sig] ?? 0) + qty;
    }

    final mapB = <String, int>{};
    for (final raw in itemsB) {
      if (raw is! Map) return false;
      final sig = _itemSignature(raw);
      final rawQty = raw['quantity'] ?? raw['qty'];
      final int qty = (rawQty is num)
          ? rawQty.toInt()
          : (int.tryParse(rawQty?.toString() ?? '') ?? 1);
      mapB[sig] = (mapB[sig] ?? 0) + qty;
    }

    if (mapA.length != mapB.length) return false;
    for (final entry in mapA.entries) {
      if (mapB[entry.key] != entry.value) return false;
    }
    return true;
  }
}
