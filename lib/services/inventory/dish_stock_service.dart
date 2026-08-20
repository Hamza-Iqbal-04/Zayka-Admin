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

  /// Calculates net sellable portion stock taking into account in-transit stock.
  static double getSellableStockConsideringInTransit(Map<String, dynamic> data, String branchId) {
    final rawSellable = getSellableStockFromData(data, branchId);
    if (rawSellable <= 0) return 0.0;

    final inTransitMap = data['branchPortionInTransit'] as Map<String, dynamic>?;
    if (inTransitMap != null && inTransitMap[branchId] != null) {
      final branchInTransit = inTransitMap[branchId];
      if (branchInTransit is Map) {
        final inTransitQty = (branchInTransit[purposePosOrOnline] as num?)?.toDouble() ?? 0.0;
        final netAvailable = rawSellable - (inTransitQty > 0 ? inTransitQty : 0.0);
        return netAvailable > 0 ? netAvailable : 0.0;
      }
    }
    return rawSellable;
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

  /// Calculates bulk order portion stock reserved for a specific [bulkOrderId] from a menu item data map.
  static double getBulkOrderStockFromData(Map<String, dynamic> data, String branchId, String bulkOrderId) {
    if (branchId.isEmpty || bulkOrderId.isEmpty) return 0.0;
    final stocksMap = data['branchPortionStocks'] as Map<String, dynamic>?;
    if (stocksMap == null || stocksMap[branchId] == null) return 0.0;

    final branchPools = stocksMap[branchId];
    if (branchPools is Map) {
      final bulkOrdersMap = branchPools[purposeBulkOrder];
      if (bulkOrdersMap is Map) {
        final qty = (bulkOrdersMap[bulkOrderId] as num?)?.toDouble() ?? 0.0;
        return qty > 0 ? qty : 0.0;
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

    if (effectivePurpose == purposeBulkOrder && linkedBulkOrderId != null && linkedBulkOrderId.isNotEmpty) {
      txn.update(docRef, {
        'branchPortionStocks.$sourceBranchId.$effectivePurpose.$linkedBulkOrderId': FieldValue.increment(-quantity),
        'branchPortionInTransit.$destBranchId.$effectivePurpose.$linkedBulkOrderId': FieldValue.increment(quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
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

    if (effectivePurpose == purposeBulkOrder && linkedBulkOrderId != null && linkedBulkOrderId.isNotEmpty) {
      txn.update(docRef, {
        'branchPortionStocks.$sourceBranchId.$effectivePurpose.$linkedBulkOrderId': FieldValue.increment(quantity),
        'branchPortionInTransit.$destBranchId.$effectivePurpose.$linkedBulkOrderId': FieldValue.increment(-quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } else {
      txn.update(docRef, {
        'branchPortionStocks.$sourceBranchId.$effectivePurpose': FieldValue.increment(quantity),
        'branchPortionInTransit.$destBranchId.$effectivePurpose': FieldValue.increment(-quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
  }

  /// Updates transaction to receive dish portions into destination portion stock.
  static void receivePortions(
    Transaction txn, {
    required String menuItemId,
    required String destBranchId,
    required double quantity,
    required String purpose,
    String? linkedBulkOrderId,
    DateTime? expiresAt,
    required bool ensureBranchLinked,
  }) {
    final docRef = _menuItemsCol.doc(menuItemId);
    final effectivePurpose = (purpose.isEmpty ? purposePosOrOnline : purpose);

    final updates = <String, dynamic>{
      'updatedAt': FieldValue.serverTimestamp(),
    };

    if (ensureBranchLinked) {
      updates['branchIds'] = FieldValue.arrayUnion([destBranchId]);
    }

    if (expiresAt != null) {
      updates['branchPortionExpiry.$destBranchId'] = Timestamp.fromDate(expiresAt);
    }

    if (effectivePurpose == purposeBulkOrder && linkedBulkOrderId != null && linkedBulkOrderId.isNotEmpty) {
      updates['branchPortionStocks.$destBranchId.$effectivePurpose.$linkedBulkOrderId'] = FieldValue.increment(quantity);
      updates['branchPortionInTransit.$destBranchId.$effectivePurpose.$linkedBulkOrderId'] = FieldValue.increment(-quantity);
    } else {
      updates['branchPortionStocks.$destBranchId.$effectivePurpose'] = FieldValue.increment(quantity);
      updates['branchPortionInTransit.$destBranchId.$effectivePurpose'] = FieldValue.increment(-quantity);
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
  }) {
    final docRef = _menuItemsCol.doc(menuItemId);
    if (purpose == purposeBulkOrder && linkedBulkOrderId != null && linkedBulkOrderId.isNotEmpty) {
      txn.update(docRef, {
        'branchPortionStocks.$branchId.$purpose.$linkedBulkOrderId': FieldValue.increment(-quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } else {
      txn.update(docRef, {
        'branchPortionStocks.$branchId.$purpose': FieldValue.increment(-quantity),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
  }

  /// Releases bulk-order portions back to pos_sale pool when a bulk order is cancelled.
  static Future<void> releaseBulkOrderPortions(
    Transaction txn, {
    required String menuItemId,
    required String branchId,
    required String bulkOrderId,
  }) async {
    if (menuItemId.isEmpty || branchId.isEmpty || bulkOrderId.isEmpty) return;

    final docRef = _menuItemsCol.doc(menuItemId);
    final snap = await txn.get(docRef);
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
}
