import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../Models/ingredient_batch_model.dart';
import '../../utils/app_logger.dart';

/// HACCP & Food Safety Batch Tracking Service.
/// Manages ingredient lot numbers, expiration tracking, and FEFO inventory consumption.
class BatchTrackingService {
  static final BatchTrackingService instance = BatchTrackingService._internal();
  factory BatchTrackingService() => instance;
  BatchTrackingService._internal();

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  static const String collectionName = 'ingredient_batches';

  CollectionReference<Map<String, dynamic>> get _collection =>
      _firestore.collection(collectionName);

  /// Records a new batch into the system (e.g. from Purchase Order or Stock In).
  Future<String> recordBatch(IngredientBatch batch) async {
    try {
      final docRef = _collection.doc();
      final data = batch.copyWith(id: docRef.id).toMap();
      await docRef.set(data);
      AppLogger.info('Recorded ingredient batch: ${batch.lotNumber} (${docRef.id})');
      return docRef.id;
    } catch (e, st) {
      AppLogger.error('Failed to record ingredient batch', error: e, stackTrace: st);
      rethrow;
    }
  }

  /// Streams active batches for a given branch sorted by FEFO (earliest expiry first).
  Stream<List<IngredientBatch>> streamActiveBatchesForBranch(String branchId) {
    return _collection
        .where('branchIds', arrayContains: branchId)
        .where('status', isEqualTo: 'active')
        .snapshots()
        .map((snap) {
      final list = snap.docs
          .map((doc) => IngredientBatch.fromFirestore(doc))
          .where((b) => !b.isDepleted)
          .toList();

      // FEFO Sort: earliest expiry first, then batches without expiry at the end
      list.sort((a, b) {
        if (a.expiryDate == null && b.expiryDate == null) return 0;
        if (a.expiryDate == null) return 1;
        if (b.expiryDate == null) return -1;
        return a.expiryDate!.compareTo(b.expiryDate!);
      });

      return list;
    });
  }

  /// Fetches all batches for a specific ingredient in a branch.
  Future<List<IngredientBatch>> getBatchesForIngredient(
    String ingredientId, {
    String? branchId,
    bool activeOnly = true,
  }) async {
    try {
      Query<Map<String, dynamic>> query = _collection.where('ingredientId', isEqualTo: ingredientId);
      if (branchId != null && branchId.isNotEmpty) {
        query = query.where('branchIds', arrayContains: branchId);
      }
      if (activeOnly) {
        query = query.where('status', isEqualTo: 'active');
      }

      final snap = await query.get();
      final list = snap.docs
          .map((doc) => IngredientBatch.fromFirestore(doc))
          .where((b) => !activeOnly || !b.isDepleted)
          .toList();

      list.sort((a, b) {
        if (a.expiryDate == null && b.expiryDate == null) return 0;
        if (a.expiryDate == null) return 1;
        if (b.expiryDate == null) return -1;
        return a.expiryDate!.compareTo(b.expiryDate!);
      });

      return list;
    } catch (e, st) {
      AppLogger.error('Failed to get batches for ingredient $ingredientId', error: e, stackTrace: st);
      return const [];
    }
  }

  /// Deducts stock from batches in strict FEFO order.
  /// Returns the allocations made: list of {batchId, lotNumber, deductedQuantity}.
  Future<List<Map<String, dynamic>>> deductFEFO({
    required String ingredientId,
    required String branchId,
    required double quantityToDeduct,
  }) async {
    if (quantityToDeduct <= 0.0001) return const [];

    final allocations = <Map<String, dynamic>>[];
    try {
      await _firestore.runTransaction((tx) async {
        final querySnap = await _collection
            .where('ingredientId', isEqualTo: ingredientId)
            .where('branchIds', arrayContains: branchId)
            .where('status', isEqualTo: 'active')
            .get();

        final batches = querySnap.docs
            .map((d) => IngredientBatch.fromFirestore(d))
            .where((b) => !b.isDepleted && !b.isExpired())
            .toList();

        // FEFO sort
        batches.sort((a, b) {
          if (a.expiryDate == null && b.expiryDate == null) return 0;
          if (a.expiryDate == null) return 1;
          if (b.expiryDate == null) return -1;
          return a.expiryDate!.compareTo(b.expiryDate!);
        });

        var remainingToDeduct = quantityToDeduct;

        for (final batch in batches) {
          if (remainingToDeduct <= 0.0001) break;

          final deductFromBatch = batch.quantityRemaining >= remainingToDeduct
              ? remainingToDeduct
              : batch.quantityRemaining;

          final newRemaining = batch.quantityRemaining - deductFromBatch;
          remainingToDeduct -= deductFromBatch;

          final batchRef = _collection.doc(batch.id);
          tx.update(batchRef, {
            'quantityRemaining': newRemaining,
            'status': newRemaining <= 0.0001 ? 'depleted' : 'active',
            'updatedAt': FieldValue.serverTimestamp(),
          });

          allocations.add({
            'batchId': batch.id,
            'lotNumber': batch.lotNumber,
            'deductedQuantity': deductFromBatch,
            'remainingAfter': newRemaining,
          });
        }
      });

      AppLogger.info('FEFO deduction completed for $ingredientId: $allocations');
      return allocations;
    } catch (e, st) {
      AppLogger.error('Failed FEFO deduction for ingredient $ingredientId', error: e, stackTrace: st);
      rethrow;
    }
  }

  /// Flags a batch as recalled for food safety compliance.
  Future<void> recallBatch({
    required String batchId,
    required String reason,
    required String actor,
  }) async {
    try {
      await _collection.doc(batchId).update({
        'status': 'recalled',
        'recallReason': reason,
        'recalledBy': actor,
        'recalledAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      AppLogger.warning('Batch $batchId recalled by $actor: $reason');
    } catch (e, st) {
      AppLogger.error('Failed to recall batch $batchId', error: e, stackTrace: st);
      rethrow;
    }
  }
}
