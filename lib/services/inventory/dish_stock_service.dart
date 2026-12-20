import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';

/// ═══════════════════════════════════════════════════════════════════════════
/// DISH STOCK SERVICE
/// ═══════════════════════════════════════════════════════════════════════════
/// Manages dish portion stock pools on `menu_items` documents.
/// Dispatches and receipts track purpose-split portion pools:
///   - `pos_sale`: Available for POS and Online Ordering.
///   - `bulk_order`: Locked exclusively for a specific bulk order.
/// ═══════════════════════════════════════════════════════════════════════════
class DishStockService {
  static const String purposePosOrOnline = 'pos_sale';
  static const String purposeBulkOrder = 'bulk_order';

  static final FirebaseFirestore _db = FirebaseFirestore.instance;

  static CollectionReference<Map<String, dynamic>> get _menuItemsCol =>
      _db.collection(AppConstants.collectionMenuItems);

  // ── READ HELPERS ─────────────────────────────────────────────────────────

  /// Gets total sellable portion stock for [menuItemId] at [branchId] (`pos_sale` pool only).
  /// Excludes expired stock if expiry timestamp is set.
  static Future<double> getSellableStock(String menuItemId, String branchId) async {
    if (menuItemId.isEmpty || branchId.isEmpty) return 0.0;
    try {
      final doc = await _menuItemsCol.doc(menuItemId).get();
      if (!doc.exists) return 0.0;
      final data = doc.data() ?? {};
      return getSellableStockFromData(data, branchId);
    } catch (e) {
      debugPrint('DishStockService.getSellableStock error: $e');
      return 0.0;
    }
  }

  /// Calculates sellable portion stock from a menu item data map.
  static double getSellableStockFromData(Map<String, dynamic> data, String branchId) {
    if (branchId.isEmpty) return 0.0;
    
    // Check expiry
    final expiryMap = data['branchPortionExpiry'] as Map<String, dynamic>?;
    if (expiryMap != null && expiryMap[branchId] != null) {
      final expiryRaw = expiryMap[branchId];
      DateTime? expiryDate;
      if (expiryRaw is Timestamp) {
        expiryDate = expiryRaw.toDate();
      } else if (expiryRaw is String) {
        expiryDate = DateTime.tryParse(expiryRaw);
      }
      if (expiryDate != null && DateTime.now().isAfter(expiryDate)) {
        return 0.0; // Expired
      }
    }

    final stocksMap = data['branchPortionStocks'] as Map<String, dynamic>?;
    if (stocksMap == null || stocksMap[branchId] == null) return 0.0;
    
    final branchPools = stocksMap[branchId];
    if (branchPools is Map) {
      final qty = (branchPools[purposePosOrOnline] as num?)?.toDouble() ?? 0.0;
      return qty > 0 ? qty : 0.0;
    } else if (branchPools is num) {
      // Fallback for flat numbers
      return branchPools.toDouble() > 0 ? branchPools.toDouble() : 0.0;
    }
    return 0.0;
  }

  /// Calculates net sellable portion stock at [branchId] (pos_sale pool).
  /// Physical on-hand stock is already net of all dispatched transfers.
  /// Incoming in-transit shipments do not reduce existing on-hand portions.
  static double getSellableStockConsideringInTransit(Map<String, dynamic> data, String branchId) {
    return getSellableStockFromData(data, branchId);
  }

  static Future<double> getBulkOrderStock({
    required String menuItemId,
    required String branchId,
    required String bulkOrderId,
  }) async {
    if (menuItemId.isEmpty || branchId.isEmpty || bulkOrderId.isEmpty) return 0.0;
    try {
      final doc = await _menuItemsCol.doc(menuItemId).get();
      if (!doc.exists) return 0.0;
      final data = doc.data() ?? {};
      return getBulkOrderStockFromData(data, branchId, bulkOrderId);
    } catch (e) {
      debugPrint('DishStockService.getBulkOrderStock error: $e');
      return 0.0;
    }
  }

