import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../constants.dart';
import '../inventory/inventory_service.dart';
import 'pos_firestore_mutation_service.dart';
import 'pos_order_lifecycle.dart';
import 'pos_order_query_service.dart';

class BulkResolveResult {
  final int cancelledCount;
  final int completedCount;
  final List<String> errors;

  BulkResolveResult({
    required this.cancelledCount,
    required this.completedCount,
    required this.errors,
  });
}

class StaleOrderGroup {
  final String tier; // 'warning', 'stale', 'critical', 'dead'
  final String displayName;
  final List<Map<String, dynamic>> orders; // holds the order data maps
  final List<String> orderIds;
  final double totalValue;

  StaleOrderGroup({
    required this.tier,
    required this.displayName,
    required this.orders,
    required this.orderIds,
    required this.totalValue,
  });
}

class StaleOrderSummary {
  final List<StaleOrderGroup> groups;
  final int totalCount;
  final double totalValue;

  StaleOrderSummary({
    required this.groups,
    required this.totalCount,
    required this.totalValue,
  });
}

class StaleOrderResolutionService {
  StaleOrderResolutionService._();

  static const String tierWarning = 'warning';
  static const String tierStale = 'stale';
  static const String tierCritical = 'critical';
  static const String tierDead = 'dead';

  /// Categorizes active orders into the 4 stale tiers.
  static StaleOrderSummary getStaleOrderSummary(
    List<Map<String, dynamic>> rawOrders, {
    List<String>? orderIds,
    DateTime? now,
  }) {
    final referenceTime = now ?? DateTime.now().toUtc();

    final warningOrders = <Map<String, dynamic>>[];
    final warningIds = <String>[];
    double warningVal = 0.0;

    final staleOrders = <Map<String, dynamic>>[];
    final staleIds = <String>[];
    double staleVal = 0.0;

    final criticalOrders = <Map<String, dynamic>>[];
    final criticalIds = <String>[];
    double criticalVal = 0.0;

    final deadOrders = <Map<String, dynamic>>[];
    final deadIds = <String>[];
    double deadVal = 0.0;

    for (var i = 0; i < rawOrders.length; i++) {
      final order = rawOrders[i];
      final orderId = (orderIds != null && i < orderIds.length)
          ? orderIds[i]
          : (order['id']?.toString() ?? order['orderId']?.toString() ?? '');

      if (orderId.isEmpty) continue;

      // Exclude terminal orders (for Dine-In, only exclude if table is no longer actively occupied)
      final stage = PosOrderLifecycle.stageFromData(order);
      if (stage == PosOrderLifecycle.stageCancelled) continue;

      final orderType = PosOrderLifecycle.orderTypeFromData(order);
      if (orderType == AppConstants.orderTypeDineIn) {
        if (!PosOrderLifecycle.isActiveDineInTableOccupant(order)) {
          continue;
        }
      } else {
        if (stage == PosOrderLifecycle.stageCompleted) {
          continue;
        }
      }

      final minutes = PosOrderLifecycle.staleElapsedMinutes(order, now: referenceTime);
      final value = PosOrderLifecycle.totalAmountFromData(order);

      // Warning: 30m to 1h (30 to 59 minutes)
      // Stale: 1h to 4h (60 to 239 minutes)
      // Critical: 4h to 24h (240 to 1439 minutes)
      // Dead: >24h (>= 1440 minutes)
      if (minutes >= 1440) {
        deadOrders.add(order);
        deadIds.add(orderId);
        deadVal += value;
      } else if (minutes >= 240) {
        criticalOrders.add(order);
        criticalIds.add(orderId);
        criticalVal += value;
      } else if (minutes >= 60) {
        staleOrders.add(order);
        staleIds.add(orderId);
        staleVal += value;
      } else if (minutes >= 30) {
        warningOrders.add(order);
        warningIds.add(orderId);
        warningVal += value;
      }
    }

    final groups = [
      StaleOrderGroup(
        tier: tierDead,
        displayName: 'Dead (>24h)',
        orders: deadOrders,
        orderIds: deadIds,
        totalValue: deadVal,
      ),
      StaleOrderGroup(
        tier: tierCritical,
        displayName: 'Critical (4h - 24h)',
        orders: criticalOrders,
        orderIds: criticalIds,
        totalValue: criticalVal,
      ),
      StaleOrderGroup(
        tier: tierStale,
        displayName: 'Stale (1h - 4h)',
        orders: staleOrders,
        orderIds: staleIds,
        totalValue: staleVal,
      ),
      StaleOrderGroup(
        tier: tierWarning,
        displayName: 'Warning (30m - 1h)',
        orders: warningOrders,
        orderIds: warningIds,
        totalValue: warningVal,
      ),
    ];

    final totalCount = deadOrders.length +
        criticalOrders.length +
        staleOrders.length +
        warningOrders.length;
    final totalValue = deadVal + criticalVal + staleVal + warningVal;

    return StaleOrderSummary(
      groups: groups,
      totalCount: totalCount,
      totalValue: totalValue,
    );
  }

