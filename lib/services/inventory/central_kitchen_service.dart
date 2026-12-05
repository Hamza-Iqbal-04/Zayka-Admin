import 'dart:async';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../utils/safe_firestore_value.dart';
import 'offline_inventory_queue.dart';

/// ═══════════════════════════════════════════════════════════════════════════
/// CENTRAL KITCHEN SERVICE
/// ═══════════════════════════════════════════════════════════════════════════
/// Handles stock transfers between the Central Kitchen and branches.
/// All stock operations use Firestore transactions for atomicity:
///   • Deduct from source branch's branchStocks[sourceBranchId]
///   • Add to destination branch's branchStocks[destBranchId]
///   • Create two stock_movements records (transfer_out + transfer_in)
///   • Update transfer document status
/// ═══════════════════════════════════════════════════════════════════════════
class CentralKitchenService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final FirebaseFunctions _functions = FirebaseFunctions.instance;

  CollectionReference<Map<String, dynamic>> get _transfersCol =>
      _db.collection(AppConstants.collectionStockTransfers);

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _db.collection(AppConstants.collectionIngredients);

  CollectionReference<Map<String, dynamic>> get _movementsCol =>
      _db.collection(AppConstants.collectionStockMovements);

  CollectionReference<Map<String, dynamic>> get _branchCol =>
      _db.collection(AppConstants.collectionBranch);

  CollectionReference<Map<String, dynamic>> get _menuItemsCol =>
      _db.collection(AppConstants.collectionMenuItems);

  List<String> _normalizeIds(Iterable<dynamic> ids) {
    return ids
        .map((id) => id.toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
  }

  List<List<T>> _chunks<T>(List<T> values, int size) {
    final chunks = <List<T>>[];
    for (var i = 0; i < values.length; i += size) {
      chunks.add(values.sublist(i, min(i + size, values.length)));
    }
    return chunks;
  }

  Map<String, dynamic> _docDataWithCanonicalId(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    return {...doc.data(), 'id': doc.id};
  }

  Map<String, dynamic> _snapshotDataWithCanonicalId(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    return {...?doc.data(), 'id': doc.id};
  }


  Map<String, double> _ingredientQuantities(
    List<Map<String, dynamic>> items,
  ) {
    final totals = <String, double>{};
    for (final item in items) {
      final itemType =
          (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
              .toString();
      if (itemType != AppConstants.transferItemTypeIngredient) continue;
      final ingredientId = (item['ingredientId'] ?? '').toString().trim();
      if (ingredientId.isEmpty) continue;
      final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
      totals[ingredientId] = (totals[ingredientId] ?? 0) + qty;
    }
    return totals;
  }

  bool _transferMatchesScope(
    Map<String, dynamic> data,
    List<String> branchIds,
  ) {
    final scope = _normalizeIds(branchIds);
    if (scope.isEmpty) return true;
    final participants = _normalizeIds([
      ...(data['branchIds'] as List? ?? const []),
      data['sourceBranchId'],
      data['destinationBranchId'],
    ]);
    return participants.any(scope.contains);
  }

  List<Map<String, dynamic>> _sortTransfers(
    Iterable<Map<String, dynamic>> transfers,
  ) {
    final list = transfers.toList();
    list.sort((a, b) {
      final da = SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
      final db = SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
      return db.compareTo(da);
    });
    return list;
  }

  List<Map<String, dynamic>> _mapTransferSnapshot(
    QuerySnapshot<Map<String, dynamic>> snap, {
    List<String> branchIds = const [],
    String? statusFilter,
    String? transferTypeFilter,
  }) {
    return _sortTransfers(snap.docs.map(_docDataWithCanonicalId)).where((t) {
      if (statusFilter != null &&
          statusFilter.isNotEmpty &&
          t['status'] != statusFilter) {
        return false;
      }
      if (transferTypeFilter != null &&
          transferTypeFilter.isNotEmpty &&
          t['transferType'] != transferTypeFilter) {
        return false;
      }
      return _transferMatchesScope(t, branchIds);
    }).toList();
  }

  Future<Map<String, dynamic>> _callTransferFunction(
    String name,
    Map<String, dynamic> payload,
  ) async {
    final callable = _functions.httpsCallable(name);
    final response = await callable.call(payload);
    final data = response.data;
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return <String, dynamic>{};
  }

  Future<bool> _useServerTransferCallables() async => true;

  String _operationId(String prefix, [String? stableId]) {
    final suffix = stableId?.trim().isNotEmpty == true
        ? stableId!.trim()
        : DateTime.now().microsecondsSinceEpoch.toString();
    return '${prefix}_$suffix';
  }

  Stream<List<Map<String, dynamic>>> _watchTransferQueries(
    List<Query<Map<String, dynamic>>> queries, {
    List<String> branchIds = const [],
    String? statusFilter,
    String? transferTypeFilter,
  }) {
    if (queries.isEmpty) return Stream.value(<Map<String, dynamic>>[]);

    late final StreamController<List<Map<String, dynamic>>> controller;
    final latest = <int, List<Map<String, dynamic>>>{};
    final subscriptions = <StreamSubscription>[];

    void emit() {
      final byId = <String, Map<String, dynamic>>{};
      for (final list in latest.values) {
        for (final transfer in list) {
          final id = (transfer['id'] ?? '').toString();
          if (id.isNotEmpty) byId[id] = transfer;
        }
      }
      final filtered = byId.values.where((t) {
        if (statusFilter != null &&
            statusFilter.isNotEmpty &&
            t['status'] != statusFilter) {
          return false;
        }
        if (transferTypeFilter != null &&
            transferTypeFilter.isNotEmpty &&
            t['transferType'] != transferTypeFilter) {
          return false;
        }
        return _transferMatchesScope(t, branchIds);
      });
      if (!controller.isClosed) controller.add(_sortTransfers(filtered));
    }

    controller = StreamController<List<Map<String, dynamic>>>(
      onListen: () {
        for (var i = 0; i < queries.length; i++) {
          subscriptions.add(queries[i].snapshots().listen((snap) {
            latest[i] = snap.docs.map(_docDataWithCanonicalId).toList();
            emit();
          }, onError: (Object error, StackTrace stackTrace) {
            debugPrint('Central kitchen transfer stream chunk failed: $error');
            latest[i] = <Map<String, dynamic>>[];
            emit();
          }));
        }
      },
      onCancel: () async {
        for (final sub in subscriptions) {
          await sub.cancel();
        }
        subscriptions.clear();
      },
    );
    return controller.stream;
  }

  Future<List<Map<String, dynamic>>> _fetchTransfersForScope(
    List<String> branchIds, {
    bool isSuperAdmin = false,
  }) async {
    final scopedBranchIds = _normalizeIds(branchIds);
    if (scopedBranchIds.isEmpty && !isSuperAdmin) {
      return <Map<String, dynamic>>[];
    }

    final byId = <String, Map<String, dynamic>>{};
    if (scopedBranchIds.isEmpty) {
      final snap = await _transfersCol.get();
      for (final doc in snap.docs) {
        byId[doc.id] = _docDataWithCanonicalId(doc);
      }
    } else {
      for (final chunk in _chunks(scopedBranchIds, 10)) {
        final snap = chunk.length == 1
            ? await _transfersCol
                .where('branchIds', arrayContains: chunk.first)
                .get()
            : await _transfersCol
                .where('branchIds', arrayContainsAny: chunk)
                .get();
        for (final doc in snap.docs) {
          final data = _docDataWithCanonicalId(doc);
          if (_transferMatchesScope(data, scopedBranchIds)) {
            byId[doc.id] = data;
          }
        }
      }
    }

    return _sortTransfers(byId.values);
  }

  // ─── TRANSFER CREATION ───────────────────────────────────────────────────

  /// Creates a new stock transfer (pending status).
  /// Items are NOT moved until the transfer is approved/dispatched.
  Future<String> createTransfer({
    required String sourceBranchId,
    required String sourceBranchName,
    required String destinationBranchId,
    required String destinationBranchName,
    required String transferType,
    required List<Map<String, dynamic>> items,
    required String createdBy,
    String? notes,
    String? operationId,
  }) async {
    final v2OperationId = operationId ?? _operationId(
      'ck_v2_create_${sourceBranchId}_${destinationBranchId}',
    );
    if (!await ConnectionUtils.hasInternetConnection()) {
      return OfflineInventoryQueue.queueOperation(
        type: 'central_kitchen.create_transfer',
        branchIds: [sourceBranchId, destinationBranchId],
        createdBy: createdBy,
        description: 'Create stock transfer',
        idempotencyKey: v2OperationId,
        payload: {
          'sourceBranchId': sourceBranchId,
          'sourceBranchName': sourceBranchName,
          'destinationBranchId': destinationBranchId,
          'destinationBranchName': destinationBranchName,
          'transferType': transferType,
          'items': items,
          'createdBy': createdBy,
          'notes': notes,
          'operationId': v2OperationId,
        },
      );
    }
    final result = await _callTransferFunction('ckCreateTransferV2', {
      'sourceBranchId': sourceBranchId,
      'sourceBranchName': sourceBranchName,
      'destinationBranchId': destinationBranchId,
      'destinationBranchName': destinationBranchName,
      'transferType': transferType,
      'items': items,
      'createdBy': createdBy,
      'notes': notes,
      'operationId': v2OperationId,
    });
    return (result['transferNumber'] ?? result['transferId'] ?? '').toString();
  }

  // ─── APPROVE & DISPATCH ──────────────────────────────────────────────────

  /// Approves a pending transfer and executes the stock movement atomically via V2 server callable.
  Future<void> approveAndDispatch({
    required String transferId,
    required String approvedBy,
    String? operationId,
  }) async {
    final v2OperationId = operationId ?? _operationId('ck_v2_dispatch', transferId);
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'central_kitchen.approve_dispatch',
        createdBy: approvedBy,
        description: 'Dispatch transfer $transferId',
        idempotencyKey: v2OperationId,
        payload: {
          'transferId': transferId,
          'approvedBy': approvedBy,
          'operationId': v2OperationId,
        },
      );
      return;
    }
    await _callTransferFunction('ckDispatchTransferV2', {
      'transferId': transferId,
      'approvedBy': approvedBy,
      'operationId': v2OperationId,
    });
  }

  // ─── RECEIVE ─────────────────────────────────────────────────────────────

  /// Marks an in-transit transfer as received via V2 server callable.
  Future<void> receiveTransfer({
    required String transferId,
    required String receivedBy,
    String? notes,
    List<Map<String, dynamic>>? receivedItems,
    String? operationId,
  }) async {
    final v2OperationId = operationId ?? _operationId('ck_v2_receive', transferId);
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'central_kitchen.receive',
        createdBy: receivedBy,
        description: 'Receive transfer $transferId',
        idempotencyKey: v2OperationId,
        payload: {
          'transferId': transferId,
          'receivedBy': receivedBy,
          'notes': notes,
          if (receivedItems != null) 'receivedItems': receivedItems,
          'operationId': v2OperationId,
        },
      );
      return;
    }
    await _callTransferFunction('ckReceiveTransferV2', {
      'transferId': transferId,
      'receivedBy': receivedBy,
      'notes': notes,
      if (receivedItems != null) 'receivedItems': receivedItems,
      'operationId': v2OperationId,
    });
  }

  // ─── CANCEL ──────────────────────────────────────────────────────────────

  /// Cancels a transfer via V2 server callable with automatic stock rollback.
  Future<void> cancelTransfer({
    required String transferId,
    required String cancelledBy,
    String? reason,
    String? operationId,
  }) async {
    final v2OperationId = operationId ?? _operationId('ck_v2_cancel', transferId);
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'central_kitchen.cancel',
        createdBy: cancelledBy,
        description: 'Cancel transfer $transferId',
        idempotencyKey: v2OperationId,
        payload: {
          'transferId': transferId,
          'cancelledBy': cancelledBy,
          'reason': reason,
          'operationId': v2OperationId,
        },
      );
      return;
    }
    await _callTransferFunction('ckCancelTransferV2', {
      'transferId': transferId,
      'cancelledBy': cancelledBy,
      'reason': reason,
      'operationId': v2OperationId,
    });
  }

  // ─── BRANCH REQUESTS ─────────────────────────────────────────────────────

  /// A branch requests stock from the Central Kitchen.
  /// Creates a pending transfer with type 'branch_request'.
  Future<String> createBranchRequest({
    required String requestingBranchId,
    required String requestingBranchName,
    required String centralKitchenId,
    required String centralKitchenName,
    required List<Map<String, dynamic>> items,
    required String requestedBy,
    String? notes,
  }) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      return OfflineInventoryQueue.queueOperation(
        type: 'central_kitchen.branch_request',
        branchIds: [requestingBranchId, centralKitchenId],
        createdBy: requestedBy,
        description: 'Request stock from central kitchen',
        idempotencyKey:
            'ck_request_${requestingBranchId}_${centralKitchenId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'requestingBranchId': requestingBranchId,
          'requestingBranchName': requestingBranchName,
          'centralKitchenId': centralKitchenId,
          'centralKitchenName': centralKitchenName,
          'items': items,
          'requestedBy': requestedBy,
          'notes': notes,
        },
      );
    }
    return createTransfer(
      sourceBranchId: centralKitchenId,
      sourceBranchName: centralKitchenName,
      destinationBranchId: requestingBranchId,
      destinationBranchName: requestingBranchName,
      transferType: AppConstants.transferTypeBranchRequest,
      items: items,
      createdBy: requestedBy,
      notes: notes ?? 'Branch stock request',
    );
  }

  // ─── STREAMS ─────────────────────────────────────────────────────────────

  /// Stream transfers scoped strictly to a branch's ROLE in the transfer.
  ///
  /// [roleFilter] = 'source'      → only where `sourceBranchId` is in [branchIds]
  /// [roleFilter] = 'destination' → only where `destinationBranchId` is in [branchIds]
  ///
  /// Super admin with empty branchIds sees all; super admin with specific
  /// branch still scopes by that branch's role.
  Stream<List<Map<String, dynamic>>> streamTransfersByStatus({
    required List<String> branchIds,
    required String status,
    required bool isSuperAdmin,
    required String roleFilter, // 'source' | 'destination'
  }) {
    final scopedBranchIds = _normalizeIds(branchIds);

    // Super admin with ALL branches filter → unscoped, see everything
    if (isSuperAdmin && scopedBranchIds.isEmpty) {
      return _transfersCol.snapshots().map(
            (snap) => _mapTransferSnapshot(snap, statusFilter: status),
          );
    }
    if (scopedBranchIds.isEmpty) {
      return Stream.value(<Map<String, dynamic>>[]);
    }

    // Pick the correct Firestore field based on role
    final field =
        roleFilter == 'source' ? 'sourceBranchId' : 'destinationBranchId';

    final queries = <Query<Map<String, dynamic>>>[];
    for (final chunk in _chunks(scopedBranchIds, 10)) {
      queries.add(chunk.length == 1
          ? _transfersCol.where(field, isEqualTo: chunk.first)
          : _transfersCol.where(field, whereIn: chunk));
    }

    return _watchTransferQueries(
      queries,
      branchIds: scopedBranchIds,
      statusFilter: status,
    );
  }

  /// Stream all transfers visible to specified branches.
  Stream<List<Map<String, dynamic>>> streamTransfers(
    List<String> branchIds, {
    String? statusFilter,
    bool isSuperAdmin = false,
  }) {
    final scopedBranchIds = _normalizeIds(branchIds);

    if (scopedBranchIds.isEmpty && !isSuperAdmin) {
      return Stream.value(<Map<String, dynamic>>[]);
    }

    if (scopedBranchIds.isEmpty) {
      return _transfersCol.snapshots().map(
            (snap) => _mapTransferSnapshot(snap, statusFilter: statusFilter),
          );
    }

    final queries = <Query<Map<String, dynamic>>>[];
    for (final chunk in _chunks(scopedBranchIds, 10)) {
      queries.add(chunk.length == 1
          ? _transfersCol.where('branchIds', arrayContains: chunk.first)
          : _transfersCol.where('branchIds', arrayContainsAny: chunk));
    }

    return _watchTransferQueries(
      queries,
      branchIds: scopedBranchIds,
      statusFilter: statusFilter,
    );
  }

  /// Stream pending transfers for a specific branch (for approval queue).
  Stream<List<Map<String, dynamic>>> streamPendingForBranch(String branchId) {
    return _transfersCol
        .where('sourceBranchId', isEqualTo: branchId)
        .snapshots()
        .map((snap) {
      return _mapTransferSnapshot(
        snap,
        branchIds: [branchId],
        statusFilter: AppConstants.transferStatusPending,
      );
    });
  }

  /// Stream incoming transfers (for receiving).
  Stream<List<Map<String, dynamic>>> streamIncomingTransfers(String branchId) {
    return _transfersCol
        .where('destinationBranchId', isEqualTo: branchId)
        .snapshots()
        .map((snap) {
      return _mapTransferSnapshot(
        snap,
        branchIds: [branchId],
        statusFilter: AppConstants.transferStatusInTransit,
      );
    });
  }

  // ─── FETCH ───────────────────────────────────────────────────────────────

  /// Get a single transfer by ID.
  Future<Map<String, dynamic>?> getTransfer(String transferId) async {
    final doc = await _transfersCol.doc(transferId).get();
    if (!doc.exists) return null;
    return _snapshotDataWithCanonicalId(doc);
  }

  /// Get transfer history with filters.
  Future<List<Map<String, dynamic>>> getTransferHistory(
    List<String> branchIds, {
    DateTime? start,
    DateTime? end,
    String? statusFilter,
    String? transferType,
    int limit = 50,
    bool isSuperAdmin = false,
  }) async {
    final list = await _fetchTransfersForScope(
      branchIds,
      isSuperAdmin: isSuperAdmin,
    );

    // Client-side date filtering and sorting
    final filtered = list.where((t) {
      if (statusFilter != null &&
          statusFilter.isNotEmpty &&
          t['status'] != statusFilter) {
        return false;
      }
      if (transferType != null &&
          transferType.isNotEmpty &&
          t['transferType'] != transferType) {
        return false;
      }
      final createdAt = SafeFirestoreValue.timestamp(t['createdAt']);
      if (createdAt == null) return true;
      if (start != null && createdAt.isBefore(start)) return false;
      if (end != null && createdAt.isAfter(end)) return false;
      return true;
    }).toList();

    filtered.sort((a, b) {
      final dateA = SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
      final dateB = SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
      return dateB.compareTo(dateA);
    });

    return filtered.take(limit).toList();
  }

  // ─── CENTRAL KITCHEN HELPERS ─────────────────────────────────────────────

  /// Stream central kitchen branches.
  Stream<List<Map<String, dynamic>>> streamCentralKitchens() {
    return _branchCol
        .where('isCentralKitchen', isEqualTo: true)
        .snapshots()
        .map((snap) => snap.docs.map(_docDataWithCanonicalId).toList());
  }

  /// Get all non-CK branches (for transfer destinations).
  Future<List<Map<String, dynamic>>> getReceivingBranches() async {
    final snap = await _branchCol.get();
    return snap.docs
        .where((d) {
          final data = d.data();
          return data['isCentralKitchen'] != true;
        })
        .map(_docDataWithCanonicalId)
        .toList();
  }

  /// Get all branches (for selection).
  Future<List<Map<String, dynamic>>> getAllBranches() async {
    final snap = await _branchCol.get();
    return snap.docs.map(_docDataWithCanonicalId).toList();
  }

  /// Get transfer statistics for a branch.
  Future<Map<String, dynamic>> getTransferStats(String branchId) async {
    final now = DateTime.now();
    final startOfMonth = DateTime(now.year, now.month, 1);

    final transfers = await _fetchTransfersForScope([branchId]);
    final outgoing = transfers
        .where((t) =>
            t['sourceBranchId'] == branchId &&
            t['status'] == AppConstants.transferStatusReceived)
        .toList();
    final incoming = transfers
        .where((t) =>
            t['destinationBranchId'] == branchId &&
            t['status'] == AppConstants.transferStatusReceived)
        .toList();
    final pending = transfers
        .where((t) => t['status'] == AppConstants.transferStatusPending)
        .toList();
    final inTransit = transfers
        .where((t) => t['status'] == AppConstants.transferStatusInTransit)
        .toList();

    // Calculate month totals
    double monthOutValue = 0;
    double monthInValue = 0;

    for (final transfer in outgoing) {
      final createdAt = SafeFirestoreValue.timestamp(transfer['createdAt']);
      if (createdAt != null && createdAt.isAfter(startOfMonth)) {
        monthOutValue += (transfer['totalCost'] as num?)?.toDouble() ?? 0;
      }
    }

    for (final transfer in incoming) {
      final createdAt = SafeFirestoreValue.timestamp(transfer['createdAt']);
      if (createdAt != null && createdAt.isAfter(startOfMonth)) {
        monthInValue += (transfer['totalCost'] as num?)?.toDouble() ?? 0;
      }
    }

    return {
      'totalOutgoing': outgoing.length,
      'totalIncoming': incoming.length,
      'pendingCount': pending.length,
      'inTransitCount': inTransit.length,
      'monthOutgoingValue': monthOutValue,
      'monthIncomingValue': monthInValue,
    };
  }

  // ─── HELPERS ─────────────────────────────────────────────────────────────



  // ─── ANALYTICS ────────────────────────────────────────────────────────────

  /// Returns aggregated transfer analytics for a date range.
  /// Includes per-branch breakdowns, top items, and value metrics.
  Future<Map<String, dynamic>> getAnalyticsData(
    List<String> branchIds, {
    required DateTime start,
    required DateTime end,
    bool isSuperAdmin = false,
  }) async {
    final all = await _fetchTransfersForScope(
      branchIds,
      isSuperAdmin: isSuperAdmin,
    );

    // Filter by date range client-side
    final filtered = all.where((t) {
      final createdAt = SafeFirestoreValue.timestamp(t['createdAt']);
      if (createdAt == null) return false;
      return !createdAt.isBefore(start) && !createdAt.isAfter(end);
    }).toList();

    // Aggregate
    int totalCount = filtered.length;
    int receivedCount = filtered
        .where((t) => t['status'] == AppConstants.transferStatusReceived)
        .length;
    int pendingCount = filtered
        .where((t) => t['status'] == AppConstants.transferStatusPending)
        .length;
    int inTransitCount = filtered
        .where((t) => t['status'] == AppConstants.transferStatusInTransit)
        .length;
    int cancelledCount = filtered
        .where((t) => t['status'] == AppConstants.transferStatusCancelled)
        .length;
    double totalValue = 0;
    double receivedValue = 0;

    // Per-branch breakdown: how much each branch received
    final Map<String, double> valueByDestBranch = {};
    final Map<String, int> countByDestBranch = {};
    final Map<String, double> valueBySourceBranch = {};
    final Map<String, int> countBySourceBranch = {};
    final Map<String, Map<String, dynamic>> routeBreakdown = {};

    // Top items: name -> quantity
    final Map<String, double> topItems = {};
    final Map<String, String> topItemTypes = {};

    for (final t in filtered) {
      final cost = (t['totalCost'] as num?)?.toDouble() ?? 0;
      totalValue += cost;
      if (t['status'] == AppConstants.transferStatusReceived) {
        receivedValue += cost;
      }

      final destId = (t['destinationBranchId'] ?? '').toString();
      final destName = (t['destinationBranchName'] ?? destId).toString();
      final sourceId = (t['sourceBranchId'] ?? '').toString();
      final sourceName = (t['sourceBranchName'] ?? sourceId).toString();
      valueByDestBranch[destName] = (valueByDestBranch[destName] ?? 0) + cost;
      countByDestBranch[destName] = (countByDestBranch[destName] ?? 0) + 1;
      valueBySourceBranch[sourceName] =
          (valueBySourceBranch[sourceName] ?? 0) + cost;
      countBySourceBranch[sourceName] =
          (countBySourceBranch[sourceName] ?? 0) + 1;
      final routeKey = '$sourceName -> $destName';
      final route = routeBreakdown.putIfAbsent(
        routeKey,
        () => {
          'route': routeKey,
          'sourceBranchId': sourceId,
          'destinationBranchId': destId,
          'count': 0,
          'value': 0.0,
        },
      );
      route['count'] = (route['count'] as int) + 1;
      route['value'] = ((route['value'] as num?)?.toDouble() ?? 0) + cost;

      // Aggregate items
      final items = List<Map<String, dynamic>>.from(
        (t['items'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map)),
      );
      for (final item in items) {
        final itemType =
            (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
                .toString();
        final name = itemType == AppConstants.transferItemTypeDish
            ? (item['itemName'] ?? '').toString()
            : (item['ingredientName'] ?? '').toString();
        final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
        if (name.isNotEmpty) {
          topItems[name] = (topItems[name] ?? 0) + qty;
          topItemTypes[name] = itemType;
        }
      }
    }

    // Sort top items
    final sortedItems = topItems.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topItemsList = sortedItems
        .take(10)
        .map((e) => {
              'name': e.key,
              'quantity': e.value,
              'itemType': topItemTypes[e.key] ??
                  AppConstants.transferItemTypeIngredient,
            })
        .toList();

    return {
      'totalCount': totalCount,
      'receivedCount': receivedCount,
      'pendingCount': pendingCount,
      'inTransitCount': inTransitCount,
      'cancelledCount': cancelledCount,
      'totalValue': totalValue,
      'receivedValue': receivedValue,
      'valueByDestBranch': valueByDestBranch,
      'countByDestBranch': countByDestBranch,
      'valueBySourceBranch': valueBySourceBranch,
      'countBySourceBranch': countBySourceBranch,
      'routeBreakdown': routeBreakdown.values.toList()
        ..sort((a, b) => ((b['value'] as num?)?.toDouble() ?? 0)
            .compareTo((a['value'] as num?)?.toDouble() ?? 0)),
      'topItems': topItemsList,
    };
  }

  // ─── ALERTS ──────────────────────────────────────────────────────────────

  /// Stream pending transfers where [branchId] is the SOURCE (i.e., they need to dispatch).
  /// Used by the CK alert system to notify when a branch requests stock.
  Stream<List<Map<String, dynamic>>> streamPendingAlertsForBranch(
      String branchId) {
    if (branchId.isEmpty) return const Stream.empty();
    return _transfersCol
        .where('sourceBranchId', isEqualTo: branchId)
        .snapshots()
        .map((snap) => _mapTransferSnapshot(
              snap,
              branchIds: [branchId],
              statusFilter: AppConstants.transferStatusPending,
            ));
  }

  /// Stream pending transfers where [branchId] is the DESTINATION (they requested).
  Stream<List<Map<String, dynamic>>> streamIncomingRequestsForBranch(
      String branchId) {
    if (branchId.isEmpty) {
      return const Stream.empty();
    }
    return _transfersCol
        .where('destinationBranchId', isEqualTo: branchId)
        .snapshots()
        .map((snap) => _mapTransferSnapshot(
              snap,
              branchIds: [branchId],
              statusFilter: AppConstants.transferStatusPending,
            ));
  }

  /// Get all menu items for dish selection in transfer dialog.
  Future<List<Map<String, dynamic>>> getMenuItems() async {
    final snap =
        await _menuItemsCol.where('isAvailable', isEqualTo: true).get();
    return snap.docs.map(_docDataWithCanonicalId).toList()
      ..sort((a, b) =>
          (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));
  }
}

Map<String, List<Map<String, dynamic>>> _batchAllocationsByIngredient(
  dynamic raw,
) {
  final result = <String, List<Map<String, dynamic>>>{};
  if (raw is! Map) return result;
  raw.forEach((key, value) {
    final ingredientId = key?.toString() ?? '';
    if (ingredientId.isEmpty || value is! Iterable) return;
    final allocations = value
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
    if (allocations.isNotEmpty) result[ingredientId] = allocations;
  });
  return result;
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