  /// Resolves the actual key under `branchPortionStocks.$branchId.bulk_order` that matches [bulkOrderId].
  /// Matches exact key, trimmed, case-insensitive, with/without 'bulk_' prefix, and suffix matches.
  static String? findBulkOrderStockKey(Map<String, dynamic> data, String branchId, String bulkOrderId) {
    if (branchId.isEmpty || bulkOrderId.trim().isEmpty) return null;
    final stocksMap = data['branchPortionStocks'] as Map<String, dynamic>?;
    if (stocksMap == null || stocksMap[branchId] == null) return null;

    final branchPools = stocksMap[branchId];
    if (branchPools is! Map) return null;
    final bulkOrdersMap = branchPools[purposeBulkOrder];
    if (bulkOrdersMap is! Map || bulkOrdersMap.isEmpty) return null;

    final cleanId = bulkOrderId.trim();
    final cleanLower = cleanId.toLowerCase();
    final withoutBulkPrefix = cleanLower.startsWith('bulk_') ? cleanLower.substring(5) : cleanLower;

    // 1. Direct exact key match
    if (bulkOrdersMap.containsKey(cleanId)) {
      final qty = (bulkOrdersMap[cleanId] as num?)?.toDouble() ?? 0.0;
      if (qty > 0) return cleanId;
    }

    // 2. Case-insensitive & prefix-flexible match
    String? fallbackMatch;
    for (final entry in bulkOrdersMap.entries) {
      final kStr = entry.key.toString().trim();
      final qty = (entry.value as num?)?.toDouble() ?? 0.0;
      if (qty <= 0) continue;

      final kLower = kStr.toLowerCase();
      final kWithoutBulk = kLower.startsWith('bulk_') ? kLower.substring(5) : kLower;

      if (kLower == cleanLower || kWithoutBulk == withoutBulkPrefix) {
        return kStr;
      }
      if (withoutBulkPrefix.isNotEmpty &&
          (kWithoutBulk.endsWith(withoutBulkPrefix) || withoutBulkPrefix.endsWith(kWithoutBulk))) {
        fallbackMatch ??= kStr;
      }
    }
    return fallbackMatch;
  }

  /// Calculates bulk order portion stock reserved for a specific [bulkOrderId] from a menu item data map.
  static double getBulkOrderStockFromData(Map<String, dynamic> data, String branchId, String bulkOrderId) {
    if (branchId.isEmpty || bulkOrderId.trim().isEmpty) return 0.0;
    final stocksMap = data['branchPortionStocks'] as Map<String, dynamic>?;
    if (stocksMap == null || stocksMap[branchId] == null) return 0.0;

    final branchPools = stocksMap[branchId];
    if (branchPools is Map) {
      final bulkOrdersMap = branchPools[purposeBulkOrder];
      if (bulkOrdersMap is Map) {
        // Direct match first
        final directQty = (bulkOrdersMap[bulkOrderId.trim()] as num?)?.toDouble();
        if (directQty != null && directQty > 0) return directQty;

        // Resilient resolution (prefix/suffix/case)
        final resolvedKey = findBulkOrderStockKey(data, branchId, bulkOrderId);
        if (resolvedKey != null && bulkOrdersMap[resolvedKey] != null) {
          final qty = (bulkOrdersMap[resolvedKey] as num?)?.toDouble() ?? 0.0;
          return qty > 0 ? qty : 0.0;
        }
      } else if (bulkOrdersMap is num) {
        return bulkOrdersMap.toDouble();
      }
    }
    return 0.0;
  }

  // ── WRITE TRANSACTION HELPERS ─────────────────────────────────────────────