  /// Resolves a single order (cancel / complete / advance status).
  static Future<void> resolveSingleOrder({
    required String orderId,
    required Map<String, dynamic> data,
    required String resolution, // 'cancel', 'complete', 'advance'
    required PosMutationActor actor,
    String? reason,
    bool forceMode = false,
  }) async {
    await ConnectionUtils.requireOnline(action: 'resolve stale order');

    if (!actor.isManager && !actor.isSuperAdmin) {
      throw StateError('Manager or Admin access required to resolve stale orders.');
    }

    // Fetch fresh document to avoid acting on stale client-side snapshots
    Map<String, dynamic> currentData = data;
    try {
      final snap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(orderId)
          .get();
      if (snap.exists && snap.data() != null) {
        currentData = snap.data()!;
      }
    } catch (e) {
      debugPrint('StaleOrderResolution: fresh order fetch fallback to local data for order=$orderId: $e');
    }

    final stage = PosOrderLifecycle.stageFromData(currentData);
    if (stage == PosOrderLifecycle.stageCancelled) {
      return; // Already cancelled
    }

    final orderType = PosOrderLifecycle.orderTypeFromData(currentData);
    final status = currentData['status']?.toString();
    final terminalStatus = PosOrderLifecycle.terminalStatusForOrderType(orderType);

    if (!forceMode) {
      if (orderType == AppConstants.orderTypeDineIn) {
        if (!PosOrderLifecycle.isActiveDineInTableOccupant(currentData)) {
          return; // Already served and table clean
        }
      } else {
        final isTerminal = status == terminalStatus || status == 'completed';
        if (isTerminal || stage == PosOrderLifecycle.stageCompleted) {
          return; // Already completed
        }
      }
    }

    final isPaid = PosOrderLifecycle.isPaymentCaptured(currentData);

    if (resolution == 'cancel') {
      if (isPaid) {
        throw StateError('Cannot cancel a paid order. Please mark it complete instead.');
      }
      final operationId = 'stale_res_cancel_${orderId}_${DateTime.now().microsecondsSinceEpoch}';
      await PosFirestoreMutationService.instance.transitionOrder(
        orderId: orderId,
        action: '__kds_cancel_order__',
        operationId: operationId,
        actor: actor,
        reason: reason ?? 'Stale order cancelled via resolution panel',
      );

      final orderBranchIds = PosOrderLifecycle.branchIdsFromData(currentData);
      if (currentData['inventoryDeducted'] == true &&
          currentData['inventoryRestored'] != true) {
        unawaited(
          InventoryService().restoreForOrder(
            orderId: orderId,
            branchIds: orderBranchIds,
            recordedBy: actor.id,
          ).catchError((e) {
            debugPrint(
                '⚠️ StaleOrderResolution: Inventory restoration failed for order=$orderId: $e');
          }),
        );
      }
    } else if (resolution == 'complete') {
      if (!isPaid && !forceMode) {
        throw StateError('Cannot mark an unpaid order complete. Please collect payment or cancel it.');
      }
      final type = PosOrderLifecycle.orderTypeFromData(currentData);
      final terminalStatus = PosOrderLifecycle.terminalStatusForOrderType(type);
      final operationId = 'stale_res_complete_${orderId}_${DateTime.now().microsecondsSinceEpoch}';
      await PosFirestoreMutationService.instance.transitionOrder(
        orderId: orderId,
        action: terminalStatus,
        operationId: operationId,
        actor: actor,
        reason: reason ?? 'Stale order marked complete via resolution panel',
      );
    } else if (resolution == 'advance') {
      final actionInfo = PosOrderLifecycle.kdsPrimaryAction(currentData);
      final nextStatus = actionInfo?['nextStatus'];
      if (nextStatus == null || nextStatus.isEmpty) {
        throw StateError('This order cannot be advanced further.');
      }
      final operationId = 'stale_res_advance_${orderId}_${DateTime.now().microsecondsSinceEpoch}';
      await PosFirestoreMutationService.instance.transitionOrder(
        orderId: orderId,
        action: nextStatus,
        operationId: operationId,
        actor: actor,
        reason: reason ?? 'Stale order advanced status via resolution panel',
      );
    } else {
      throw ArgumentError('Unsupported resolution type: $resolution');
    }

    // ── Table Reconciliation ──
    final branchIds = PosOrderLifecycle.branchIdsFromData(currentData);
    final primaryBranchId = branchIds.isNotEmpty ? branchIds.first : '';
    final tableId = currentData['tableId']?.toString().trim();

    if (orderType == AppConstants.orderTypeDineIn &&
        primaryBranchId.isNotEmpty &&
        tableId != null &&
        tableId.isNotEmpty) {
      try {
        await PosFirestoreMutationService.instance.reconcileTable(
          branchId: primaryBranchId,
          tableId: tableId,
          reason: 'stale_order_resolution_$resolution',
          operationId:
              'reconcile_stale_${primaryBranchId}_${tableId}_${DateTime.now().microsecondsSinceEpoch}',
          actor: actor,
        );
      } catch (e, st) {
        // Table reconciliation is best-effort — the order mutation has already succeeded.
        debugPrint(
          'StaleOrderResolution: reconcileTable failed for order=$orderId '
          'table=$tableId branch=$primaryBranchId resolution=$resolution: $e',
        );
        if (kDebugMode) debugPrintStack(label: 'reconcileTable', stackTrace: st);
        // Best-effort fallback: re-reconcile without operationId
        try {
          await PosFirestoreMutationService.instance.reconcileTable(
            branchId: primaryBranchId,
            tableId: tableId,
            reason: 'stale_order_resolution_fallback',
            actor: actor,
          );
          debugPrint('StaleOrderResolution: reconcileTable fallback succeeded for table=$tableId');
        } catch (fallbackErr) {
          debugPrint(
            'StaleOrderResolution: reconcileTable fallback also failed '
            'for table=$tableId: $fallbackErr. Table may remain stuck — '
            'advise staff to use Force Clear Table from the floor plan.',
          );
        }
      }
    }
  }

