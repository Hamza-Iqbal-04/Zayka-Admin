import 'dart:async';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Models/IngredientModel.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../utils/perishable_batch_utils.dart';
import '../../utils/safe_firestore_value.dart';
import '../exceptions/inventory_exceptions.dart';
import 'dish_stock_service.dart';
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
  }) async {
    if (await _useServerTransferCallables()) {
      if (!await ConnectionUtils.hasInternetConnection()) {
        return OfflineInventoryQueue.queueOperation(
          type: 'central_kitchen.create_transfer',
          branchIds: [sourceBranchId, destinationBranchId],
          createdBy: createdBy,
          description: 'Create stock transfer',
          idempotencyKey:
              'ck_transfer_${sourceBranchId}_${destinationBranchId}_${DateTime.now().millisecondsSinceEpoch}',
          payload: {
            'sourceBranchId': sourceBranchId,
            'sourceBranchName': sourceBranchName,
            'destinationBranchId': destinationBranchId,
            'destinationBranchName': destinationBranchName,
            'transferType': transferType,
            'items': items,
            'createdBy': createdBy,
            'notes': notes,
          },
        );
      }
      final result = await _callTransferFunction('ckCreateTransfer', {
        'sourceBranchId': sourceBranchId,
        'sourceBranchName': sourceBranchName,
        'destinationBranchId': destinationBranchId,
        'destinationBranchName': destinationBranchName,
        'transferType': transferType,
        'items': items,
        'createdBy': createdBy,
        'notes': notes,
      });
      return (result['transferNumber'] ?? result['transferId'] ?? '')
          .toString();
    }
    if (items.isEmpty) {
      throw Exception('Transfer must contain at least one item');
    }
    if (sourceBranchId.trim().isEmpty || destinationBranchId.trim().isEmpty) {
      throw Exception('Source and destination branches are required');
    }
    if (sourceBranchId.trim() == destinationBranchId.trim()) {
      throw Exception('Source and destination branches must be different');
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      return OfflineInventoryQueue.queueOperation(
        type: 'central_kitchen.create_transfer',
        branchIds: [sourceBranchId, destinationBranchId],
        createdBy: createdBy,
        description: 'Create stock transfer',
        idempotencyKey:
            'ck_transfer_${sourceBranchId}_${destinationBranchId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'sourceBranchId': sourceBranchId,
          'sourceBranchName': sourceBranchName,
          'destinationBranchId': destinationBranchId,
          'destinationBranchName': destinationBranchName,
          'transferType': transferType,
          'items': items,
          'createdBy': createdBy,
          'notes': notes,
        },
      );
    }

    final sourceSnap = await _branchCol.doc(sourceBranchId.trim()).get();
    final destinationSnap = await _branchCol.doc(destinationBranchId.trim()).get();
    
    Map<String, dynamic> sourceData = {};
    if (sourceSnap.exists) {
      sourceData = sourceSnap.data() ?? const <String, dynamic>{};
    } else {
      final allBranchesSnap = await _branchCol.get();
      for (final doc in allBranchesSnap.docs) {
        if (doc.id.trim().toLowerCase() == sourceBranchId.trim().toLowerCase() ||
            (doc.data()['name'] ?? '').toString().trim().toLowerCase() == sourceBranchId.trim().toLowerCase()) {
          sourceData = doc.data();
          break;
        }
      }
    }

    Map<String, dynamic> destinationData = {};
    if (destinationSnap.exists) {
      destinationData = destinationSnap.data() ?? const <String, dynamic>{};
    } else {
      final allBranchesSnap = await _branchCol.get();
      for (final doc in allBranchesSnap.docs) {
        if (doc.id.trim().toLowerCase() == destinationBranchId.trim().toLowerCase() ||
            (doc.data()['name'] ?? '').toString().trim().toLowerCase() == destinationBranchId.trim().toLowerCase()) {
          destinationData = doc.data();
          break;
        }
      }
    }

    final sourceIsCentralKitchen = sourceData['isCentralKitchen'] == true;
    final destinationIsCentralKitchen =
        destinationData['isCentralKitchen'] == true;
    final effectiveSourceName = sourceBranchName.trim().isNotEmpty
        ? sourceBranchName.trim()
        : (sourceData['name'] ?? sourceBranchId).toString();
    final effectiveDestinationName = destinationBranchName.trim().isNotEmpty
        ? destinationBranchName.trim()
        : (destinationData['name'] ?? destinationBranchId).toString();

    if (transferType == AppConstants.transferTypeBranchRequest) {
      if (!sourceIsCentralKitchen) {
        throw Exception(
            'Branch requests must be sourced from a central kitchen.');
      }
      if (destinationIsCentralKitchen) {
        throw Exception('Branch requests must be sent to a regular branch.');
      }
    }

    // Validate all items — each item must be either ingredient or dish
    for (int i = 0; i < items.length; i++) {
      final item = items[i];
      final itemType =
          (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
              .toString();
      final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
      if (qty <= 0) {
        throw Exception('Item ${i + 1}: quantity must be greater than 0');
      }

      if (itemType == AppConstants.transferItemTypeDish) {
        if ((item['menuItemId'] ?? '').toString().isEmpty) {
          throw Exception(
              'Item ${i + 1}: menuItemId is required for dish transfers');
        }
      } else {
        if ((item['ingredientId'] ?? '').toString().isEmpty) {
          throw Exception(
              'Item ${i + 1}: ingredientId is required for ingredient transfers');
        }
      }
    }
    final requestedIngredientQty = _ingredientQuantities(items);

    var transferNumber = '';

    // Calculate total cost
    double totalCost = 0;
    for (final item in items) {
      final itemType =
          (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
              .toString();
      final isDish = itemType == AppConstants.transferItemTypeDish;
      final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
      final cost =
          ((isDish ? item['pricePerUnit'] : item['costPerUnit']) as num?)
                  ?.toDouble() ??
              0;
      totalCost += qty * cost;
    }

    final transferData = <String, dynamic>{
      'transferNumber': transferNumber,
      'sourceBranchId': sourceBranchId,
      'sourceBranchName': effectiveSourceName,
      'sourceIsCentralKitchen': sourceIsCentralKitchen,
      'destinationBranchId': destinationBranchId,
      'destinationBranchName': effectiveDestinationName,
      'destinationIsCentralKitchen': destinationIsCentralKitchen,
      'transferType': transferType,
      'status': AppConstants.transferStatusPending,
      'items': items.map((item) {
        final itemType =
            (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
                .toString();
        if (itemType == AppConstants.transferItemTypeDish) {
          return {
            'itemType': AppConstants.transferItemTypeDish,
            'menuItemId': item['menuItemId'] ?? '',
            'itemName': item['itemName'] ?? item['menuItemName'] ?? '',
            'quantity': (item['quantity'] as num?)?.toDouble() ?? 0,
            'unit': item['unit'] ?? 'portions',
            'pricePerUnit': (item['pricePerUnit'] as num?)?.toDouble() ?? 0,
            'purpose': (item['purpose'] ?? DishStockService.purposePosOrOnline).toString(),
            if (item['linkedBulkOrderId'] != null && item['linkedBulkOrderId'].toString().isNotEmpty)
              'linkedBulkOrderId': item['linkedBulkOrderId'].toString(),
          };
        }
        return {
          'itemType': AppConstants.transferItemTypeIngredient,
          'ingredientId': item['ingredientId'],
          'ingredientName': item['ingredientName'] ?? '',
          'quantity': (item['quantity'] as num?)?.toDouble() ?? 0,
          'unit': item['unit'] ?? 'pieces',
          'costPerUnit': (item['costPerUnit'] as num?)?.toDouble() ?? 0,
        };
      }).toList(),
      'totalCost': totalCost,
      'notes': notes ?? '',
      'createdBy': createdBy,
      'createdAt': FieldValue.serverTimestamp(),
      'lastStatusChangedAt': FieldValue.serverTimestamp(),
      'approvedBy': null,
      'approvedAt': null,
      'receivedBy': null,
      'receivedAt': null,
      // For querying: both branches can see this transfer
      'branchIds': _normalizeIds([sourceBranchId, destinationBranchId]),
      'recordLabel': '', // Will be set inside transaction
    };

    await _db.runTransaction((transaction) async {
      // 1. ALL READS FIRST (Firestore transaction rule)
      final counterRef = _db.collection('system_counters').doc('ck_transfers');
      final counterSnap = await transaction.get(counterRef);

      final Map<String, DocumentSnapshot<Map<String, dynamic>>>
          ingredientSnaps = {};
      for (final ingredientId in requestedIngredientQty.keys) {
        if (!ingredientSnaps.containsKey(ingredientId)) {
          ingredientSnaps[ingredientId] =
              await transaction.get(_ingredientsCol.doc(ingredientId));
        }
      }

      final dishItems = items.where((item) {
        final t = (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
            .toString();
        return t == AppConstants.transferItemTypeDish;
      }).toList();

      final Map<String, DocumentSnapshot<Map<String, dynamic>>> menuItemSnaps =
          {};
      for (final item in dishItems) {
        final menuItemId = (item['menuItemId'] ?? '').toString();
        if (menuItemId.isNotEmpty && !menuItemSnaps.containsKey(menuItemId)) {
          menuItemSnaps[menuItemId] =
              await transaction.get(_menuItemsCol.doc(menuItemId));
        }
      }

      // 2. VALIDATE: Ensure enough available stock at source branch
      for (final entry in requestedIngredientQty.entries) {
        final ingredientId = entry.key;
        final qty = entry.value;
        final ingSnap = ingredientSnaps[ingredientId];

        if (ingSnap == null || !ingSnap.exists) {
          throw Exception('Ingredient $ingredientId was not found.');
        } else {
          final ingData = ingSnap.data()!;
          final model = IngredientModel.fromMap(ingredientId, ingData);
          double available = 0.0;

          if (model.branchStocks.containsKey(sourceBranchId)) {
            available = model.getAvailable(sourceBranchId);
          } else {
            bool found = false;
            for (final key in model.branchStocks.keys) {
              if (key.trim().toLowerCase() ==
                  sourceBranchId.trim().toLowerCase()) {
                available = model.getAvailable(key);
                found = true;
                break;
              }
            }
            if (!found && (model.isGlobal || model.branchStocks.length <= 1)) {
              available = model.currentStock;
            }
          }

          if (available < qty) {
            final name = ingData['name'] ?? ingredientId;
            throw InsufficientStockException(
              'Insufficient stock for "$name": Available ${available.toStringAsFixed(2)}, Requested $qty',
              ingredientId: ingredientId,
              requested: qty,
              available: available,
            );
          }
        }
      }

      // Validate dish portion availability at source branch
      for (final item in dishItems) {
        final menuItemId = (item['menuItemId'] ?? '').toString();
        final qty = (item['quantity'] as num).toDouble();
        final itemName =
            (item['itemName'] ?? item['menuItemName'] ?? menuItemId).toString();
        final purpose =
            (item['purpose'] ?? DishStockService.purposePosOrOnline).toString();
        final linkedBulkOrderId = item['linkedBulkOrderId']?.toString();

        final snap = menuItemSnaps[menuItemId];
        if (snap == null || !snap.exists) {
          throw Exception('Dish menu item "$itemName" was not found.');
        }
        final menuData = snap.data() ?? {};
        double available = 0.0;
        if (purpose == DishStockService.purposeBulkOrder &&
            linkedBulkOrderId != null &&
            linkedBulkOrderId.isNotEmpty) {
          available = DishStockService.getBulkOrderStockFromData(
              menuData, sourceBranchId, linkedBulkOrderId);
        } else {
          available = DishStockService.getSellableStockFromData(
              menuData, sourceBranchId);
        }

        if (available < qty) {
          throw InsufficientStockException(
            'Insufficient portion stock for dish "$itemName": Available ${available.toStringAsFixed(1)}, Requested ${qty.toStringAsFixed(1)}',
            ingredientId: menuItemId,
            requested: qty,
            available: available,
          );
        }
      }

      // 3. GENERATE COUNTER & NUMBER (In memory before writes)
      int seqNum = 1;
      if (counterSnap.exists && counterSnap.data() != null) {
        seqNum = ((counterSnap.data()!['count'] as num?)?.toInt() ?? 0) + 1;
      } else {
        final now = DateTime.now();
        seqNum = (now.millisecondsSinceEpoch ~/ 1000) % 9000 + 1000;
      }

      final now = DateTime.now();
      final prefix = 'TRF-${now.year}-${now.month.toString().padLeft(2, '0')}';
      transferNumber = '$prefix-${seqNum.toString().padLeft(4, '0')}';

      transferData['transferNumber'] = transferNumber;
      transferData['recordLabel'] = '$effectiveSourceName -> $effectiveDestinationName ($transferNumber)';

      // 4. ALL WRITES AFTER ALL READS
      transaction.set(counterRef, {'count': seqNum, 'updatedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));

      for (final entry in requestedIngredientQty.entries) {
        final ingredientId = entry.key;
        final qty = entry.value;
        transaction.update(_ingredientsCol.doc(ingredientId), {
          'branchReservedStocks.$sourceBranchId': FieldValue.increment(qty),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }

      final docRef = _transfersCol.doc();
      transaction.set(docRef, transferData);
    });

    debugPrint('✅ Created transfer ($transferNumber)');
    return transferNumber;
  }

  // ─── APPROVE & DISPATCH ──────────────────────────────────────────────────

  /// Approves a pending transfer and executes the stock movement atomically.
  /// This deducts from source and adds to destination in a single transaction.
  Future<void> approveAndDispatch({
    required String transferId,
    required String approvedBy,
  }) async {
    if (await _useServerTransferCallables()) {
      if (!await ConnectionUtils.hasInternetConnection()) {
        await OfflineInventoryQueue.queueOperation(
          type: 'central_kitchen.approve_dispatch',
          createdBy: approvedBy,
          description: 'Approve transfer $transferId',
          idempotencyKey: 'ck_approve_$transferId',
          payload: {
            'transferId': transferId,
            'approvedBy': approvedBy,
          },
        );
        return;
      }
      await _callTransferFunction('ckApproveDispatchTransfer', {
        'transferId': transferId,
        'approvedBy': approvedBy,
      });
      return;
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'central_kitchen.approve_dispatch',
        createdBy: approvedBy,
        description: 'Approve transfer $transferId',
        idempotencyKey: 'ck_approve_$transferId',
        payload: {
          'transferId': transferId,
          'approvedBy': approvedBy,
        },
      );
      return;
    }
    await _db.runTransaction<void>((transaction) async {
      final transferRef = _transfersCol.doc(transferId);
      final transferSnap = await transaction.get(transferRef);

      if (!transferSnap.exists) throw Exception('Transfer not found');

      final data = transferSnap.data() as Map<String, dynamic>;
      final status = data['status'] as String? ?? '';

      if (status != AppConstants.transferStatusPending) {
        throw Exception(
            'Transfer must be in pending status to approve. Current: $status');
      }

      final sourceBranchId = data['sourceBranchId'] as String;
      final destBranchId = data['destinationBranchId'] as String;
      final items = List<Map<String, dynamic>>.from(
        (data['items'] as List).map((e) => Map<String, dynamic>.from(e as Map)),
      );

      // ── Separate ingredient quantities from dish items ──
      final ingredientQtyById = _ingredientQuantities(items);

      final dishItems = items.where((item) {
        final t = (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
            .toString();
        return t == AppConstants.transferItemTypeDish;
      }).toList();

      // ── READ all ingredient and menu item documents first (Firestore transaction rule) ──
      final Map<String, DocumentSnapshot<Map<String, dynamic>>>
          ingredientSnaps = {};
      for (final ingredientId in ingredientQtyById.keys) {
        ingredientSnaps[ingredientId] =
            await transaction.get(_ingredientsCol.doc(ingredientId));
      }

      final Map<String, DocumentSnapshot<Map<String, dynamic>>>
          menuItemSnaps = {};
      for (final item in dishItems) {
        final menuItemId = (item['menuItemId'] ?? '').toString();
        if (menuItemId.isNotEmpty && !menuItemSnaps.containsKey(menuItemId)) {
          menuItemSnaps[menuItemId] =
              await transaction.get(_menuItemsCol.doc(menuItemId));
        }
      }

      // ── VALIDATE stock availability (ingredient items) ──
      for (final entry in ingredientQtyById.entries) {
        final ingredientId = entry.key;
        final qty = entry.value;
        final ingSnap = ingredientSnaps[ingredientId];
        if (ingSnap == null || !ingSnap.exists) {
          throw Exception('Ingredient $ingredientId was not found.');
        }

        final ingData = ingSnap.data()!;
        final model = IngredientModel.fromMap(ingredientId, ingData);
        double usableSourceStock = 0.0;

        if (model.branchStocks.containsKey(sourceBranchId)) {
          usableSourceStock = model.getUsableStock(sourceBranchId);
        } else {
          bool found = false;
          for (final key in model.branchStocks.keys) {
            if (key.trim().toLowerCase() == sourceBranchId.trim().toLowerCase()) {
              usableSourceStock = model.getUsableStock(key);
              found = true;
              break;
            }
          }
          if (!found && (model.isGlobal || model.branchStocks.length <= 1)) {
            usableSourceStock = model.currentStock;
          }
        }

        if (usableSourceStock < qty) {
          final name = ingData['name'] ?? ingredientId;
          throw InsufficientStockException(
            'Insufficient usable stock for "$name": available ${usableSourceStock.toStringAsFixed(2)}, requested $qty',
            ingredientId: ingredientId,
            requested: qty,
            available: usableSourceStock,
          );
        }
      }

      // ── VALIDATE portion stock availability (dish items) ──
      for (final item in dishItems) {
        final menuItemId = (item['menuItemId'] ?? '').toString();
        final qty = (item['quantity'] as num).toDouble();
        final itemName =
            (item['itemName'] ?? item['menuItemName'] ?? menuItemId).toString();
        final purpose =
            (item['purpose'] ?? DishStockService.purposePosOrOnline).toString();
        final linkedBulkOrderId = item['linkedBulkOrderId']?.toString();

        final snap = menuItemSnaps[menuItemId];
        if (snap == null || !snap.exists) {
          throw Exception('Dish menu item "$itemName" was not found.');
        }

        final menuData = snap.data() ?? {};
        double available = 0.0;
        if (purpose == DishStockService.purposeBulkOrder &&
            linkedBulkOrderId != null &&
            linkedBulkOrderId.isNotEmpty) {
          available = DishStockService.getBulkOrderStockFromData(
              menuData, sourceBranchId, linkedBulkOrderId);
        } else {
          available = DishStockService.getSellableStockFromData(
              menuData, sourceBranchId);
        }

        if (available < qty) {
          throw InsufficientStockException(
            'Insufficient portion stock for dish "$itemName": Available ${available.toStringAsFixed(1)}, Requested ${qty.toStringAsFixed(1)}',
            ingredientId: menuItemId,
            requested: qty,
            available: available,
          );
        }
      }

      // ── WRITE: Execute stock movements for ingredient items ──
      final batchAllocationsByIngredient =
          <String, List<Map<String, dynamic>>>{};
      for (final entry in ingredientQtyById.entries) {
        final ingredientId = entry.key;
        final qty = entry.value;
        final ingSnap = ingredientSnaps[ingredientId];
        if (ingSnap == null || !ingSnap.exists) {
          continue; // safety: validated above
        }
        final ingData = ingSnap.data()!;
        final branchStocks =
            ingData['branchStocks'] as Map<String, dynamic>? ?? {};
        final branchReserved =
            ingData['branchReservedStocks'] as Map<String, dynamic>? ?? {};
        final ingredientName = (ingData['name'] ?? '').toString();

        final sourceStock =
            (branchStocks[sourceBranchId] as num?)?.toDouble() ?? 0;
        final sourceReserved =
            (branchReserved[sourceBranchId] as num?)?.toDouble() ?? 0;

        final newSourceStock = max(0.0, double.parse((sourceStock - qty).toStringAsFixed(4)));
        final newReserved = max(0.0, double.parse((sourceReserved - qty).toStringAsFixed(4)));
        var batchAllocations = <Map<String, dynamic>>[];
        final ingredientUpdate = <String, dynamic>{
          'branchStocks.$sourceBranchId': FieldValue.increment(-qty),
          'branchReservedStocks.$sourceBranchId': newReserved,
          'branchInTransitStocks.$destBranchId': FieldValue.increment(qty),
          'updatedAt': FieldValue.serverTimestamp(),
        };
        final isBatchManaged = ingData['isPerishable'] == true ||
            (ingData['shelfLifeDays'] as num?)?.toInt() != null ||
            ingData['expiryDate'] != null ||
            (ingData['branchExpiryBatches'] is Map &&
                (ingData['branchExpiryBatches'][sourceBranchId] as List?)?.isNotEmpty == true);
        if (isBatchManaged) {
          final mutation = PerishableBatchUtils.consumeFifo(
            PerishableBatchUtils.batchesForBranch(ingData, sourceBranchId),
            quantity: qty,
            includeExpired: false,
            includeUnknown: false,
          );
          if (mutation.appliedQuantity + 0.0001 < qty) {
            throw InsufficientStockException(
              'Insufficient usable stock for "$ingredientName": available ${mutation.appliedQuantity}, requested $qty',
              ingredientId: ingredientId,
              requested: qty,
              available: mutation.appliedQuantity,
            );
          }
          batchAllocations = mutation.allocations;
          ingredientUpdate['branchExpiryBatches.$sourceBranchId'] =
              mutation.batches;
          if (batchAllocations.isNotEmpty) {
            batchAllocationsByIngredient[ingredientId] = batchAllocations;
          }
        }

        // Update ingredient branch stocks:
        // - Deduct from on-hand at source
        // - Clear the reserved stock at source
        // - Add to IN-TRANSIT at destination
        transaction.update(_ingredientsCol.doc(ingredientId), ingredientUpdate);

        // Create transfer_out movement (source)
        final outMovRef = _movementsCol.doc();
        transaction.set(outMovRef, {
          'branchIds': [sourceBranchId],
          'relatedBranchIds': _normalizeIds([sourceBranchId, destBranchId]),
          'sourceBranchId': sourceBranchId,
          'sourceBranchName': data['sourceBranchName'],
          'destinationBranchId': destBranchId,
          'destinationBranchName': data['destinationBranchName'],
          'ingredientId': ingredientId,
          'ingredientName': ingredientName,
          'movementType': 'transfer_out',
          'itemType': AppConstants.transferItemTypeIngredient,
          'quantity': -qty,
          'balanceBefore': sourceStock,
          'balanceAfter': newSourceStock,
          'referenceId': transferId,
          'transferId': transferId,
          'transferNumber': data['transferNumber'],
          'counterpartBranchId': destBranchId,
          'counterpartBranchName': data['destinationBranchName'],
          'reason': 'Stock transfer to ${data['destinationBranchName']}',
          if (batchAllocations.isNotEmpty) 'batchAllocations': batchAllocations,
          'recordedBy': approvedBy,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }

      // ── WRITE: Dish items — update portion stock in-transit & log movement ──
      for (final item in dishItems) {
        final qty = (item['quantity'] as num).toDouble();
        final menuItemId = (item['menuItemId'] ?? '').toString();
        final itemName =
            (item['itemName'] ?? item['menuItemName'] ?? menuItemId).toString();
        final purpose =
            (item['purpose'] ?? DishStockService.purposePosOrOnline).toString();
        final linkedBulkOrderId = item['linkedBulkOrderId']?.toString();

        final snap = menuItemSnaps[menuItemId];
        final menuData = snap?.data() ?? {};
        final sourceStockBefore = DishStockService.getSellableStockFromData(
            menuData, sourceBranchId);

        DishStockService.dispatchPortions(
          transaction,
          menuItemId: menuItemId,
          sourceBranchId: sourceBranchId,
          destBranchId: destBranchId,
          quantity: qty,
          purpose: purpose,
          linkedBulkOrderId: linkedBulkOrderId,
        );

        // Log dish dispatch from source
        final dishOutRef = _movementsCol.doc();
        transaction.set(dishOutRef, {
          'branchIds': [sourceBranchId],
          'relatedBranchIds': _normalizeIds([sourceBranchId, destBranchId]),
          'sourceBranchId': sourceBranchId,
          'sourceBranchName': data['sourceBranchName'],
          'destinationBranchId': destBranchId,
          'destinationBranchName': data['destinationBranchName'],
          'menuItemId': menuItemId,
          'ingredientName': itemName, // reuse field for UI compatibility
          'movementType': 'dish_transfer_out',
          'itemType': AppConstants.transferItemTypeDish,
          'quantity': -qty,
          'balanceBefore': sourceStockBefore,
          'balanceAfter': max(0.0, sourceStockBefore - qty),
          'purpose': purpose,
          if (linkedBulkOrderId != null) 'linkedBulkOrderId': linkedBulkOrderId,
          'referenceId': transferId,
          'transferId': transferId,
          'transferNumber': data['transferNumber'],
          'counterpartBranchId': destBranchId,
          'counterpartBranchName': data['destinationBranchName'],
          'reason': 'Dish dispatch to ${data['destinationBranchName']}',
          'recordedBy': approvedBy,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }

      // Update transfer status
      transaction.update(transferRef, {
        'status': AppConstants.transferStatusInTransit,
        'approvedBy': approvedBy,
        'approvedAt': FieldValue.serverTimestamp(),
        'lastStatusChangedAt': FieldValue.serverTimestamp(),
        if (batchAllocationsByIngredient.isNotEmpty)
          'batchAllocationsByIngredient': batchAllocationsByIngredient,
      });
    }).timeout(const Duration(seconds: 30));

    debugPrint('✅ Transfer $transferId approved and dispatched');
  }

  // ─── RECEIVE ─────────────────────────────────────────────────────────────

  /// Marks an in-transit transfer as received at the destination branch.
  Future<void> receiveTransfer({
    required String transferId,
    required String receivedBy,
    String? notes,
    List<Map<String, dynamic>>? receivedItems,
  }) async {
    if (await _useServerTransferCallables()) {
      if (!await ConnectionUtils.hasInternetConnection()) {
        await OfflineInventoryQueue.queueOperation(
          type: 'central_kitchen.receive',
          createdBy: receivedBy,
          description: 'Receive transfer $transferId',
          idempotencyKey: 'ck_receive_$transferId',
          payload: {
            'transferId': transferId,
            'receivedBy': receivedBy,
            'notes': notes,
            if (receivedItems != null) 'receivedItems': receivedItems,
          },
        );
        return;
      }
      await _callTransferFunction('ckReceiveTransfer', {
        'transferId': transferId,
        'receivedBy': receivedBy,
        'notes': notes,
        if (receivedItems != null) 'receivedItems': receivedItems,
      });
      return;
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'central_kitchen.receive',
        createdBy: receivedBy,
        description: 'Receive transfer $transferId',
        idempotencyKey: 'ck_receive_$transferId',
        payload: {
          'transferId': transferId,
          'receivedBy': receivedBy,
          'notes': notes,
          if (receivedItems != null) 'receivedItems': receivedItems,
        },
      );
      return;
    }
    final transferRef = _transfersCol.doc(transferId);
    await _db.runTransaction((transaction) async {
      final transferSnap = await transaction.get(transferRef);
      if (!transferSnap.exists) throw Exception('Transfer not found');

      final data = transferSnap.data() as Map<String, dynamic>;
      final status = data['status'] as String? ?? '';
      if (status != AppConstants.transferStatusInTransit) {
        throw Exception(
            'Transfer must be in-transit to receive. Current: $status');
      }

      final sourceBranchId = data['sourceBranchId'] as String;
      final destBranchId = data['destinationBranchId'] as String;
      final items = List<Map<String, dynamic>>.from(
        (data['items'] as List? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map)),
      );
      final ingredientQtyById = _ingredientQuantities(items);
      final transferBatchAllocations =
          _batchAllocationsByIngredient(data['batchAllocationsByIngredient']);
      final dishItems = items.where((item) {
        final t = (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
            .toString();
        return t == AppConstants.transferItemTypeDish;
      }).toList();

      // Index explicit received quantities and discrepancies if provided
      final Map<String, double> explicitReceivedQtyById = {};
      final Map<String, double> explicitDamagedQtyById = {};
      final Map<String, String> discrepancyReasonById = {};
      if (receivedItems != null) {
        for (final r in receivedItems) {
          final id = (r['ingredientId'] ?? r['itemId'] ?? r['menuItemId'] ?? '').toString();
          if (id.isNotEmpty) {
            if (r.containsKey('receivedQty') || r.containsKey('receivedQuantity')) {
              final val = r['receivedQty'] ?? r['receivedQuantity'];
              explicitReceivedQtyById[id] = (val as num?)?.toDouble() ?? 0.0;
            }
            if (r.containsKey('damagedQty') || r.containsKey('damagedQuantity')) {
              final val = r['damagedQty'] ?? r['damagedQuantity'];
              explicitDamagedQtyById[id] = (val as num?)?.toDouble() ?? 0.0;
            }
            if (r.containsKey('discrepancyReason') || r.containsKey('reason')) {
              discrepancyReasonById[id] = (r['discrepancyReason'] ?? r['reason']).toString();
            }
          }
        }
      }

      final ingredientSnaps =
          <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final ingredientId in ingredientQtyById.keys) {
        ingredientSnaps[ingredientId] =
            await transaction.get(_ingredientsCol.doc(ingredientId));
      }

      final Map<String, DocumentSnapshot<Map<String, dynamic>>> menuItemSnaps =
          {};
      for (final item in dishItems) {
        final menuItemId = (item['menuItemId'] ?? '').toString();
        if (menuItemId.isNotEmpty && !menuItemSnaps.containsKey(menuItemId)) {
          menuItemSnaps[menuItemId] =
              await transaction.get(_menuItemsCol.doc(menuItemId));
        }
      }

      // Validate destination ingredients exist before writing.
      for (final ingredientId in ingredientQtyById.keys) {
        final ingSnap = ingredientSnaps[ingredientId];
        if (ingSnap == null || !ingSnap.exists) {
          throw Exception('Ingredient $ingredientId was not found.');
        }
      }

      bool hasAnyDiscrepancy = false;
      double totalDiscrepancyQty = 0.0;

      // Update ingredient stocks and record actual receipt movements.
      for (final entry in ingredientQtyById.entries) {
        final ingredientId = entry.key;
        final dispatchedQty = entry.value;
        final hasExplicit = explicitReceivedQtyById.containsKey(ingredientId);
        final receivedQty = hasExplicit
            ? explicitReceivedQtyById[ingredientId]!.clamp(0.0, dispatchedQty)
            : dispatchedQty;
        final transitLoss = dispatchedQty - receivedQty;
        if (transitLoss > 0.0001) {
          hasAnyDiscrepancy = true;
          totalDiscrepancyQty += transitLoss;
        }

        final ingSnap = ingredientSnaps[ingredientId]!;
        final ingData = ingSnap.data()!;
        final branchStocks =
            ingData['branchStocks'] as Map<String, dynamic>? ?? {};
        final branchInTransit =
            ingData['branchInTransitStocks'] as Map<String, dynamic>? ?? {};
        final destStock = (branchStocks[destBranchId] as num?)?.toDouble() ?? 0;
        final inTransit =
            (branchInTransit[destBranchId] as num?)?.toDouble() ?? 0;
        final ingredientName = (ingData['name'] ?? ingredientId).toString();
        var batchAllocations = <Map<String, dynamic>>[];

        // Clear full dispatched quantity from in-transit, credit only receivedQty to on-hand
        final updateData = <String, dynamic>{
          'branchInTransitStocks.$destBranchId': max(0.0, double.parse((inTransit - dispatchedQty).toStringAsFixed(4))),
          'branchStocks.$destBranchId': FieldValue.increment(receivedQty),
          'updatedAt': FieldValue.serverTimestamp(),
        };
        final transferAllocations = transferBatchAllocations[ingredientId] ?? const [];
        final isBatchManaged = ingData['isPerishable'] == true ||
            (ingData['shelfLifeDays'] as num?)?.toInt() != null ||
            ingData['expiryDate'] != null ||
            transferAllocations.isNotEmpty;
        if (isBatchManaged && receivedQty > 0) {
          final restored = PerishableBatchUtils.restoreAllocations(
            PerishableBatchUtils.batchesForBranch(ingData, destBranchId),
            allocations: transferAllocations,
            fallbackQuantity: receivedQty,
            branchId: destBranchId,
            unit: (ingData['unit'] ?? '').toString(),
            costPerUnit: _safeDouble(ingData['costPerUnit']),
            receivedAt: TimeUtils.nowQatar(),
            sourceType: 'transfer_in',
            sourceId: transferId,
            fallbackExpiryDate: PerishableBatchUtils.expiryFromShelfLife(
                  receivedAt: TimeUtils.nowQatar(),
                  shelfLifeDays: (ingData['shelfLifeDays'] as num?)?.toInt(),
                ) ??
                (ingData['expiryDate'] is Timestamp
                    ? (ingData['expiryDate'] as Timestamp).toDate()
                    : null),
            shelfLifeDaysSnapshot: (ingData['shelfLifeDays'] as num?)?.toInt(),
          );
          updateData['branchExpiryBatches.$destBranchId'] = restored.batches;
          batchAllocations = restored.allocations;
        }
        transaction.update(_ingredientsCol.doc(ingredientId), updateData);

        if (receivedQty > 0) {
          final inMovRef = _movementsCol.doc();
          transaction.set(inMovRef, {
            'branchIds': [destBranchId],
            'relatedBranchIds': _normalizeIds([sourceBranchId, destBranchId]),
            'sourceBranchId': sourceBranchId,
            'sourceBranchName': data['sourceBranchName'],
            'destinationBranchId': destBranchId,
            'destinationBranchName': data['destinationBranchName'],
            'ingredientId': ingredientId,
            'ingredientName': ingredientName,
            'movementType': 'transfer_in',
            'itemType': AppConstants.transferItemTypeIngredient,
            'quantity': receivedQty,
            'balanceBefore': destStock,
            'balanceAfter': destStock + receivedQty,
            'referenceId': transferId,
            'transferId': transferId,
            'transferNumber': data['transferNumber'],
            'counterpartBranchId': sourceBranchId,
            'counterpartBranchName': data['sourceBranchName'],
            'reason': 'Stock received from ${data['sourceBranchName']}',
            if (batchAllocations.isNotEmpty) 'batchAllocations': batchAllocations,
            'recordedBy': receivedBy,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }

        // Record in-transit loss / shrinkage movement if discrepancy occurred
        if (transitLoss > 0.0001) {
          final lossMovRef = _movementsCol.doc();
          final lossReason = discrepancyReasonById[ingredientId] ??
              'Damaged or missing in transit from ${data['sourceBranchName']}';
          transaction.set(lossMovRef, {
            'branchIds': [destBranchId],
            'relatedBranchIds': _normalizeIds([sourceBranchId, destBranchId]),
            'sourceBranchId': sourceBranchId,
            'sourceBranchName': data['sourceBranchName'],
            'destinationBranchId': destBranchId,
            'destinationBranchName': data['destinationBranchName'],
            'ingredientId': ingredientId,
            'ingredientName': ingredientName,
            'movementType': 'transfer_in_shrinkage',
            'itemType': AppConstants.transferItemTypeIngredient,
            'quantity': -transitLoss,
            'balanceBefore': destStock + receivedQty,
            'balanceAfter': destStock + receivedQty,
            'referenceId': transferId,
            'transferId': transferId,
            'transferNumber': data['transferNumber'],
            'counterpartBranchId': sourceBranchId,
            'counterpartBranchName': data['sourceBranchName'],
            'reason': 'Transit loss: $lossReason',
            'recordedBy': receivedBy,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }
      }

      for (final item in dishItems) {
        final dispatchedQty = (item['quantity'] as num?)?.toDouble() ?? 0;
        final menuItemId = (item['menuItemId'] ?? '').toString();
        final itemName = (item['itemName'] ?? item['menuItemName'] ?? menuItemId).toString();
        final purpose = (item['purpose'] ?? DishStockService.purposePosOrOnline).toString();
        final linkedBulkOrderId = item['linkedBulkOrderId']?.toString();

        final hasExplicit = explicitReceivedQtyById.containsKey(menuItemId);
        final receivedQty = hasExplicit
            ? explicitReceivedQtyById[menuItemId]!.clamp(0.0, dispatchedQty)
            : dispatchedQty;
        final dishTransitLoss = dispatchedQty - receivedQty;
        if (dishTransitLoss > 0.0001) {
          hasAnyDiscrepancy = true;
          totalDiscrepancyQty += dishTransitLoss;
        }

        final snap = menuItemSnaps[menuItemId];
        final menuData = snap?.data() ?? {};
        final destStockBefore = DishStockService.getSellableStockFromData(
            menuData, destBranchId);

        // Clear full dispatched quantity from in-transit, credit only receivedQty to on-hand portions
        DishStockService.receivePortions(
          transaction,
          menuItemId: menuItemId,
          destBranchId: destBranchId,
          quantity: receivedQty,
          purpose: purpose,
          linkedBulkOrderId: linkedBulkOrderId,
          ensureBranchLinked: true,
          inTransitQuantityToClear: dispatchedQty,
        );

        if (receivedQty > 0) {
          final dishInRef = _movementsCol.doc();
          transaction.set(dishInRef, {
            'branchIds': [destBranchId],
            'relatedBranchIds': _normalizeIds([sourceBranchId, destBranchId]),
            'sourceBranchId': sourceBranchId,
            'sourceBranchName': data['sourceBranchName'],
            'destinationBranchId': destBranchId,
            'destinationBranchName': data['destinationBranchName'],
            'menuItemId': menuItemId,
            'ingredientName': itemName,
            'movementType': 'dish_transfer_in',
            'itemType': AppConstants.transferItemTypeDish,
            'quantity': receivedQty,
            'balanceBefore': destStockBefore,
            'balanceAfter': destStockBefore + receivedQty,
            'purpose': purpose,
            if (linkedBulkOrderId != null) 'linkedBulkOrderId': linkedBulkOrderId,
            'referenceId': transferId,
            'transferId': transferId,
            'transferNumber': data['transferNumber'],
            'counterpartBranchId': sourceBranchId,
            'counterpartBranchName': data['sourceBranchName'],
            'reason': 'Dish received from ${data['sourceBranchName']}',
            'recordedBy': receivedBy,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }

        // Record dish in-transit shrinkage movement if discrepancy occurred
        if (dishTransitLoss > 0.0001) {
          final dishLossMovRef = _movementsCol.doc();
          final lossReason = discrepancyReasonById[menuItemId] ??
              'Damaged or missing dish portions in transit from ${data['sourceBranchName']}';
          transaction.set(dishLossMovRef, {
            'branchIds': [destBranchId],
            'relatedBranchIds': _normalizeIds([sourceBranchId, destBranchId]),
            'sourceBranchId': sourceBranchId,
            'sourceBranchName': data['sourceBranchName'],
            'destinationBranchId': destBranchId,
            'destinationBranchName': data['destinationBranchName'],
            'menuItemId': menuItemId,
            'ingredientName': itemName,
            'movementType': 'transfer_in_shrinkage',
            'itemType': AppConstants.transferItemTypeDish,
            'quantity': -dishTransitLoss,
            'balanceBefore': destStockBefore + receivedQty,
            'balanceAfter': destStockBefore + receivedQty,
            'purpose': purpose,
            if (linkedBulkOrderId != null) 'linkedBulkOrderId': linkedBulkOrderId,
            'referenceId': transferId,
            'transferId': transferId,
            'transferNumber': data['transferNumber'],
            'counterpartBranchId': sourceBranchId,
            'counterpartBranchName': data['sourceBranchName'],
            'reason': 'Dish transit loss: $lossReason',
            'recordedBy': receivedBy,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }
      }

      transaction.update(transferRef, {
        'status': AppConstants.transferStatusReceived,
        'receivedBy': receivedBy,
        'receivedAt': FieldValue.serverTimestamp(),
        'lastStatusChangedAt': FieldValue.serverTimestamp(),
        if (notes != null && notes.isNotEmpty) 'receiveNotes': notes,
        if (receivedItems != null) 'receivedItems': receivedItems,
        'hasDiscrepancy': hasAnyDiscrepancy,
        if (hasAnyDiscrepancy) 'totalDiscrepancyQuantity': totalDiscrepancyQty,
      });
    });
    debugPrint('✅ Transfer $transferId received');
  }

  // ─── CANCEL ──────────────────────────────────────────────────────────────

  /// Cancels a transfer. If already approved (in-transit), rolls back stock.
  Future<void> cancelTransfer({
    required String transferId,
    required String cancelledBy,
    String? reason,
  }) async {
    if (await _useServerTransferCallables()) {
      if (!await ConnectionUtils.hasInternetConnection()) {
        await OfflineInventoryQueue.queueOperation(
          type: 'central_kitchen.cancel',
          createdBy: cancelledBy,
          description: 'Cancel transfer $transferId',
          idempotencyKey: 'ck_cancel_$transferId',
          payload: {
            'transferId': transferId,
            'cancelledBy': cancelledBy,
            'reason': reason,
          },
        );
        return;
      }
      await _callTransferFunction('ckCancelTransfer', {
        'transferId': transferId,
        'cancelledBy': cancelledBy,
        'reason': reason,
      });
      return;
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'central_kitchen.cancel',
        createdBy: cancelledBy,
        description: 'Cancel transfer $transferId',
        idempotencyKey: 'ck_cancel_$transferId',
        payload: {
          'transferId': transferId,
          'cancelledBy': cancelledBy,
          'reason': reason,
        },
      );
      return;
    }
    final transferRef = _transfersCol.doc(transferId);
    var finalStatus = '';

    // If in-transit, rollback stock
    await _db.runTransaction((transaction) async {
      final transferSnap = await transaction.get(transferRef);
      if (!transferSnap.exists) throw Exception('Transfer not found');

      final data = transferSnap.data() as Map<String, dynamic>;
      final status = data['status'] as String? ?? '';

      if (status == AppConstants.transferStatusReceived) {
        throw Exception('Cannot cancel a received transfer');
      }
      if (status == AppConstants.transferStatusCancelled) {
        throw Exception('Transfer is already cancelled');
      }
      finalStatus = status;

      final sourceBranchId = data['sourceBranchId'] as String;
      final destBranchId = data['destinationBranchId'] as String;
      final items = List<Map<String, dynamic>>.from(
        (data['items'] as List? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map)),
      );
      final ingredientQtyById = _ingredientQuantities(items);
      final transferBatchAllocations =
          _batchAllocationsByIngredient(data['batchAllocationsByIngredient']);
      final dishItems = items.where((item) {
        final t = (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
            .toString();
        return t == AppConstants.transferItemTypeDish;
      }).toList();

      // ── READ all documents first (Firestore transaction rule) ──
      final ingredientSnaps =
          <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final ingredientId in ingredientQtyById.keys) {
        ingredientSnaps[ingredientId] =
            await transaction.get(_ingredientsCol.doc(ingredientId));
      }

      final Map<String, DocumentSnapshot<Map<String, dynamic>>> menuItemSnaps =
          {};
      for (final item in dishItems) {
        final menuItemId = (item['menuItemId'] ?? '').toString();
        if (menuItemId.isNotEmpty && !menuItemSnaps.containsKey(menuItemId)) {
          menuItemSnaps[menuItemId] =
              await transaction.get(_menuItemsCol.doc(menuItemId));
        }
      }

      // Rollback logic for ingredients
      for (final entry in ingredientQtyById.entries) {
        final ingredientId = entry.key;
        final qty = entry.value;
        final ingSnap = ingredientSnaps[ingredientId];
        if (ingSnap == null || !ingSnap.exists) continue;

        final ingData = ingSnap.data()!;
        final branchStocks =
            ingData['branchStocks'] as Map<String, dynamic>? ?? {};
        final branchReserved =
            ingData['branchReservedStocks'] as Map<String, dynamic>? ?? {};
        final branchInTransit =
            ingData['branchInTransitStocks'] as Map<String, dynamic>? ?? {};
        final sourceStockBefore =
            (branchStocks[sourceBranchId] as num?)?.toDouble() ?? 0;
        final sourceReservedBefore =
            (branchReserved[sourceBranchId] as num?)?.toDouble() ?? 0;
        final destInTransitBefore =
            (branchInTransit[destBranchId] as num?)?.toDouble() ?? 0;

        if (status == AppConstants.transferStatusPending) {
          // Pending: release reserved stock only.
          transaction.update(_ingredientsCol.doc(ingredientId), {
            'branchReservedStocks.$sourceBranchId':
                max(0.0, double.parse((sourceReservedBefore - qty).toStringAsFixed(4))),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        } else if (status == AppConstants.transferStatusInTransit) {
          // In-Transit: restore source on-hand, clear destination in-transit.
          final updateData = <String, dynamic>{
            'branchStocks.$sourceBranchId': FieldValue.increment(qty),
            'branchInTransitStocks.$destBranchId':
                max(0.0, double.parse((destInTransitBefore - qty).toStringAsFixed(4))),
            'updatedAt': FieldValue.serverTimestamp(),
          };
          var batchAllocations = <Map<String, dynamic>>[];
          if (ingData['isPerishable'] == true) {
            final restored = PerishableBatchUtils.restoreAllocations(
              PerishableBatchUtils.batchesForBranch(ingData, sourceBranchId),
              allocations: transferBatchAllocations[ingredientId] ?? const [],
              fallbackQuantity: qty,
              branchId: sourceBranchId,
              unit: (ingData['unit'] ?? '').toString(),
              costPerUnit: _safeDouble(ingData['costPerUnit']),
              receivedAt: TimeUtils.nowQatar(),
              sourceType: 'transfer_cancel_rollback',
              sourceId: transferId,
              fallbackExpiryDate: PerishableBatchUtils.expiryFromShelfLife(
                    receivedAt: TimeUtils.nowQatar(),
                    shelfLifeDays: (ingData['shelfLifeDays'] as num?)?.toInt(),
                  ) ??
                  (ingData['expiryDate'] is Timestamp
                      ? (ingData['expiryDate'] as Timestamp).toDate()
                      : null),
              shelfLifeDaysSnapshot: (ingData['shelfLifeDays'] as num?)?.toInt(),
            );
            updateData['branchExpiryBatches.$sourceBranchId'] =
                restored.batches;
            batchAllocations = restored.allocations;
          }
          transaction.update(_ingredientsCol.doc(ingredientId), updateData);

          final rollbackRef = _movementsCol.doc();
          transaction.set(rollbackRef, {
            'branchIds': [sourceBranchId],
            'relatedBranchIds': _normalizeIds([sourceBranchId, destBranchId]),
            'sourceBranchId': sourceBranchId,
            'sourceBranchName': data['sourceBranchName'],
            'destinationBranchId': destBranchId,
            'destinationBranchName': data['destinationBranchName'],
            'ingredientId': ingredientId,
            'ingredientName': ingData['name'] ?? '',
            'movementType': 'transfer_rollback',
            'itemType': AppConstants.transferItemTypeIngredient,
            'quantity': qty,
            'balanceBefore': sourceStockBefore,
            'balanceAfter': sourceStockBefore + qty,
            'referenceId': transferId,
            'transferId': transferId,
            'transferNumber': data['transferNumber'],
            'counterpartBranchId': destBranchId,
            'counterpartBranchName': data['destinationBranchName'],
            'reason':
                'Transfer #${data['transferNumber']} cancelled - stock restored',
            if (batchAllocations.isNotEmpty) 'batchAllocations': batchAllocations,
            'recordedBy': cancelledBy,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }
      }

      // Rollback dish items if in-transit
      if (status == AppConstants.transferStatusInTransit) {
        for (final item in dishItems) {
          final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
          final menuItemId = (item['menuItemId'] ?? '').toString();
          final itemName = (item['itemName'] ?? item['menuItemName'] ?? menuItemId).toString();
          final purpose = (item['purpose'] ?? DishStockService.purposePosOrOnline).toString();
          final linkedBulkOrderId = item['linkedBulkOrderId']?.toString();

          final snap = menuItemSnaps[menuItemId];
          if (snap != null && snap.exists && menuItemId.isNotEmpty && qty > 0) {
            final menuData = snap.data() ?? {};
            final sourceStockBefore = DishStockService.getSellableStockFromData(
                menuData, sourceBranchId);

            DishStockService.rollbackDispatchedPortions(
              transaction,
              menuItemId: menuItemId,
              sourceBranchId: sourceBranchId,
              destBranchId: destBranchId,
              quantity: qty,
              purpose: purpose,
              linkedBulkOrderId: linkedBulkOrderId,
            );

            final rollbackRef = _movementsCol.doc();
            transaction.set(rollbackRef, {
              'branchIds': [sourceBranchId],
              'relatedBranchIds': _normalizeIds([sourceBranchId, destBranchId]),
              'sourceBranchId': sourceBranchId,
              'sourceBranchName': data['sourceBranchName'],
              'destinationBranchId': destBranchId,
              'destinationBranchName': data['destinationBranchName'],
              'menuItemId': menuItemId,
              'ingredientName': itemName,
              'movementType': 'dish_transfer_rollback',
              'itemType': AppConstants.transferItemTypeDish,
              'quantity': qty,
              'balanceBefore': sourceStockBefore,
              'balanceAfter': sourceStockBefore + qty,
              'purpose': purpose,
              if (linkedBulkOrderId != null) 'linkedBulkOrderId': linkedBulkOrderId,
              'referenceId': transferId,
              'transferId': transferId,
              'transferNumber': data['transferNumber'],
              'counterpartBranchId': destBranchId,
              'counterpartBranchName': data['destinationBranchName'],
              'reason':
                  'Transfer #${data['transferNumber']} cancelled - dish stock restored',
              'recordedBy': cancelledBy,
              'createdAt': FieldValue.serverTimestamp(),
            });
          }
        }
      }

      transaction.update(transferRef, {
        'status': AppConstants.transferStatusCancelled,
        'cancelledBy': cancelledBy,
        'cancelledAt': FieldValue.serverTimestamp(),
        'lastStatusChangedAt': FieldValue.serverTimestamp(),
        'cancelReason': reason ?? 'Cancelled by admin',
      });
    });

    debugPrint('✅ Transfer $transferId cancelled (was: $finalStatus)');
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
          ? _transfersCol.where(field, isEqualTo: chunk.first).where('status', isEqualTo: status)
          : _transfersCol.where(field, whereIn: chunk).where('status', isEqualTo: status));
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
