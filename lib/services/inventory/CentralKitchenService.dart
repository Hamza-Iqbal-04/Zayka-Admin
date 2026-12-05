import 'dart:async';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../exceptions/inventory_exceptions.dart';
import '../core/branch_query_snapshot_helper.dart';
import 'dish_stock_service.dart';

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
    if (items.isEmpty) throw Exception('Transfer must contain at least one item');
    if (sourceBranchId == destinationBranchId) {
      throw Exception('Source and destination branches must be different');
    }

    // Validate all items — each item must be either ingredient or dish
    for (int i = 0; i < items.length; i++) {
      final item = items[i];
      final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
      final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
      if (qty <= 0) throw Exception('Item ${i + 1}: quantity must be greater than 0');

      if (itemType == AppConstants.transferItemTypeDish) {
        if ((item['menuItemId'] ?? '').toString().isEmpty) {
          throw Exception('Item ${i + 1}: menuItemId is required for dish transfers');
        }
      } else {
        if ((item['ingredientId'] ?? '').toString().isEmpty) {
          throw Exception('Item ${i + 1}: ingredientId is required for ingredient transfers');
        }
      }
    }

    // Generate transfer number
    final transferNumber = await _generateTransferNumber();

    // Calculate total cost
    double totalCost = 0;
    for (final item in items) {
      final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
      final isDish = itemType == AppConstants.transferItemTypeDish;
      final qty = (item['quantity'] as num?)?.toDouble() ?? 0;
      final cost = ((isDish ? item['pricePerUnit'] : item['costPerUnit']) as num?)?.toDouble() ?? 0;
      totalCost += qty * cost;
    }

    final transferData = <String, dynamic>{
      'transferNumber': transferNumber,
      'sourceBranchId': sourceBranchId,
      'sourceBranchName': sourceBranchName,
      'destinationBranchId': destinationBranchId,
      'destinationBranchName': destinationBranchName,
      'transferType': transferType,
      'status': AppConstants.transferStatusPending,
      'items': items.map((item) {
        final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        if (itemType == AppConstants.transferItemTypeDish) {
          return {
            'itemType': AppConstants.transferItemTypeDish,
            'menuItemId': item['menuItemId'] ?? '',
            'itemName': item['itemName'] ?? item['menuItemName'] ?? '',
            'quantity': (item['quantity'] as num?)?.toDouble() ?? 0,
            'unit': item['unit'] ?? 'portions',
            'pricePerUnit': (item['pricePerUnit'] as num?)?.toDouble() ?? 0,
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
      'approvedBy': null,
      'approvedAt': null,
      'receivedBy': null,
      'receivedAt': null,
      // For querying: both branches can see this transfer
      'branchIds': [sourceBranchId, destinationBranchId],
    };

    await _db.runTransaction((transaction) async {
      // 1. READ all ingredient documents first (Firestore transaction rule)
      final Map<String, DocumentSnapshot<Map<String, dynamic>>> ingredientSnaps = {};
      for (final item in items) {
        final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        if (itemType == AppConstants.transferItemTypeIngredient) {
          final ingredientId = item['ingredientId'] as String;
          if (!ingredientSnaps.containsKey(ingredientId)) {
            ingredientSnaps[ingredientId] = await transaction.get(_ingredientsCol.doc(ingredientId));
          }
        }
      }

      // 2. VALIDATE: Ensure enough available stock at source branch
      for (final item in items) {
        final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        if (itemType == AppConstants.transferItemTypeIngredient) {
          final ingredientId = item['ingredientId'] as String;
          final qty = (item['quantity'] as num).toDouble();
          final ingSnap = ingredientSnaps[ingredientId];
          
          if (ingSnap != null && ingSnap.exists) {
            final ingData = ingSnap.data()!;
            final branchStocks = ingData['branchStocks'] as Map<String, dynamic>? ?? {};
            final branchReserved = ingData['branchReservedStocks'] as Map<String, dynamic>? ?? {};
            
            final onHand = (branchStocks[sourceBranchId] as num?)?.toDouble() ?? 0;
            final reserved = (branchReserved[sourceBranchId] as num?)?.toDouble() ?? 0;
            final available = onHand - reserved;

            if (available < qty) {
              final name = ingData['name'] ?? ingredientId;
              throw InsufficientStockException(
                'Insufficient stock for "$name": Available $available, Requested $qty',
                ingredientId: ingredientId,
                requested: qty,
                available: available,
              );
            }
          }
        }
      }

      // 3. WRITE: Update reserved stock at source branch
      for (final item in items) {
        final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        if (itemType == AppConstants.transferItemTypeIngredient) {
          final ingredientId = item['ingredientId'] as String;
          final qty = (item['quantity'] as num).toDouble();
          transaction.update(_ingredientsCol.doc(ingredientId), {
            'branchReservedStocks.$sourceBranchId': FieldValue.increment(qty),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }

      // 3. WRITE: Create transfer document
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
    await _db.runTransaction<void>((transaction) async {
      final transferRef = _transfersCol.doc(transferId);
      final transferSnap = await transaction.get(transferRef);

      if (!transferSnap.exists) throw Exception('Transfer not found');

      final data = transferSnap.data() as Map<String, dynamic>;
      final status = data['status'] as String? ?? '';

      if (status != AppConstants.transferStatusPending) {
        throw Exception('Transfer must be in pending status to approve. Current: $status');
      }

      final sourceBranchId = data['sourceBranchId'] as String;
      final destBranchId = data['destinationBranchId'] as String;
      final items = List<Map<String, dynamic>>.from(
        (data['items'] as List).map((e) => Map<String, dynamic>.from(e as Map)),
      );

      // ── Separate ingredient items from dish items ──
      final ingredientItems = items.where((item) {
        final t = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        return t == AppConstants.transferItemTypeIngredient;
      }).toList();

      final dishItems = items.where((item) {
        final t = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        return t == AppConstants.transferItemTypeDish;
      }).toList();

      // ── READ all ingredient documents first (Firestore transaction rule) ──
      final Map<String, DocumentSnapshot<Map<String, dynamic>>> ingredientSnaps = {};
      for (final item in ingredientItems) {
        final ingredientId = item['ingredientId']?.toString();
        if (ingredientId == null || ingredientId.isEmpty) continue; // skip bad/dish items
        if (!ingredientSnaps.containsKey(ingredientId)) {
          ingredientSnaps[ingredientId] = await transaction.get(_ingredientsCol.doc(ingredientId));
        }
      }

      // ── VALIDATE stock availability (ingredient items only) ──
      for (final item in ingredientItems) {
        final ingredientId = item['ingredientId']?.toString();
        if (ingredientId == null || ingredientId.isEmpty) continue;

        final qty = (item['quantity'] as num).toDouble();
        final ingSnap = ingredientSnaps[ingredientId];
        if (ingSnap == null || !ingSnap.exists) continue; // ingredient not found, skip

        final ingData = ingSnap.data()!;
        final branchStocks = ingData['branchStocks'] as Map<String, dynamic>? ?? {};
        
        // Ensure both branches exist in the map
        if (!branchStocks.containsKey(sourceBranchId)) {
          throw BranchNotSyncedException(
            'Source branch $sourceBranchId is missing in ingredient "${ingData['name'] ?? ingredientId}"',
            branchId: sourceBranchId,
            ingredientId: ingredientId,
          );
        }
        if (!branchStocks.containsKey(destBranchId)) {
          throw BranchNotSyncedException(
            'Destination branch $destBranchId is missing in ingredient "${ingData['name'] ?? ingredientId}"',
            branchId: destBranchId,
            ingredientId: ingredientId,
          );
        }

        final sourceStock = (branchStocks[sourceBranchId] as num?)?.toDouble() ?? 0;

        if (sourceStock < qty) {
          final name = ingData['name'] ?? ingredientId;
          throw InsufficientStockException(
            'Insufficient stock for "$name": available $sourceStock, requested $qty',
            ingredientId: ingredientId,
            requested: qty,
            available: sourceStock,
          );
        }
      }

      // ── WRITE: Execute stock movements for ingredient items ──
      for (final item in ingredientItems) {
        final ingredientId = item['ingredientId']?.toString();
        if (ingredientId == null || ingredientId.isEmpty) continue;

        final qty = (item['quantity'] as num).toDouble();
        final ingSnap = ingredientSnaps[ingredientId];
        if (ingSnap == null || !ingSnap.exists) continue; // safety: skip if not loaded
        final ingData = ingSnap.data()!;
        final branchStocks = ingData['branchStocks'] as Map<String, dynamic>? ?? {};
        final ingredientName = (ingData['name'] ?? '').toString();

        final sourceStock = (branchStocks[sourceBranchId] as num?)?.toDouble() ?? 0;
        final destStock = (branchStocks[destBranchId] as num?)?.toDouble() ?? 0;

        final newSourceStock = max(0.0, sourceStock - qty);
        final newDestStock = destStock + qty;

        // Update ingredient branch stocks:
        // - Deduct from on-hand at source
        // - Clear the reserved stock at source
        // - Add to IN-TRANSIT at destination
        transaction.update(_ingredientsCol.doc(ingredientId), {
          'branchStocks.$sourceBranchId': FieldValue.increment(-qty),
          'branchReservedStocks.$sourceBranchId': FieldValue.increment(-qty),
          'branchInTransitStocks.$destBranchId': FieldValue.increment(qty),
          'updatedAt': FieldValue.serverTimestamp(),
        });

        // Create transfer_out movement (source)
        final outMovRef = _movementsCol.doc();
        transaction.set(outMovRef, {
          'branchIds': [sourceBranchId],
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
          'recordedBy': approvedBy,
          'createdAt': FieldValue.serverTimestamp(),
        });

        // Create transfer_in movement (destination)
        final inMovRef = _movementsCol.doc();
        transaction.set(inMovRef, {
          'branchIds': [destBranchId],
          'ingredientId': ingredientId,
          'ingredientName': ingredientName,
          'movementType': 'transfer_in',
          'itemType': AppConstants.transferItemTypeIngredient,
          'quantity': qty,
          'balanceBefore': destStock,
          'balanceAfter': newDestStock,
          'referenceId': transferId,
          'transferId': transferId,
          'transferNumber': data['transferNumber'],
          'counterpartBranchId': sourceBranchId,
          'counterpartBranchName': data['sourceBranchName'],
          'reason': 'Stock transfer from ${data['sourceBranchName']}',
          'recordedBy': approvedBy,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }

      // ── WRITE: Dish items — deduct from source and set in-transit at destination ──
      for (final item in dishItems) {
        final qty = (item['quantity'] as num).toDouble();
        final menuItemId = (item['menuItemId'] ?? '').toString();
        final itemName = (item['itemName'] ?? '').toString();
        final purpose = (item['purpose'] ?? item['productionPurpose'] ?? '').toString();
        final linkedBulkOrderId = item['linkedBulkOrderId']?.toString() ?? item['bulkOrderId']?.toString();

        if (menuItemId.isNotEmpty && qty > 0) {
          DishStockService.dispatchPortions(
            transaction,
            menuItemId: menuItemId,
            sourceBranchId: sourceBranchId,
            destBranchId: destBranchId,
            quantity: qty,
            purpose: purpose,
            linkedBulkOrderId: linkedBulkOrderId,
          );
        }

        // Log dish dispatch from source
        final dishOutRef = _movementsCol.doc();
        transaction.set(dishOutRef, {
          'branchIds': [sourceBranchId],
          'menuItemId': menuItemId,
          'ingredientName': itemName, // reuse field for UI compatibility
          'movementType': 'dish_transfer_out',
          'itemType': AppConstants.transferItemTypeDish,
          'quantity': -qty,
          'referenceId': transferId,
          'transferId': transferId,
          'transferNumber': data['transferNumber'],
          'counterpartBranchId': destBranchId,
          'counterpartBranchName': data['destinationBranchName'],
          'reason': 'Dish dispatch to ${data['destinationBranchName']}',
          'recordedBy': approvedBy,
          'createdAt': FieldValue.serverTimestamp(),
        });

        // Log dish in-transit for destination
        final dishInRef = _movementsCol.doc();
        transaction.set(dishInRef, {
          'branchIds': [destBranchId],
          'menuItemId': menuItemId,
          'ingredientName': itemName,
          'movementType': 'dish_transfer_in_transit',
          'itemType': AppConstants.transferItemTypeDish,
          'quantity': qty,
          'referenceId': transferId,
          'transferId': transferId,
          'transferNumber': data['transferNumber'],
          'counterpartBranchId': sourceBranchId,
          'counterpartBranchName': data['sourceBranchName'],
          'reason': 'Dish in-transit from ${data['sourceBranchName']}',
          'recordedBy': approvedBy,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }

      // Update transfer status
      transaction.update(transferRef, {
        'status': AppConstants.transferStatusInTransit,
        'approvedBy': approvedBy,
        'approvedAt': FieldValue.serverTimestamp(),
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
  }) async {
    final transferRef = _transfersCol.doc(transferId);
    await _db.runTransaction((transaction) async {
      final transferSnap = await transaction.get(transferRef);
      if (!transferSnap.exists) throw Exception('Transfer not found');

      final data = transferSnap.data() as Map<String, dynamic>;
      final status = data['status'] as String? ?? '';
      if (status != AppConstants.transferStatusInTransit) {
        throw Exception('Transfer must be in-transit to receive. Current: $status');
      }

      final sourceBranchId = (data['sourceBranchId'] ?? '').toString();
      final destBranchId = data['destinationBranchId'] as String;
      final items = List<Map<String, dynamic>>.from(data['items'] ?? []);

      // ── READ all ingredients first (Firestore transaction rule) ──
      final Map<String, DocumentSnapshot<Map<String, dynamic>>> ingSnaps = {};
      for (final item in items) {
        final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        if (itemType == AppConstants.transferItemTypeIngredient) {
          final ingredientId = item['ingredientId'] as String;
          if (!ingSnaps.containsKey(ingredientId)) {
            ingSnaps[ingredientId] = await transaction.get(_ingredientsCol.doc(ingredientId));
          }
        }
      }

      // Update ingredient and dish stocks
      for (final item in items) {
        final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        if (itemType == AppConstants.transferItemTypeIngredient) {
          final ingredientId = item['ingredientId'] as String;
          final qty = (item['quantity'] as num).toDouble();
          
          final ingSnap = ingSnaps[ingredientId];
          if (ingSnap != null && ingSnap.exists) {
            final ingData = ingSnap.data()!;
            final branchStocks = ingData['branchStocks'] as Map<String, dynamic>? ?? {};
            
            if (!branchStocks.containsKey(destBranchId)) {
              throw BranchNotSyncedException(
                'Destination branch $destBranchId is missing in ingredient "${ingData['name'] ?? ingredientId}"',
                branchId: destBranchId,
                ingredientId: ingredientId,
              );
            }
          }

          transaction.update(_ingredientsCol.doc(ingredientId), {
            'branchInTransitStocks.$destBranchId': FieldValue.increment(-qty),
            'branchStocks.$destBranchId': FieldValue.increment(qty),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        } else if (itemType == AppConstants.transferItemTypeDish) {
          final menuItemId = (item['menuItemId'] ?? '').toString();
          final qty = (item['quantity'] as num).toDouble();
          final purpose = (item['purpose'] ?? item['productionPurpose'] ?? '').toString();
          final linkedBulkOrderId = item['linkedBulkOrderId']?.toString() ?? item['bulkOrderId']?.toString();

          if (menuItemId.isNotEmpty && qty > 0) {
            DishStockService.receivePortions(
              transaction,
              menuItemId: menuItemId,
              destBranchId: destBranchId,
              quantity: qty,
              purpose: purpose,
              linkedBulkOrderId: linkedBulkOrderId,
              ensureBranchLinked: true,
            );

            // Log dish receipt at destination
            final inMovRef = _movementsCol.doc();
            transaction.set(inMovRef, {
              'branchIds': [destBranchId],
              'menuItemId': menuItemId,
              'ingredientName': (item['itemName'] ?? menuItemId).toString(),
              'movementType': linkedBulkOrderId != null && linkedBulkOrderId.isNotEmpty
                  ? 'bulk_dish_allocation_received'
                  : 'dish_transfer_in',
              'itemType': AppConstants.transferItemTypeDish,
              'quantity': qty,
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
        }
      }

      transaction.update(transferRef, {
        'status': AppConstants.transferStatusReceived,
        'receivedBy': receivedBy,
        'receivedAt': FieldValue.serverTimestamp(),
        if (notes != null && notes.isNotEmpty) 'receiveNotes': notes,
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
    final transferRef = _transfersCol.doc(transferId);
    final transferSnap = await transferRef.get();

    if (!transferSnap.exists) throw Exception('Transfer not found');

    final data = transferSnap.data()!;
    final status = data['status'] as String? ?? '';

    if (status == AppConstants.transferStatusReceived) {
      throw Exception('Cannot cancel a received transfer');
    }
    if (status == AppConstants.transferStatusCancelled) {
      throw Exception('Transfer is already cancelled');
    }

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

      final sourceBranchId = data['sourceBranchId'] as String;
      final destBranchId = data['destinationBranchId'] as String;
      final items = List<Map<String, dynamic>>.from(data['items'] ?? []);

      // Rollback logic
      for (final item in items) {
        final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        if (itemType == AppConstants.transferItemTypeIngredient) {
          final ingredientId = item['ingredientId'] as String;
          final qty = (item['quantity'] as num).toDouble();

          if (status == AppConstants.transferStatusPending) {
            // Pending: Just clear reserved stock
            transaction.update(_ingredientsCol.doc(ingredientId), {
              'branchReservedStocks.$sourceBranchId': FieldValue.increment(-qty),
              'updatedAt': FieldValue.serverTimestamp(),
            });
          } else if (status == AppConstants.transferStatusInTransit) {
            // In-Transit: restore source on-hand, clear destination in-transit
            transaction.update(_ingredientsCol.doc(ingredientId), {
              'branchStocks.$sourceBranchId': FieldValue.increment(qty),
              'branchInTransitStocks.$destBranchId': FieldValue.increment(-qty),
              'updatedAt': FieldValue.serverTimestamp(),
            });
            
            // ── Log rollback movements for auditing ──
            final ingRef = _ingredientsCol.doc(ingredientId);
            final ingSnap = await transaction.get(ingRef); // Already read in loop or earlier
            final ingData = ingSnap.data()!;
            final branchStocks = ingData['branchStocks'] as Map<String, dynamic>? ?? {};
            final sourceStockBefore = (branchStocks[sourceBranchId] as num?)?.toDouble() ?? 0;

            final rollbackRef = _movementsCol.doc();
            transaction.set(rollbackRef, {
              'branchIds': [sourceBranchId],
              'ingredientId': ingredientId,
              'ingredientName': ingData['name'] ?? '',
              'movementType': 'transfer_rollback',
              'quantity': qty,
              'balanceBefore': sourceStockBefore,
              'balanceAfter': sourceStockBefore + qty,
              'referenceId': data['id'] ?? transferId,
              'transferNumber': data['transferNumber'],
              'reason': 'Transfer #${data['transferNumber']} cancelled - stock restored',
              'recordedBy': cancelledBy,
              'createdAt': FieldValue.serverTimestamp(),
            });
          }
        } else if (itemType == AppConstants.transferItemTypeDish) {
          final menuItemId = (item['menuItemId'] ?? '').toString();
          final qty = (item['quantity'] as num).toDouble();
          final purpose = (item['purpose'] ?? item['productionPurpose'] ?? '').toString();
          final linkedBulkOrderId = item['linkedBulkOrderId']?.toString() ?? item['bulkOrderId']?.toString();

          if (status == AppConstants.transferStatusInTransit && menuItemId.isNotEmpty && qty > 0) {
            DishStockService.rollbackDispatchedPortions(
              transaction,
              menuItemId: menuItemId,
              sourceBranchId: sourceBranchId,
              destBranchId: destBranchId,
              quantity: qty,
              purpose: purpose,
              linkedBulkOrderId: linkedBulkOrderId,
            );

            // Log dish rollback movement
            final rollbackRef = _movementsCol.doc();
            transaction.set(rollbackRef, {
              'branchIds': [sourceBranchId],
              'menuItemId': menuItemId,
              'ingredientName': (item['itemName'] ?? menuItemId).toString(),
              'movementType': 'dish_transfer_rollback',
              'itemType': AppConstants.transferItemTypeDish,
              'quantity': qty,
              'referenceId': data['id'] ?? transferId,
              'transferId': transferId,
              'transferNumber': data['transferNumber'],
              'counterpartBranchId': destBranchId,
              'counterpartBranchName': data['destinationBranchName'],
              'reason': 'Transfer #${data['transferNumber']} cancelled - dish portions restored',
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
        'cancelReason': reason ?? 'Cancelled by admin',
      });
    });

    debugPrint('✅ Transfer $transferId cancelled (was: $status)');
  }

  /// Rolls back stock movements for an approved transfer.
  Future<void> _rollbackTransferStock(
    String transferId,
    Map<String, dynamic> transferData,
    String cancelledBy,
  ) async {
    await _db.runTransaction<void>((transaction) async {
      final sourceBranchId = transferData['sourceBranchId'] as String;
      final destBranchId = transferData['destinationBranchId'] as String;
      final items = List<Map<String, dynamic>>.from(
        (transferData['items'] as List).map((e) => Map<String, dynamic>.from(e as Map)),
      );

      // Read all ingredient docs first (only ingredient-type items have ingredientId)
      final Map<String, DocumentSnapshot<Map<String, dynamic>>> ingredientSnaps = {};
      for (final item in items) {
        final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        if (itemType == AppConstants.transferItemTypeDish) continue;
        final ingredientId = item['ingredientId']?.toString();
        if (ingredientId == null || ingredientId.isEmpty) continue;
        if (!ingredientSnaps.containsKey(ingredientId)) {
          ingredientSnaps[ingredientId] =
              await transaction.get(_ingredientsCol.doc(ingredientId));
        }
      }

      // Reverse the stock movements (ingredient items only)
      for (final item in items) {
        final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
        if (itemType == AppConstants.transferItemTypeDish) continue;
        final ingredientId = item['ingredientId']?.toString();
        if (ingredientId == null || ingredientId.isEmpty) continue;
        final qty = (item['quantity'] as num).toDouble();
        final ingSnap = ingredientSnaps[ingredientId];
        if (ingSnap == null || !ingSnap.exists) continue;

        final ingData = ingSnap.data()!;
        final branchStocks = ingData['branchStocks'] as Map<String, dynamic>? ?? {};
        final ingredientName = (ingData['name'] ?? '').toString();

        final sourceStock = (branchStocks[sourceBranchId] as num?)?.toDouble() ?? 0;
        final destStock = (branchStocks[destBranchId] as num?)?.toDouble() ?? 0;

        // Reverse: add back to source, deduct from destination
        final newSourceStock = sourceStock + qty;
        final newDestStock = max(0.0, destStock - qty);

        transaction.update(_ingredientsCol.doc(ingredientId), {
          'branchStocks.$sourceBranchId': newSourceStock,
          'branchStocks.$destBranchId': newDestStock,
          'updatedAt': FieldValue.serverTimestamp(),
        });

        // Log rollback movements
        final rollbackOutRef = _movementsCol.doc();
        transaction.set(rollbackOutRef, {
          'branchIds': [sourceBranchId],
          'ingredientId': ingredientId,
          'ingredientName': ingredientName,
          'movementType': 'transfer_rollback_in',
          'quantity': qty,
          'balanceBefore': sourceStock,
          'balanceAfter': newSourceStock,
          'referenceId': transferId,
          'transferId': transferId,
          'reason': 'Transfer cancelled — stock restored',
          'recordedBy': cancelledBy,
          'createdAt': FieldValue.serverTimestamp(),
        });

        final rollbackInRef = _movementsCol.doc();
        transaction.set(rollbackInRef, {
          'branchIds': [destBranchId],
          'ingredientId': ingredientId,
          'ingredientName': ingredientName,
          'movementType': 'transfer_rollback_out',
          'quantity': -qty,
          'balanceBefore': destStock,
          'balanceAfter': newDestStock,
          'referenceId': transferId,
          'transferId': transferId,
          'reason': 'Transfer cancelled — stock reversed',
          'recordedBy': cancelledBy,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }
    }).timeout(const Duration(seconds: 30));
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
  }) {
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
    // Super admin with ALL branches filter → unscoped, see everything
    if (isSuperAdmin && branchIds.isEmpty) {
      return _transfersCol
          .where('status', isEqualTo: status)
          .snapshots()
          .map(_mapSnap);
    }

    // Pick the correct Firestore field based on role
    final field = roleFilter == 'source' ? 'sourceBranchId' : 'destinationBranchId';

    if (branchIds.length == 1) {
      return _transfersCol
          .where(field, isEqualTo: branchIds.first)
          .where('status', isEqualTo: status)
          .snapshots()
          .map(_mapSnap);
    }

    // Multiple branches — fan-out and merge client-side
    // (Firestore doesn't support `whereIn` + `where` compound on different fields)
    final streams = branchIds.map((id) => _transfersCol
        .where(field, isEqualTo: id)
        .where('status', isEqualTo: status)
        .snapshots()
        .map(_mapSnap));

    return streams.fold<Stream<List<Map<String, dynamic>>>>(
      Stream.value([]),
      (combined, stream) => combined.asyncMap((prev) async {
        final next = await stream.first;
        final merged = [...prev, ...next];
        // Deduplicate
        final seen = <String>{};
        final result = <Map<String, dynamic>>[];
        for (final t in merged) {
          if (seen.add(t['id'] as String)) result.add(t);
        }
        result.sort((a, b) {
          final da = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
          final db = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
          return db.compareTo(da);
        });
        return result;
      }),
    );
  }

  List<Map<String, dynamic>> _mapSnap(QuerySnapshot<Map<String, dynamic>> snap) {
    final list = snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
    list.sort((a, b) {
      final da = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
      final db = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
      return db.compareTo(da);
    });
    return list;
  }

  /// Stream all transfers visible to specified branches.
  Stream<List<Map<String, dynamic>>> streamTransfers(
    List<String> branchIds, {
    String? statusFilter,
    bool isSuperAdmin = false,
  }) {
    if (branchIds.isEmpty && !isSuperAdmin) return const Stream.empty();

    Query<Map<String, dynamic>> q = _transfersCol;

    if (statusFilter != null && statusFilter.isNotEmpty) {
      q = q.where('status', isEqualTo: statusFilter);
    }

    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Central kitchen transfers',
    ).map((snap) {
      final list = snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
      // Client-side sort by createdAt descending
      list.sort((a, b) {
        final dateA = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
        final dateB = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
        return dateB.compareTo(dateA);
      });
      return list;
    });
  }

  /// Stream pending transfers for a specific branch (for approval queue).
  Stream<List<Map<String, dynamic>>> streamPendingForBranch(String branchId) {
    return _transfersCol
        .where('sourceBranchId', isEqualTo: branchId)
        .where('status', isEqualTo: AppConstants.transferStatusPending)
        .snapshots()
        .map((snap) {
      final list = snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
      list.sort((a, b) {
        final dateA = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
        final dateB = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
        return dateB.compareTo(dateA);
      });
      return list;
    });
  }

  /// Stream incoming transfers (for receiving).
  Stream<List<Map<String, dynamic>>> streamIncomingTransfers(String branchId) {
    return _transfersCol
        .where('destinationBranchId', isEqualTo: branchId)
        .where('status', isEqualTo: AppConstants.transferStatusInTransit)
        .snapshots()
        .map((snap) {
      final list = snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
      list.sort((a, b) {
        final dateA = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
        final dateB = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
        return dateB.compareTo(dateA);
      });
      return list;
    });
  }

  // ─── FETCH ───────────────────────────────────────────────────────────────

  /// Get a single transfer by ID.
  Future<Map<String, dynamic>?> getTransfer(String transferId) async {
    final doc = await _transfersCol.doc(transferId).get();
    if (!doc.exists) return null;
    return {'id': doc.id, ...doc.data()!};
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
    if (branchIds.isEmpty && !isSuperAdmin) return [];

    Query<Map<String, dynamic>> q = _transfersCol;

    if (statusFilter != null && statusFilter.isNotEmpty) {
      q = q.where('status', isEqualTo: statusFilter);
    }

    if (transferType != null && transferType.isNotEmpty) {
      q = q.where('transferType', isEqualTo: transferType);
    }

    final docs = await BranchQuerySnapshotHelper.getByBranches(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Central kitchen transfer history',
    );
    final list = docs.map((d) => {'id': d.id, ...d.data()}).toList();

    // Client-side date filtering and sorting
    final filtered = list.where((t) {
      final createdAt = (t['createdAt'] as Timestamp?)?.toDate();
      if (createdAt == null) return true;
      if (start != null && createdAt.isBefore(start)) return false;
      if (end != null && createdAt.isAfter(end)) return false;
      return true;
    }).toList();

    filtered.sort((a, b) {
      final dateA = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
      final dateB = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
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
        .map((snap) => snap.docs.map((d) => {'id': d.id, ...d.data()}).toList());
  }

  /// Get all non-CK branches (for transfer destinations).
  Future<List<Map<String, dynamic>>> getReceivingBranches() async {
    final snap = await _branchCol.get();
    return snap.docs
        .where((d) {
          final data = d.data();
          return data['isCentralKitchen'] != true;
        })
        .map((d) => {'id': d.id, ...d.data()})
        .toList();
  }

  /// Get all branches (for selection).
  Future<List<Map<String, dynamic>>> getAllBranches() async {
    final snap = await _branchCol.get();
    return snap.docs.map((d) => {'id': d.id, ...d.data()}).toList();
  }

  /// Get transfer statistics for a branch.
  Future<Map<String, dynamic>> getTransferStats(String branchId) async {
    final now = DateTime.now();
    final startOfMonth = DateTime(now.year, now.month, 1);

    final outgoing = await _transfersCol
        .where('sourceBranchId', isEqualTo: branchId)
        .where('status', isEqualTo: AppConstants.transferStatusReceived)
        .get();

    final incoming = await _transfersCol
        .where('destinationBranchId', isEqualTo: branchId)
        .where('status', isEqualTo: AppConstants.transferStatusReceived)
        .get();

    final pending = await _transfersCol
        .where('branchIds', arrayContains: branchId)
        .where('status', isEqualTo: AppConstants.transferStatusPending)
        .get();

    final inTransit = await _transfersCol
        .where('branchIds', arrayContains: branchId)
        .where('status', isEqualTo: AppConstants.transferStatusInTransit)
        .get();

    // Calculate month totals
    double monthOutValue = 0;
    double monthInValue = 0;

    for (final doc in outgoing.docs) {
      final createdAt = (doc.data()['createdAt'] as Timestamp?)?.toDate();
      if (createdAt != null && createdAt.isAfter(startOfMonth)) {
        monthOutValue += (doc.data()['totalCost'] as num?)?.toDouble() ?? 0;
      }
    }

    for (final doc in incoming.docs) {
      final createdAt = (doc.data()['createdAt'] as Timestamp?)?.toDate();
      if (createdAt != null && createdAt.isAfter(startOfMonth)) {
        monthInValue += (doc.data()['totalCost'] as num?)?.toDouble() ?? 0;
      }
    }

    return {
      'totalOutgoing': outgoing.docs.length,
      'totalIncoming': incoming.docs.length,
      'pendingCount': pending.docs.length,
      'inTransitCount': inTransit.docs.length,
      'monthOutgoingValue': monthOutValue,
      'monthIncomingValue': monthInValue,
    };
  }

  // ─── HELPERS ─────────────────────────────────────────────────────────────

  Future<String> _generateTransferNumber() async {
    final now = DateTime.now();
    final prefix = 'TRF-${now.year}-${now.month.toString().padLeft(2, '0')}';

    final startOfMonth = DateTime(now.year, now.month, 1);
    final endOfMonth = DateTime(now.year, now.month + 1, 1);

    final snap = await _transfersCol
        .where('createdAt', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfMonth))
        .where('createdAt', isLessThan: Timestamp.fromDate(endOfMonth))
        .get();

    final seqNum = snap.docs.length + 1;
    return '$prefix-${seqNum.toString().padLeft(4, '0')}';
  }

  // ─── ANALYTICS ────────────────────────────────────────────────────────────

  /// Returns aggregated transfer analytics for a date range.
  /// Includes per-branch breakdowns, top items, and value metrics.
  Future<Map<String, dynamic>> getAnalyticsData(
    List<String> branchIds, {
    required DateTime start,
    required DateTime end,
    bool isSuperAdmin = false,
  }) async {
    Query<Map<String, dynamic>> q = _transfersCol;

    final docs = await BranchQuerySnapshotHelper.getByBranches(
      baseQuery: q,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Central kitchen analytics',
    );
    final all = docs.map((d) => {'id': d.id, ...d.data()}).toList();

    // Filter by date range client-side
    final filtered = all.where((t) {
      final createdAt = (t['createdAt'] as Timestamp?)?.toDate();
      if (createdAt == null) return false;
      return !createdAt.isBefore(start) && !createdAt.isAfter(end);
    }).toList();

    // Aggregate
    int totalCount = filtered.length;
    int receivedCount = filtered.where((t) => t['status'] == AppConstants.transferStatusReceived).length;
    int pendingCount = filtered.where((t) => t['status'] == AppConstants.transferStatusPending).length;
    int inTransitCount = filtered.where((t) => t['status'] == AppConstants.transferStatusInTransit).length;
    int cancelledCount = filtered.where((t) => t['status'] == AppConstants.transferStatusCancelled).length;
    double totalValue = 0;
    double receivedValue = 0;

    // Per-branch breakdown: how much each branch received
    final Map<String, double> valueByDestBranch = {};
    final Map<String, int> countByDestBranch = {};

    // Top items: name -> quantity
    final Map<String, double> topItems = {};
    final Map<String, String> topItemTypes = {};

    for (final t in filtered) {
      final cost = (t['totalCost'] as num?)?.toDouble() ?? 0;
      totalValue += cost;
      if (t['status'] == AppConstants.transferStatusReceived) receivedValue += cost;

      final destId = (t['destinationBranchId'] ?? '').toString();
      final destName = (t['destinationBranchName'] ?? destId).toString();
      valueByDestBranch[destName] = (valueByDestBranch[destName] ?? 0) + cost;
      countByDestBranch[destName] = (countByDestBranch[destName] ?? 0) + 1;

      // Aggregate items
      final items = List<Map<String, dynamic>>.from(
        (t['items'] as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)),
      );
      for (final item in items) {
        final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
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
    final topItemsList = sortedItems.take(10).map((e) => {
      'name': e.key,
      'quantity': e.value,
      'itemType': topItemTypes[e.key] ?? AppConstants.transferItemTypeIngredient,
    }).toList();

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
      'topItems': topItemsList,
    };
  }

  // ─── ALERTS ──────────────────────────────────────────────────────────────

  /// Stream pending transfers where [branchId] is the SOURCE (i.e., they need to dispatch).
  /// Used by the CK alert system to notify when a branch requests stock.
  Stream<List<Map<String, dynamic>>> streamPendingAlertsForBranch(String branchId) {
    if (branchId.isEmpty) return const Stream.empty();
    return _transfersCol
        .where('sourceBranchId', isEqualTo: branchId)
        .where('status', isEqualTo: AppConstants.transferStatusPending)
        .snapshots()
        .map((snap) =>
            snap.docs.map((d) => {'id': d.id, ...d.data()}).toList());
  }

  /// Stream pending transfers where [branchId] is the DESTINATION (they requested).
  Stream<List<Map<String, dynamic>>> streamIncomingRequestsForBranch(String branchId) {
    if (branchId.isEmpty) return const Stream.empty();
    return _transfersCol
        .where('destinationBranchId', isEqualTo: branchId)
        .where('status', isEqualTo: AppConstants.transferStatusPending)
        .snapshots()
        .map((snap) =>
            snap.docs.map((d) => {'id': d.id, ...d.data()}).toList());
  }

  /// Get all menu items for dish selection in transfer dialog.
  Future<List<Map<String, dynamic>>> getMenuItems() async {
    final snap = await _menuItemsCol.where('isAvailable', isEqualTo: true).get();
    return snap.docs.map((d) => {'id': d.id, ...d.data()}).toList()
      ..sort((a, b) => (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));
  }
}