  /// Bulk resolves dead stale orders (unpaid -> cancel, paid -> complete).
  static Future<BulkResolveResult> bulkResolveStaleOrders({
    required List<String> branchIds,
    required PosMutationActor actor,
    double minStaleHours = 24.0,
  }) async {
    await ConnectionUtils.requireOnline(action: 'bulk resolve stale orders');

    if (!actor.isManager && !actor.isSuperAdmin) {
      throw StateError('Manager or Admin access required to resolve stale orders.');
    }

    int cancelled = 0;
    int completed = 0;
    final errors = <String>[];

    try {
      final activeDocs = await _fetchActiveOrders(branchIds);
      final now = DateTime.now().toUtc();
      final threshold = Duration(minutes: (minStaleHours * 60).toInt());

      final toResolve = activeDocs.where((doc) {
        final data = doc.data();
        if (data == null) return false;
        final stage = PosOrderLifecycle.stageFromData(data);
        if (stage == PosOrderLifecycle.stageCancelled) return false;

        final orderType = PosOrderLifecycle.orderTypeFromData(data);
        if (orderType == AppConstants.orderTypeDineIn) {
          if (!PosOrderLifecycle.isActiveDineInTableOccupant(data)) return false;
        } else {
          if (stage == PosOrderLifecycle.stageCompleted) return false;
        }

        return PosOrderLifecycle.isStaleOrder(
          data,
          now: now,
          threshold: threshold,
        );
      }).toList();

      for (final doc in toResolve) {
        final data = doc.data();
        if (data == null) continue;
        final orderId = doc.id;

        // Skip if status was updated concurrently
        final currentStage = PosOrderLifecycle.stageFromData(data);
        if (currentStage == PosOrderLifecycle.stageCancelled) continue;

        final orderType = PosOrderLifecycle.orderTypeFromData(data);
        if (orderType == AppConstants.orderTypeDineIn) {
          if (!PosOrderLifecycle.isActiveDineInTableOccupant(data)) continue;
        } else {
          if (currentStage == PosOrderLifecycle.stageCompleted) continue;
        }

        final isPaid = PosOrderLifecycle.isPaymentCaptured(data);

        try {
          if (isPaid) {
            await resolveSingleOrder(
              orderId: orderId,
              data: data,
              resolution: 'complete',
              actor: actor,
              reason: 'Bulk auto-resolved stale order (marked complete)',
              forceMode: true,
            );
            completed++;
          } else {
            await resolveSingleOrder(
              orderId: orderId,
              data: data,
              resolution: 'cancel',
              actor: actor,
              reason: 'Bulk auto-resolved stale order (cancelled)',
              forceMode: true,
            );
            cancelled++;
          }
        } catch (e) {
          // Bug 10 fix: log per-order failures so developers can diagnose
          // partial bulk resolve failures in the debug console.
          final errMsg = 'Order $orderId: $e';
          errors.add(errMsg);
          debugPrint('StaleOrderResolution bulk: $errMsg');
        }
      }
    } catch (e) {
      errors.add('Bulk query failed: $e');
    }

    return BulkResolveResult(
      cancelledCount: cancelled,
      completedCount: completed,
      errors: errors,
    );
  }

