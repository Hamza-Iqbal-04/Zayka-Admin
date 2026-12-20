import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';

class OfflineInventoryQueue {
  static const collection = 'offline_inventory_operations';
  static const pending = 'pending';
  static const processing = 'processing';
  static const completed = 'completed';
  static const failed = 'failed';
  static const needsReview = 'needs_review';
  static const skippedFeatureDisabled = 'skipped_feature_disabled';

  static String deterministicDocId(String idempotencyKey) {
    final trimmed = idempotencyKey.trim();
    if (RegExp(r'^[a-zA-Z0-9_-]{1,120}$').hasMatch(trimmed)) {
      return trimmed;
    }
    final digest = sha256.convert(utf8.encode(trimmed)).toString();
    return 'op_${digest.substring(0, 32)}';
  }

  /// Extracts branch scope hints from cached Firestore docs when an offline
  /// action receives only a document ID (e.g. approving stocktakes offline).
  static Future<List<String>> resolveBranchesFromCache({
    required String docCollection,
    required String docId,
  }) async {
    final cleanId = docId.trim();
    if (cleanId.isEmpty) return const <String>[];
    try {
      final snap = await FirebaseFirestore.instance
          .collection(docCollection)
          .doc(cleanId)
          .get(const GetOptions(source: Source.cache));
      if (!snap.exists || snap.data() == null) return const <String>[];
      return extractBranchIdsFromMap(snap.data()!);
    } catch (_) {
      return const <String>[];
    }
  }

  static List<String> extractBranchIdsFromMap(Map<dynamic, dynamic> map) {
    final ids = <String>[];
    void addRaw(dynamic val) {
      if (val is Iterable) {
        for (final item in val) {
          final clean = item?.toString().trim() ?? '';
          if (clean.isNotEmpty) ids.add(clean);
        }
      } else if (val != null) {
        final clean = val.toString().trim();
        if (clean.isNotEmpty) ids.add(clean);
      }
    }

    addRaw(map['branchIds']);
    addRaw(map['branchId']);
    addRaw(map['sourceBranchId']);
    addRaw(map['destinationBranchId']);
    addRaw(map['requestingBranchId']);
    addRaw(map['centralKitchenId']);
    return normalizeBranchIds(ids);
  }

  static Future<List<String>> _resolveBranchesForOperation(
    String type,
    Map<String, dynamic> payload,
  ) async {
    String? col;
    String? id;
    if (type.startsWith('ingredient.')) {
      col = 'ingredients';
      id = (payload['id'] ?? payload['ingredientId'])?.toString();
    } else if (type.startsWith('recipe.')) {
      col = 'recipes';
      id = payload['id']?.toString();
    } else if (type.startsWith('waste.')) {
      col = 'waste_entries';
      id = (payload['wasteEntryId'] ?? payload['id'])?.toString();
    } else if (type.startsWith('inventory.') && type.contains('stocktake')) {
      col = 'stocktakes';
      id = payload['stocktakeId']?.toString();
    } else if (type.startsWith('central_kitchen.')) {
      col = 'stock_transfers';
      id = payload['transferId']?.toString();
    } else if (type.startsWith('production.')) {
      col = 'production_batches';
      id = payload['batchId']?.toString();
    } else if (type.startsWith('purchase_order.') ||
        type.startsWith('purchase_request.')) {
      col = 'purchase_orders';
      id = (payload['poId'] ?? payload['id'])?.toString();
    } else if (type.startsWith('replenishment.')) {
      col = 'branch_orders';
      id = payload['orderId']?.toString();
    } else if (type.startsWith('inventory.') && type.contains('order')) {
      col = 'Orders';
      id = payload['orderId']?.toString();
    }
    if (col == null || id == null || id.trim().isEmpty) {
      return const <String>[];
    }
    return resolveBranchesFromCache(docCollection: col, docId: id);
  }

  static Future<String> queueOperation({
    required String type,
    required Map<String, dynamic> payload,
    Iterable<dynamic> branchIds = const [],
    String? createdBy,
    String? description,
    String? idempotencyKey,
  }) async {
    var normalizedBranches = normalizeBranchIds(branchIds);
    if (normalizedBranches.isEmpty) {
      normalizedBranches = extractBranchIdsFromMap(payload);
    }
    if (normalizedBranches.isEmpty) {
      normalizedBranches = await _resolveBranchesForOperation(type, payload);
    }

    final col = FirebaseFirestore.instance.collection(collection);
    final effectiveKey =
        (idempotencyKey != null && idempotencyKey.trim().isNotEmpty)
            ? idempotencyKey.trim()
            : null;
    final ref = effectiveKey != null
        ? col.doc(deterministicDocId('${type.trim()}_$effectiveKey'))
        : col.doc();
    final opIdempotencyKey = effectiveKey ?? ref.id;
    final now = Timestamp.fromDate(DateTime.now());

    // Idempotent deduplication guard: never recreate/clobber an already queued
    // or completed operation matching the same deterministic key.
    try {
      DocumentSnapshot<Map<String, dynamic>> existing;
      try {
        existing = await ref.get(const GetOptions(source: Source.cache));
      } catch (_) {
        existing = await ref.get();
      }
      if (existing.exists) {
        final status = existing.data()?['status']?.toString() ?? '';
        if (status == pending || status == processing || status == completed) {
          return ref.id;
        }
      }
    } catch (_) {}

    await ref.set({
      'operationId': ref.id,
      'type': type,
      'payload': _sanitize(payload),
      'branchIds': normalizedBranches,
      'status': pending,
      'attempts': 0,
      'description': description ?? type,
      'createdBy': createdBy ?? '',
      'idempotencyKey': opIdempotencyKey,
      'createdAt': now,
      'updatedAt': now,
      'leaseOwner': null,
      'leaseUntil': null,
      'lastError': null,
    });

    return ref.id;
  }

  static List<String> normalizeBranchIds(Iterable<dynamic> ids) {
    return ids
        .map((id) => id.toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  static dynamic _sanitize(dynamic value) {
    if (value == null ||
        value is String ||
        value is num ||
        value is bool ||
        value is Timestamp) {
      return value;
    }
    if (value is DateTime) return Timestamp.fromDate(value);
    if (value is Iterable) return value.map(_sanitize).toList();
    if (value is Map) {
      return value.map(
        (key, child) => MapEntry(key.toString(), _sanitize(child)),
      );
    }
    return value.toString();
  }
}