  /// Updates transaction to deduct from source branch and set in-transit dish portion stock on dispatch.
  static void dispatchPortions(
    Transaction txn, {
    required String menuItemId,
    required String sourceBranchId,
    required String destBranchId,
    required double quantity,
    required String purpose,
    String? linkedBulkOrderId,
  }) {
    final docRef = _menuItemsCol.doc(menuItemId);
    final effectivePurpose = (purpose.isEmpty ? purposePosOrOnline : purpose);

    if (effectivePurpose == purposeBulkOrder) {
      if (linkedBulkOrderId != null && linkedBulkOrderId.isNotEmpty) {
        txn.update(docRef, {
          'branchPortionStocks.$sourceBranchId.$effectivePurpose.$linkedBulkOrderId': FieldValue.increment(-quantity),
          'branchPortionInTransit.$destBranchId.$effectivePurpose.$linkedBulkOrderId': FieldValue.increment(quantity),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        // Fallback: prevent writing flat numeric value to a map field which corrupts Firestore
        txn.update(docRef, {
          'branchPortionStocks.$sourceBranchId.$purposePosOrOnline': FieldValue.increment(-quantity),
          'branchPortionInTransit.$destBranchId.$purposePosOrOnline': FieldValue.increment(quantity),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    } else {
      txn.update(docRef, {
        'branchPortionStocks.$sourceBranchId.$effectivePurpose': FieldValue.increment(-quantity),
        'branchPortionInTransit.$destBranchId.$effectivePurpose': FieldValue.increment(quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
  }

  /// Updates transaction to rollback dispatched portions back to the source branch when a transfer is cancelled.
  static void rollbackDispatchedPortions(
    Transaction txn, {
    required String menuItemId,
    required String sourceBranchId,
    required String destBranchId,
    required double quantity,
    required String purpose,
    String? linkedBulkOrderId,
  }) {
    final docRef = _menuItemsCol.doc(menuItemId);
    final effectivePurpose = (purpose.isEmpty ? purposePosOrOnline : purpose);

    if (effectivePurpose == purposeBulkOrder) {
      if (linkedBulkOrderId != null && linkedBulkOrderId.isNotEmpty) {
        txn.update(docRef, {
          'branchPortionStocks.$sourceBranchId.$effectivePurpose.$linkedBulkOrderId': FieldValue.increment(quantity),
          'branchPortionInTransit.$destBranchId.$effectivePurpose.$linkedBulkOrderId': FieldValue.increment(-quantity),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        // Fallback: prevent writing flat numeric value to a map field which corrupts Firestore
        txn.update(docRef, {
          'branchPortionStocks.$sourceBranchId.$purposePosOrOnline': FieldValue.increment(quantity),
          'branchPortionInTransit.$destBranchId.$purposePosOrOnline': FieldValue.increment(-quantity),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    } else {
      txn.update(docRef, {
        'branchPortionStocks.$sourceBranchId.$effectivePurpose': FieldValue.increment(quantity),
        'branchPortionInTransit.$destBranchId.$effectivePurpose': FieldValue.increment(-quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
  }

  /// Updates transaction to receive dish portions into destination portion stock.
  /// If [inTransitQuantityToClear] is provided, clears that amount from in-transit stock,
  /// allowing proper accounting when items are damaged/short in transit (e.g. dispatched 10, received 8).
  static void receivePortions(
    Transaction txn, {
    required String menuItemId,
    required String destBranchId,
    required double quantity,
    required String purpose,
    String? linkedBulkOrderId,
    DateTime? expiresAt,
    required bool ensureBranchLinked,
    double? inTransitQuantityToClear,
  }) {
    final docRef = _menuItemsCol.doc(menuItemId);
    final effectivePurpose = (purpose.isEmpty ? purposePosOrOnline : purpose);
    final clearQty = inTransitQuantityToClear ?? quantity;

    final updates = <String, dynamic>{
      'updatedAt': FieldValue.serverTimestamp(),
    };

    if (ensureBranchLinked) {
      updates['branchIds'] = FieldValue.arrayUnion([destBranchId]);
    }

    if (expiresAt != null) {
      updates['branchPortionExpiry.$destBranchId'] = Timestamp.fromDate(expiresAt);
    }

    if (effectivePurpose == purposeBulkOrder) {
      if (linkedBulkOrderId != null && linkedBulkOrderId.isNotEmpty) {
        if (quantity > 0) {
          updates['branchPortionStocks.$destBranchId.$effectivePurpose.$linkedBulkOrderId'] = FieldValue.increment(quantity);
        }
        if (clearQty > 0) {
          updates['branchPortionInTransit.$destBranchId.$effectivePurpose.$linkedBulkOrderId'] = FieldValue.increment(-clearQty);
        }
      } else {
        // Fallback: prevent writing flat numeric value to a map field which corrupts Firestore
        if (quantity > 0) {
          updates['branchPortionStocks.$destBranchId.$purposePosOrOnline'] = FieldValue.increment(quantity);
        }
        if (clearQty > 0) {
          updates['branchPortionInTransit.$destBranchId.$purposePosOrOnline'] = FieldValue.increment(-clearQty);
        }
      }
    } else {
      if (quantity > 0) {
        updates['branchPortionStocks.$destBranchId.$effectivePurpose'] = FieldValue.increment(quantity);
      }
      if (clearQty > 0) {
        updates['branchPortionInTransit.$destBranchId.$effectivePurpose'] = FieldValue.increment(-clearQty);
      }
    }

    txn.update(docRef, updates);
  }

  /// Updates transaction to decrement portion stock upon POS/Online sale.
  static void decrementOnSale(
    Transaction txn, {
    required String menuItemId,
    required String branchId,
    required double quantity,
    String purpose = purposePosOrOnline,
    String? linkedBulkOrderId,
    String? resolvedKey,
  }) {
    final docRef = _menuItemsCol.doc(menuItemId);
    final effectiveKey = (resolvedKey != null && resolvedKey.isNotEmpty)
        ? resolvedKey
        : linkedBulkOrderId;
    if (purpose == purposeBulkOrder && effectiveKey != null && effectiveKey.isNotEmpty) {
      txn.update(docRef, {
        'branchPortionStocks.$branchId.$purpose.$effectiveKey': FieldValue.increment(-quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } else {
      txn.update(docRef, {
        'branchPortionStocks.$branchId.$purpose': FieldValue.increment(-quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
  }

  /// Reassigns bulk order dish portions from one bulk order ID to another at a branch.
  static Future<void> reassignBulkOrderPortions({
    required String menuItemId,
    required String branchId,
    String? fromOrderId,
    String? fromBulkOrderId,
    String? toOrderId,
    String? toBulkOrderId,
    double? quantity,
  }) async {
    final cleanItemId = menuItemId.trim();
    final cleanBranchId = branchId.trim();
    final cleanFromId = (fromOrderId ?? fromBulkOrderId ?? '').trim();
    final cleanToId = (toOrderId ?? toBulkOrderId ?? '').trim();

    if (cleanItemId.isEmpty || cleanBranchId.isEmpty || cleanFromId.isEmpty || cleanToId.isEmpty) {
      throw ArgumentError('All IDs must be non-empty.');
    }
    if (cleanFromId == cleanToId) return;

    final docRef = _menuItemsCol.doc(cleanItemId);
    await _db.runTransaction((txn) async {
      final snap = await txn.get(docRef);
      if (!snap.exists) throw StateError('Menu item does not exist.');
      final data = snap.data() ?? {};
      final currentStock = getBulkOrderStockFromData(data, cleanBranchId, cleanFromId);
      if (currentStock <= 0) {
        throw StateError('No portions found for bulk order $cleanFromId on this item.');
      }

      final moveQty = (quantity != null && quantity > 0)
          ? quantity.clamp(0.0, currentStock).toDouble()
          : currentStock;

      final resolvedFromKey = findBulkOrderStockKey(data, cleanBranchId, cleanFromId) ?? cleanFromId;

      txn.update(docRef, {
        'branchPortionStocks.$cleanBranchId.$purposeBulkOrder.$resolvedFromKey': FieldValue.increment(-moveQty),
        'branchPortionStocks.$cleanBranchId.$purposeBulkOrder.$cleanToId': FieldValue.increment(moveQty),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  /// Releases bulk order dish portions to the pos_sale general pool.
  static Future<void> releaseBulkOrderPortionsToPos({
    required String menuItemId,
    required String branchId,
    required String bulkOrderId,
    double? quantity,
  }) async {
    final cleanItemId = menuItemId.trim();
    final cleanBranchId = branchId.trim();
    final cleanOrderId = bulkOrderId.trim();

    if (cleanItemId.isEmpty || cleanBranchId.isEmpty || cleanOrderId.isEmpty) return;

    final docRef = _menuItemsCol.doc(cleanItemId);
    await _db.runTransaction((txn) async {
      final snap = await txn.get(docRef);
      if (!snap.exists) return;
      final data = snap.data() ?? {};
      final currentStock = getBulkOrderStockFromData(data, cleanBranchId, cleanOrderId);
      if (currentStock <= 0) return;

      final moveQty = (quantity != null && quantity > 0)
          ? quantity.clamp(0.0, currentStock).toDouble()
          : currentStock;

      final resolvedKey = findBulkOrderStockKey(data, cleanBranchId, cleanOrderId) ?? cleanOrderId;

      txn.update(docRef, {
        'branchPortionStocks.$cleanBranchId.$purposeBulkOrder.$resolvedKey': FieldValue.increment(-moveQty),
        'branchPortionStocks.$cleanBranchId.$purposePosOrOnline': FieldValue.increment(moveQty),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  /// Updates transaction to restore dish portions back to portion stock upon order cancellation/restoration.
  static void restorePortions(
    Transaction txn, {
    required String menuItemId,
    required String branchId,
    required double quantity,
    String purpose = purposePosOrOnline,
    String? linkedBulkOrderId,
  }) {
    final docRef = _menuItemsCol.doc(menuItemId);
    if (purpose == purposeBulkOrder && linkedBulkOrderId != null && linkedBulkOrderId.isNotEmpty) {
      txn.update(docRef, {
        'branchPortionStocks.$branchId.$purpose.$linkedBulkOrderId': FieldValue.increment(quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } else {
      txn.update(docRef, {
        'branchPortionStocks.$branchId.$purpose': FieldValue.increment(quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
  }

  /// Releases bulk-order portions back to pos_sale pool when a bulk order is cancelled.
  /// If [preloadedSnap] is provided, uses it instead of calling `txn.get()`,
  /// ensuring compliance with Firestore transaction ordering rules (reads before writes).
  static Future<void> releaseBulkOrderPortions(
    Transaction txn, {
    required String menuItemId,
    required String branchId,
    required String bulkOrderId,
    DocumentSnapshot<Map<String, dynamic>>? preloadedSnap,
  }) async {
    if (menuItemId.isEmpty || branchId.isEmpty || bulkOrderId.isEmpty) return;

    final docRef = _menuItemsCol.doc(menuItemId);
    final snap = preloadedSnap ?? await txn.get(docRef);
    if (!snap.exists) return;

    final data = snap.data() ?? {};
    final stocksMap = data['branchPortionStocks'] as Map<String, dynamic>?;
    if (stocksMap == null || stocksMap[branchId] == null) return;

    final branchPools = stocksMap[branchId];
    if (branchPools is Map) {
      final bulkOrdersMap = branchPools[purposeBulkOrder];
      if (bulkOrdersMap is Map) {
        final qty = (bulkOrdersMap[bulkOrderId] as num?)?.toDouble() ?? 0.0;
        if (qty > 0) {
          txn.update(docRef, {
            'branchPortionStocks.$branchId.$purposeBulkOrder.$bulkOrderId': FieldValue.delete(),
            'branchPortionStocks.$branchId.$purposePosOrOnline': FieldValue.increment(qty),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }
    }
  }

  /// Atomically consumes/deletes bulk-order reserved dish portions upon fulfillment.
  /// Does NOT return them to pos_sale.
  static void consumeBulkOrderPortions(
    Transaction txn, {
    required String menuItemId,
    required String branchId,
    required String bulkOrderId,
    String? resolvedKey,
  }) {
    final docRef = _menuItemsCol.doc(menuItemId);
    final effectiveKey = (resolvedKey != null && resolvedKey.isNotEmpty)
        ? resolvedKey
        : bulkOrderId;
    txn.update(docRef, {
      'branchPortionStocks.$branchId.$purposeBulkOrder.$effectiveKey':
          FieldValue.delete(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Releases all orphan or active bulk-order portions back to pos_sale pool
  /// across all menu items for a branch.
  /// If [activeBulkOrderIds] is provided, only portions for orders NOT in this set are released.
  /// If [fulfilledBulkOrderIds] is provided, portions for fulfilled orders are deleted WITHOUT
  /// restoring them to pos_sale (since they were consumed by the guests).
  /// If [activeBulkOrderIds] is null, ALL bulk order portions are released (force reset).
  static Future<int> releaseBulkOrderPortionsForBranch({
    required String branchId,
    Set<String>? activeBulkOrderIds,
    Set<String>? fulfilledBulkOrderIds,
  }) async {
    if (branchId.isEmpty) return 0;
    final snap = await _menuItemsCol
        .where('branchIds', arrayContains: branchId)
        .get();

    int cleanedDishes = 0;
    final chunks = <List<DocumentSnapshot<Map<String, dynamic>>>>[];
    const chunkSize = 400;
    for (var i = 0; i < snap.docs.length; i += chunkSize) {
      chunks.add(snap.docs.sublist(
        i,
        i + chunkSize > snap.docs.length ? snap.docs.length : i + chunkSize,
      ));
    }

    for (final chunk in chunks) {
      final batch = FirebaseFirestore.instance.batch();
      int batchCount = 0;
      for (final doc in chunk) {
        final data = doc.data();
        if (data == null) continue;
        final stocksMap = data['branchPortionStocks'] as Map<String, dynamic>?;
        if (stocksMap == null || stocksMap[branchId] == null) continue;

        final branchPools = stocksMap[branchId];
        if (branchPools is! Map) continue;
        final bulkOrdersMap = branchPools[purposeBulkOrder];
        if (bulkOrdersMap is! Map || bulkOrdersMap.isEmpty) continue;

        double totalPortionsToReturn = 0.0;
        final updates = <String, dynamic>{};

        for (final entry in bulkOrdersMap.entries) {
          final orderId = entry.key.toString();
          final qty = (entry.value as num?)?.toDouble() ?? 0.0;
          final isFulfilled = fulfilledBulkOrderIds != null &&
              (fulfilledBulkOrderIds.contains(orderId) ||
                  fulfilledBulkOrderIds.contains(orderId.replaceFirst('bulk_', '')));
          final isActive = activeBulkOrderIds != null &&
              (activeBulkOrderIds.contains(orderId) ||
                  activeBulkOrderIds.contains(orderId.replaceFirst('bulk_', '')));

          if (isFulfilled) {
            // The bulk order was fulfilled: dishes were consumed and delivered to guests.
            // Clean up the bulk_order pool reservation WITHOUT returning portions to pos_sale.
            updates['branchPortionStocks.$branchId.$purposeBulkOrder.$orderId'] =
                FieldValue.delete();
          } else if ((activeBulkOrderIds != null && !isActive) ||
              (activeBulkOrderIds == null && fulfilledBulkOrderIds == null)) {
            // Cancelled/orphaned (when activeBulkOrderIds is provided) or full force reset
            // (when both filters are null): return unconsumed portions to pos_sale.
            if (qty > 0) {
              totalPortionsToReturn += qty;
            }
            updates['branchPortionStocks.$branchId.$purposeBulkOrder.$orderId'] =
                FieldValue.delete();
          }
        }

        if (updates.isNotEmpty) {
          if (totalPortionsToReturn > 0) {
            updates['branchPortionStocks.$branchId.$purposePosOrOnline'] =
                FieldValue.increment(totalPortionsToReturn);
          }
          updates['updatedAt'] = FieldValue.serverTimestamp();
          batch.update(doc.reference, updates);
          batchCount++;
          cleanedDishes++;
        }
      }
      if (batchCount > 0) {
        await batch.commit();
      }
    }

    return cleanedDishes;
  }
}
