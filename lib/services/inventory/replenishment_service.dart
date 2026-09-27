import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/inventory/stock_status.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../utils/safe_firestore_value.dart';
import '../pos/bulk_order_service.dart';
import '../core/branch_query_snapshot_helper.dart';
import 'offline_inventory_queue.dart';
import 'package:rxdart/rxdart.dart';

/// ═══════════════════════════════════════════════════════════════════════════
/// REPLENISHMENT SERVICE
/// ═══════════════════════════════════════════════════════════════════════════
/// Industry-grade PAR level monitoring, reorder suggestion engine, and
/// global stock visibility across the branch network.
///
/// Key capabilities:
///   • Real-time PAR level monitoring with urgency scoring
///   • Reorder suggestion generation (quantity to reach PAR)
///   • Global stock grid data (all ingredients × all branches)
///   • Branch order lifecycle (draft → submitted → approved → fulfilled)
///   • Inter-branch stock lookup for transfer decisions
/// ═══════════════════════════════════════════════════════════════════════════
class ReplenishmentService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final BulkOrderService _bulkOrderService = BulkOrderService();

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _db.collection(AppConstants.collectionIngredients);

  CollectionReference<Map<String, dynamic>> get _branchCol =>
      _db.collection(AppConstants.collectionBranch);

  CollectionReference<Map<String, dynamic>> get _branchOrdersCol =>
      _db.collection(AppConstants.collectionBranchOrders);

  List<IngredientModel> _safeIngredientModels(
    Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    String operation,
  ) {
    final ingredients = <IngredientModel>[];
    for (final doc in docs) {
      try {
        final ingredient = IngredientModel.fromFirestore(doc);
        if (ingredient.isActive) ingredients.add(ingredient);
      } catch (error) {
        debugPrint('$operation skipped malformed ingredient ${doc.id}: $error');
      }
    }
    return ingredients;
  }

  List<String> _visibleBranchIds({
    required List<String> branchIds,
    required Map<String, String> branchNames,
    required bool isSuperAdmin,
    required Iterable<IngredientModel> ingredients,
  }) {
    final scoped = BranchQuerySnapshotHelper.normalizeBranchIds(branchIds);
    if (scoped.isNotEmpty) return scoped;

    if (isSuperAdmin && branchNames.isNotEmpty) {
      return BranchQuerySnapshotHelper.normalizeBranchIds(branchNames.keys);
    }

    final fromIngredients = <String>{};
    for (final ingredient in ingredients) {
      fromIngredients.addAll(ingredient.branchIds);
    }
    return BranchQuerySnapshotHelper.normalizeBranchIds(fromIngredients);
  }

  Stream<Map<String, Map<String, double>>> _reservationMapStream(
    List<String> branchIds,
    String operation,
  ) {
    final scoped = BranchQuerySnapshotHelper.normalizeBranchIds(branchIds);
    if (scoped.isEmpty) {
      return Stream.value(<String, Map<String, double>>{});
    }

    final streams = scoped.map((branchId) {
      return _bulkOrderService
          .streamIngredientReservationMap(branchId)
          .onErrorReturnWith((error, stackTrace) {
        debugPrint(
            '$operation reservation stream failed for $branchId: $error');
        return <String, double>{};
      });
    }).toList();

    return Rx.combineLatestList<Map<String, double>>(streams).map((maps) {
      final combined = <String, Map<String, double>>{};
      for (var i = 0; i < scoped.length; i++) {
        final branchId = scoped[i];
        final map = i < maps.length ? maps[i] : <String, double>{};
        for (final entry in map.entries) {
          final value = entry.value;
          if (!value.isFinite || value <= 0) continue;
          combined.putIfAbsent(entry.key, () => {})[branchId] = value;
        }
      }
      return combined;
    }).onErrorReturnWith((error, stackTrace) {
      debugPrint('$operation reservation merge failed: $error');
      return <String, Map<String, double>>{};
    });
  }

  List<IngredientModel> _applyReservations(
    List<IngredientModel> ingredients,
    Map<String, Map<String, double>> reservations,
  ) {
    if (reservations.isEmpty) return ingredients;
    return ingredients.map((ingredient) {
      final reservedByBranch = reservations[ingredient.id];
      if (reservedByBranch == null || reservedByBranch.isEmpty) {
        return ingredient;
      }
      return ingredient.copyWith(
        branchReservedStocks: {
          ...ingredient.branchReservedStocks,
          ...reservedByBranch,
        },
      );
    }).toList();
  }

  // ─── GLOBAL STOCK VISIBILITY ──────────────────────────────────────────────

  /// Stream all active ingredients with full per-branch stock breakdown.
  /// Used by the Network Stock Grid to show stock across all branches.
  Stream<List<NetworkStockSummary>> streamNetworkStock({
    required List<String> branchIds,
    required Map<String, String> branchNames,
    bool isSuperAdmin = false,
  }) {
    final q = _ingredientsCol.where('isActive', isEqualTo: true);

    final ingredientsStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Network stock ingredients',
    ).map((snap) {
      return _safeIngredientModels(snap.docs, 'Network stock');
    });

    final reservationBranchIds = _visibleBranchIds(
      branchIds: branchIds,
      branchNames: branchNames,
      isSuperAdmin: isSuperAdmin,
      ingredients: const <IngredientModel>[],
    );

    final mergedStream = Rx.combineLatest2(
      ingredientsStream,
      _reservationMapStream(reservationBranchIds, 'Network stock'),
      _applyReservations,
    );

    return mergedStream.map((ingredients) {
      final visibleBranches = _visibleBranchIds(
        branchIds: branchIds,
        branchNames: branchNames,
        isSuperAdmin: isSuperAdmin,
        ingredients: ingredients,
      );

      return ingredients.map((ing) {
        final relevantBranches = visibleBranches.isEmpty
            ? ing.branchIds
            : visibleBranches
                .where((id) => ing.branchIds.contains(id))
                .toList();

        final perBranch = <String, StockBreakdown>{};
        double totalOnHand = 0, totalReserved = 0, totalInTransit = 0;
        StockStatus worstStatus = StockStatus.normal;

        for (final bid in relevantBranches) {
          final breakdown = ing.getStockBreakdown(
            bid,
            branchName: branchNames[bid] ?? bid,
          );
          perBranch[bid] = breakdown;
          totalOnHand += breakdown.onHand;
          totalReserved += breakdown.reserved;
          totalInTransit += breakdown.inTransit;

          if (breakdown.status.severityIndex < worstStatus.severityIndex) {
            worstStatus = breakdown.status;
          }
        }

        return NetworkStockSummary(
          ingredientId: ing.id,
          ingredientName: ing.name,
          category: ing.category,
          unit: ing.unit,
          costPerUnit: ing.costPerUnit,
          totalOnHand: totalOnHand,
          totalReserved: totalReserved,
          totalInTransit: totalInTransit,
          totalAvailable: (totalOnHand -
              totalReserved), // Removed clamp to surface negative stock anomalies
          perBranch: perBranch,
          worstStatus: worstStatus,
        );
      }).toList()
        ..sort((a, b) {
          // Sort by worst status first (most urgent), then by name
          final cmp = a.worstStatus.severityIndex
              .compareTo(b.worstStatus.severityIndex);
          return cmp != 0 ? cmp : a.ingredientName.compareTo(b.ingredientName);
        });
    }).onErrorReturnWith((error, stackTrace) {
      debugPrint('Network stock stream failed: $error');
      return <NetworkStockSummary>[];
    });
  }

  // ─── PAR LEVEL MONITORING ─────────────────────────────────────────────────

  /// Stream ingredients that are at or below their PAR level for given branches.
  /// Returns reorder suggestions sorted by urgency.
  Stream<List<ReorderSuggestion>> streamReorderSuggestions({
    required List<String> branchIds,
    required Map<String, String> branchNames,
    bool isSuperAdmin = false,
  }) {
    final q = _ingredientsCol.where('isActive', isEqualTo: true);

    final ingredientsStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Reorder suggestions',
    ).map((snap) {
      return _safeIngredientModels(snap.docs, 'Reorder suggestions');
    });

    final visibleBranches = _visibleBranchIds(
      branchIds: branchIds,
      branchNames: branchNames,
      isSuperAdmin: isSuperAdmin,
      ingredients: const <IngredientModel>[],
    );

    final mergedStream = Rx.combineLatest2(
      ingredientsStream,
      _reservationMapStream(visibleBranches, 'Reorder suggestions'),
      _applyReservations,
    );

    return mergedStream.map((ingredients) {
      final suggestions = <ReorderSuggestion>[];
      // ... rest of the method logic ...

      final targetBranches = _visibleBranchIds(
        branchIds: branchIds,
        branchNames: branchNames,
        isSuperAdmin: isSuperAdmin,
        ingredients: ingredients,
      );
      for (final ing in ingredients) {
        for (final bid in targetBranches) {
          if (!ing.branchIds.contains(bid)) continue;

          final breakdown =
              ing.getStockBreakdown(bid, branchName: branchNames[bid] ?? bid);

          // Only suggest reorder if below PAR or at reorder point
          final needsReorder = breakdown.status == StockStatus.outOfStock ||
              breakdown.status == StockStatus.critical ||
              breakdown.status == StockStatus.low ||
              breakdown.status == StockStatus.belowPar;

          if (!needsReorder) continue;

          final suggestedQty = breakdown.reorderSuggestion;
          if (suggestedQty <= 0 &&
              breakdown.status != StockStatus.outOfStock &&
              breakdown.reorderPoint <= 0) {
            continue;
          }

          final effectiveSuggested = suggestedQty > 0
              ? suggestedQty
              : (breakdown.reorderPoint > 0 ? breakdown.reorderPoint : 1.0);

          suggestions.add(ReorderSuggestion(
            ingredientId: ing.id,
            ingredientName: ing.name,
            branchId: bid,
            branchName: branchNames[bid] ?? bid,
            unit: ing.unit,
            currentAvailable: breakdown.available,
            parLevel: breakdown.parLevel,
            reorderPoint: breakdown.reorderPoint,
            suggestedQuantity: effectiveSuggested,
            estimatedCost: effectiveSuggested * ing.costPerUnit,
            currentStatus: breakdown.status,
          ));
        }
      }

      // Sort by urgency (out of stock first, then critical, etc.)
      suggestions.sort((a, b) {
        final cmp = a.currentStatus.severityIndex
            .compareTo(b.currentStatus.severityIndex);
        return cmp != 0 ? cmp : b.estimatedCost.compareTo(a.estimatedCost);
      });

      return suggestions;
    }).onErrorReturnWith((error, stackTrace) {
      debugPrint('Reorder suggestions stream failed: $error');
      return <ReorderSuggestion>[];
    });
  }

  // ─── BRANCH ORDERS ────────────────────────────────────────────────────────

  /// Create a branch replenishment order (request stock from CK).
  Future<String> createBranchOrder({
    required String branchId,
    required String branchName,
    required String targetSourceId, // CK or sibling branch ID
    required String targetSourceName,
    required List<Map<String, dynamic>> items,
    required String createdBy,
    String? notes,
  }) async {
    if (items.isEmpty) throw Exception('Order must contain at least one item');
    if (!await ConnectionUtils.hasInternetConnection()) {
      return OfflineInventoryQueue.queueOperation(
        type: 'replenishment.create_branch_order',
        branchIds: [branchId, targetSourceId],
        createdBy: createdBy,
        description: 'Create replenishment order',
        idempotencyKey:
            'replenishment_create_${branchId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'branchIds': [branchId],
          'branchName': branchName,
          'targetSourceId': targetSourceId,
          'targetSourceName': targetSourceName,
          'items': items,
          'createdBy': createdBy,
          'notes': notes,
        },
      );
    }

    final orderNumber = await _generateOrderNumber(branchId);
    double totalEstimatedCost = 0;

    final sanitizedItems = items.map((item) {
      final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
      final cost = (item['costPerUnit'] as num?)?.toDouble() ?? 0;
      totalEstimatedCost += qty * cost;
      return {
        'ingredientId': item['ingredientId'] ?? '',
        'ingredientName': item['ingredientName'] ?? '',
        'quantity': qty,
        'unit': item['unit'] ?? 'pieces',
        'costPerUnit': cost,
        'parLevel': (item['parLevel'] as num?)?.toDouble() ?? 0,
        'currentStock': (item['currentStock'] as num?)?.toDouble() ?? 0,
      };
    }).toList();

    final doc = _branchOrdersCol.doc();
    await doc.set({
      'orderNumber': orderNumber,
      'branchIds': [branchId],
      'branchName': branchName,
      'targetSourceId': targetSourceId,
      'targetSourceName': targetSourceName,
      'status': AppConstants.branchOrderStatusDraft,
      'items': sanitizedItems,
      'totalEstimatedCost': totalEstimatedCost,
      'notes': notes ?? '',
      'createdBy': createdBy,
      'createdAt': FieldValue.serverTimestamp(),
      'submittedAt': null,
      'approvedBy': null,
      'approvedAt': null,
      'fulfilledAt': null,
      'rejectedBy': null,
      'rejectedAt': null,
      'rejectionReason': null,
      'transferId': null, // Linked transfer ID when fulfilled
    });

    debugPrint('✅ Branch order ${doc.id} created ($orderNumber)');
    return doc.id;
  }

  /// Submit a draft branch order for approval.
  Future<void> submitBranchOrder({
    required String orderId,
    required String submittedBy,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'replenishment.submit_branch_order',
        createdBy: submittedBy,
        description: 'Submit replenishment order $orderId',
        idempotencyKey: 'replenishment_submit_$orderId',
        payload: {
          'orderId': orderId,
          'submittedBy': submittedBy,
        },
      );
      return;
    }
    await _branchOrdersCol.doc(orderId).update({
      'status': AppConstants.branchOrderStatusSubmitted,
      'submittedBy': submittedBy,
      'submittedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Approve a branch order (CK side).
  Future<void> approveBranchOrder({
    required String orderId,
    required String approvedBy,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'replenishment.approve_branch_order',
        createdBy: approvedBy,
        description: 'Approve replenishment order $orderId',
        idempotencyKey: 'replenishment_approve_$orderId',
        payload: {
          'orderId': orderId,
          'approvedBy': approvedBy,
        },
      );
      return;
    }
    await _branchOrdersCol.doc(orderId).update({
      'status': AppConstants.branchOrderStatusApproved,
      'approvedBy': approvedBy,
      'approvedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Reject a branch order.
  Future<void> rejectBranchOrder({
    required String orderId,
    required String rejectedBy,
    String? reason,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'replenishment.reject_branch_order',
        createdBy: rejectedBy,
        description: 'Reject replenishment order $orderId',
        idempotencyKey: 'replenishment_reject_$orderId',
        payload: {
          'orderId': orderId,
          'rejectedBy': rejectedBy,
          'reason': reason,
        },
      );
      return;
    }
    await _branchOrdersCol.doc(orderId).update({
      'status': AppConstants.branchOrderStatusRejected,
      'rejectedBy': rejectedBy,
      'rejectedAt': FieldValue.serverTimestamp(),
      'rejectionReason': reason ?? 'Order rejected',
    });
  }

  /// Mark a branch order as fulfilled (link to transfer).
  Future<void> fulfillBranchOrder({
    required String orderId,
    required String transferId,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'replenishment.fulfill_branch_order',
        description: 'Fulfill replenishment order $orderId',
        idempotencyKey: 'replenishment_fulfill_$orderId',
        payload: {
          'orderId': orderId,
          'transferId': transferId,
        },
      );
      return;
    }
    await _branchOrdersCol.doc(orderId).update({
      'status': AppConstants.branchOrderStatusFulfilled,
      'transferId': transferId,
      'fulfilledAt': FieldValue.serverTimestamp(),
    });
  }

  /// Stream branch orders for a specific branch.
  Stream<List<Map<String, dynamic>>> streamBranchOrders({
    required String branchId,
    String? statusFilter,
  }) {
    Query<Map<String, dynamic>> q =
        _branchOrdersCol.where('branchIds', arrayContains: branchId);

    if (statusFilter != null && statusFilter.isNotEmpty) {
      q = q.where('status', isEqualTo: statusFilter);
    }

    return q.snapshots().map((snap) {
      final list = snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
      list.sort((a, b) {
        final da = SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
        final db = SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
        return db.compareTo(da);
      });
      return list;
    });
  }

  /// Stream all submitted orders (for CK approval queue).
  Stream<List<Map<String, dynamic>>> streamPendingApprovalOrders({
    String? targetSourceId,
    bool isSuperAdmin = false,
  }) {
    Query<Map<String, dynamic>> q = _branchOrdersCol.where('status',
        isEqualTo: AppConstants.branchOrderStatusSubmitted);

    if (targetSourceId != null && targetSourceId.isNotEmpty && !isSuperAdmin) {
      q = q.where('targetSourceId', isEqualTo: targetSourceId);
    }

    return q.snapshots().map((snap) {
      final list = snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
      list.sort((a, b) {
        final da = SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
        final db = SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
        return db.compareTo(da);
      });
      return list;
    });
  }

  // ─── PAR LEVEL MANAGEMENT ─────────────────────────────────────────────────

  /// Update PAR level for an ingredient at a specific branch.
  Future<void> updateParLevel({
    required String ingredientId,
    required String branchId,
    required double parLevel,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'replenishment.update_par_level',
        branchIds: [branchId],
        description: 'Update PAR level for $ingredientId',
        idempotencyKey:
            'par_${ingredientId}_${branchId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'ingredientId': ingredientId,
          'branchIds': [branchId],
          'parLevel': parLevel,
        },
      );
      return;
    }
    await _ingredientsCol.doc(ingredientId).update({
      'branchParLevels.$branchId': parLevel,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Batch update PAR levels for multiple ingredients.
  Future<void> batchUpdateParLevels({
    required String branchId,
    required Map<String, double> parLevels, // ingredientId → parLevel
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'replenishment.batch_update_par_levels',
        branchIds: [branchId],
        description: 'Batch update PAR levels',
        idempotencyKey:
            'par_batch_${branchId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'branchIds': [branchId],
          'parLevels': parLevels,
        },
      );
      return;
    }
    final batch = _db.batch();
    for (final entry in parLevels.entries) {
      batch.update(_ingredientsCol.doc(entry.key), {
        'branchParLevels.$branchId': entry.value,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  // ─── SIBLING BRANCH STOCK LOOKUP ──────────────────────────────────────────

  /// Get stock for a specific ingredient across all branches (for inter-branch transfer decisions).
  Future<Map<String, StockBreakdown>> getIngredientStockAcrossBranches({
    required String ingredientId,
    required Map<String, String> branchNames,
  }) async {
    final snap = await _ingredientsCol.doc(ingredientId).get();
    if (!snap.exists) return {};

    final ing = IngredientModel.fromFirestore(snap);
    final result = <String, StockBreakdown>{};

    for (final bid in ing.branchIds) {
      result[bid] =
          ing.getStockBreakdown(bid, branchName: branchNames[bid] ?? bid);
    }

    return result;
  }

  /// Get all branch names (for display purposes).
  Future<Map<String, String>> getBranchNames() async {
    final snap = await _branchCol.get();
    final map = <String, String>{};
    for (final doc in snap.docs) {
      final data = doc.data();
      map[doc.id] = (data['name'] ?? data['branchName'] ?? doc.id).toString();
    }
    return map;
  }

  /// Stream all branch names (reactive UI update).
  Stream<Map<String, String>> streamBranchNames() {
    return _branchCol.snapshots().map((snap) {
      final map = <String, String>{};
      for (final doc in snap.docs) {
        final data = doc.data();
        map[doc.id] = (data['name'] ?? data['branchName'] ?? doc.id).toString();
      }
      return map;
    }).onErrorReturnWith((error, stackTrace) {
      debugPrint('Branch name stream failed: $error');
      return <String, String>{};
    });
  }

  /// Get branch info (id → {name, isCentralKitchen}).
  Future<Map<String, Map<String, dynamic>>> getBranchInfo() async {
    final snap = await _branchCol.get();
    final map = <String, Map<String, dynamic>>{};
    for (final doc in snap.docs) {
      final data = doc.data();
      map[doc.id] = {
        'name': (data['name'] ?? data['branchName'] ?? doc.id).toString(),
        'isCentralKitchen': data['isCentralKitchen'] == true,
      };
    }
    return map;
  }

  // ─── HELPERS ──────────────────────────────────────────────────────────────

  Future<String> _generateOrderNumber(String branchId) async {
    final now = DateTime.now();
    final prefix = 'BO-${now.year}-${now.month.toString().padLeft(2, '0')}';
    final snap = await _branchOrdersCol
        .where('branchIds', arrayContains: branchId)
        .get();
    return '$prefix-${(snap.docs.length + 1).toString().padLeft(3, '0')}';
  }
}