  /// Fetch active orders using the exact chunked strategy of PosOrderQueryService,
  /// plus occupied table orders discovered directly from branch table state.
  static Future<List<DocumentSnapshot<Map<String, dynamic>>>> _fetchActiveOrders(
    List<String> branchIds,
  ) async {
    final cleanBranchIds = PosOrderQueryService.normalizeBranchIds(branchIds);
    if (cleanBranchIds.isEmpty) return const [];

    final ordersRef = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .withConverter<Map<String, dynamic>>(
          fromFirestore: (snapshot, _) => snapshot.data() ?? {},
          toFirestore: (value, _) => value,
        );

    final futures = <Future<QuerySnapshot<Map<String, dynamic>>>>[];
    final branchChunks = PosOrderQueryService.chunks(cleanBranchIds, 10);
    final statusChunks = PosOrderQueryService.chunks(
      PosOrderQueryService.activeOperationalStatuses,
      10,
    );

    for (final branchChunk in branchChunks) {
      for (final statusChunk in statusChunks) {
        var query = PosOrderQueryService.applyBranchFilter(ordersRef, branchChunk)
            .where('status', whereIn: statusChunk);
        futures.add(query.get());
      }
    }

    final snapshots = await Future.wait(futures);
    final byId = <String, DocumentSnapshot<Map<String, dynamic>>>{};
    for (final snap in snapshots) {
      for (final doc in snap.docs) {
        byId[doc.id] = doc;
      }
    }

    // Also discover any active table orders on occupied tables
    for (final branchId in cleanBranchIds) {
      try {
        final branchDoc = await FirebaseFirestore.instance
            .collection(AppConstants.collectionBranch)
            .doc(branchId)
            .get();
        if (branchDoc.exists) {
          final data = branchDoc.data() ?? {};
          final rawTables = data['Tables'] ?? data['tables'];
          if (rawTables is Map) {
            final tableOrderIds = <String>{};
            for (final tableEntry in rawTables.values) {
              if (tableEntry is Map && tableEntry['status'] == 'occupied') {
                final currentId = tableEntry['currentOrderId']?.toString().trim();
                if (currentId != null && currentId.isNotEmpty) {
                  tableOrderIds.add(currentId);
                }
                final activeIds = tableEntry['activeOrderIds'];
                if (activeIds is Iterable) {
                  for (final id in activeIds) {
                    final cleanId = id?.toString().trim();
                    if (cleanId != null && cleanId.isNotEmpty) {
                      tableOrderIds.add(cleanId);
                    }
                  }
                }
              }
            }
            for (final orderId in tableOrderIds) {
              if (!byId.containsKey(orderId)) {
                final orderDoc = await ordersRef.doc(orderId).get();
                if (orderDoc.exists && orderDoc.data() != null) {
                  byId[orderId] = orderDoc;
                }
              }
            }
          }
        }
      } catch (e) {
        debugPrint('StaleOrderResolution: failed to fetch occupied tables for branch=$branchId: $e');
      }
    }

    return byId.values.toList();
  }
}
