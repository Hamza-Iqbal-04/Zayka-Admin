import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
import '../../Models/IngredientModel.dart';

class IngredientService {
  final _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection(AppConstants.collectionIngredients);

  // ─── STREAMS ──────────────────────────────────────────────────────────────

  /// All active ingredients for a branch, ordered by name.
  Stream<List<IngredientModel>> streamIngredients(List<String> branchIds) {
    if (branchIds.isEmpty) return const Stream.empty();

    final q = _col.where('isActive', isEqualTo: true);

    return q.orderBy('name').snapshots().map((snap) {
      final all = snap.docs.map((d) => IngredientModel.fromFirestore(d)).toList();
      return all.where((i) => i.branchIds.any((b) => branchIds.contains(b))).toList();
    });
  }

  /// Including inactive (for admin management list).
  Stream<List<IngredientModel>> streamAllIngredients(List<String> branchIds) {
    if (branchIds.isEmpty) return const Stream.empty();

    final q = _col;

    return q.orderBy('name').snapshots().map((snap) {
      final all = snap.docs.map((d) => IngredientModel.fromFirestore(d)).toList();
      return all.where((i) => i.branchIds.any((b) => branchIds.contains(b))).toList();
    });
  }

  // ─── CRUD ─────────────────────────────────────────────────────────────────

  Future<void> addIngredient(IngredientModel ingredient) async {
    final batch = _db.batch();
    
    // Fetch all active branches
    final branchesSnap = await _db.collection(AppConstants.collectionBranch).get();
    final allBranchIds = branchesSnap.docs.map((d) => d.id).toList();

    // Use name for document ID
    final docId = ingredient.name.trim();
    final docRef = _col.doc(docId);

    final now = DateTime.now();
    
    // Initialize branch maps for all branches
    final initialBranchStocks = <String, double>{};
    final initialBranchReservedStocks = <String, double>{};
    final initialBranchInTransitStocks = <String, double>{};
    final initialBranchMinThresholds = <String, double>{};
    
    for (final branchId in allBranchIds) {
      initialBranchStocks[branchId] = 0.0;
      initialBranchReservedStocks[branchId] = 0.0;
      initialBranchInTransitStocks[branchId] = 0.0;
      initialBranchMinThresholds[branchId] = ingredient.branchMinThresholds[branchId] ?? 0.0;
    }

    final data = ingredient
        .copyWith(
          id: docId,
          branchIds: allBranchIds,
          branchStocks: initialBranchStocks,
          branchReservedStocks: initialBranchReservedStocks,
          branchInTransitStocks: initialBranchInTransitStocks,
          branchMinThresholds: initialBranchMinThresholds,
          createdAt: now,
          updatedAt: now,
        )
        .toFirestore();

    batch.set(docRef, data);

    // Bidirectional sync: add this ingredient to each linked supplier
    await _syncSuppliersAdd(batch, docRef.id, ingredient.supplierIds);

    await batch.commit();
  }

  Future<void> updateIngredient(
    IngredientModel updated,
    List<String> previousSupplierIds,
  ) async {
    final batch = _db.batch();
    final docRef = _col.doc(updated.id);

    batch.update(docRef, {
      ...updated.toFirestore(),
      'updatedAt': Timestamp.fromDate(DateTime.now()),
    });

    // Bidirectional sync: compute added/removed supplier links
    final added = updated.supplierIds
        .where((s) => !previousSupplierIds.contains(s))
        .toList();
    final removed = previousSupplierIds
        .where((s) => !updated.supplierIds.contains(s))
        .toList();

    await _syncSuppliersAdd(batch, updated.id, added);
    await _syncSuppliersRemove(batch, updated.id, removed);

    await batch.commit();
  }

  /// Soft-delete — sets isActive = false.
  Future<void> deleteIngredient(String id, List<String> supplierIds) async {
    final batch = _db.batch();
    batch.update(_col.doc(id), {
      'isActive': false,
      'updatedAt': Timestamp.fromDate(DateTime.now()),
    });
    await _syncSuppliersRemove(batch, id, supplierIds);
    await batch.commit();
  }

  // ─── SUPPLIER BIDIRECTIONAL SYNC ──────────────────────────────────────────

  Future<void> _syncSuppliersAdd(
    WriteBatch batch,
    String ingredientId,
    List<String> supplierIds,
  ) async {
    final suppCol = _db.collection(AppConstants.collectionSuppliers);
    for (final sid in supplierIds) {
      batch.update(suppCol.doc(sid), {
        'ingredientIds': FieldValue.arrayUnion([ingredientId]),
      });
    }
  }

  Future<void> _syncSuppliersRemove(
    WriteBatch batch,
    String ingredientId,
    List<String> supplierIds,
  ) async {
    final suppCol = _db.collection(AppConstants.collectionSuppliers);
    for (final sid in supplierIds) {
      batch.update(suppCol.doc(sid), {
        'ingredientIds': FieldValue.arrayRemove([ingredientId]),
      });
    }
  }

  // ─── STOCK HELPERS ────────────────────────────────────────────────────────

  /// Adjusts stock with 0-floor clamping. Returns actual delta applied.
  Future<double> adjustStock({
    required String ingredientId,
    required List<String> branchIds,
    required double delta,
    required String movementType,
    required String recordedBy,
    String? referenceId,
    String? reason,
    DateTime? expiryDate,
  }) async {
    final docRef = _col.doc(ingredientId);

    double actualDelta = delta;

    await _db.runTransaction<void>((tx) async {
      final snap = await tx.get(docRef);
      if (!snap.exists) throw Exception('Ingredient not found');

      final ingData = snap.data() as Map<String, dynamic>;
      final targetBranch = branchIds.isNotEmpty ? branchIds.first : 'default';
      final branchStocks = ingData['branchStocks'] as Map<String, dynamic>? ?? {};
      final current = (branchStocks[targetBranch] as num?)?.toDouble() ?? 0.0;
      final desired = current + delta;

      // Clamp: never go below 0
      final newStock = max(0.0, desired);
      actualDelta = newStock - current;

      final warning = desired < 0
          ? 'Deduction clamped: requested ${delta.abs()} but only $current available'
          : null;

      final updates = <String, dynamic>{
        'branchStocks.$targetBranch': newStock,
        'updatedAt': Timestamp.fromDate(DateTime.now()),
      };

      final isPerishable = ingData['isPerishable'] == true;
      if (isPerishable) {
        final branchBatchesMap = ingData['branchExpiryBatches'] as Map<String, dynamic>? ?? {};
        List<dynamic> targetBatchesRaw = branchBatchesMap[targetBranch] as List<dynamic>? ?? [];
        List<Map<String, dynamic>> targetBatches = targetBatchesRaw.map((e) => Map<String, dynamic>.from(e as Map)).toList();

        if (actualDelta > 0) {
          // Addition: append a new batch
          targetBatches.add({
            'quantity': actualDelta,
            'expiryDate': expiryDate != null ? Timestamp.fromDate(expiryDate) : null,
            if (referenceId != null) 'poId': referenceId,
          });
        } else if (actualDelta < 0) {
          // Deduction: FIFO
          double remainingToDeduct = actualDelta.abs();
          // Sort by expiry date ascending
          targetBatches.sort((a, b) {
            final dateA = (a['expiryDate'] as Timestamp?)?.toDate();
            final dateB = (b['expiryDate'] as Timestamp?)?.toDate();
            if (dateA == null && dateB == null) return 0;
            if (dateA == null) return 1;
            if (dateB == null) return -1;
            return dateA.compareTo(dateB);
          });

          final newBatches = <Map<String, dynamic>>[];
          for (final batch in targetBatches) {
            if (remainingToDeduct <= 0) {
              newBatches.add(batch);
              continue;
            }
            double batchQty = (batch['quantity'] as num?)?.toDouble() ?? 0.0;
            if (batchQty <= remainingToDeduct) {
              remainingToDeduct -= batchQty;
            } else {
              batch['quantity'] = batchQty - remainingToDeduct;
              remainingToDeduct = 0;
              newBatches.add(batch);
            }
          }
          targetBatches = newBatches;
        }
        updates['branchExpiryBatches.$targetBranch'] = targetBatches;
      }

      tx.update(docRef, updates);

      // Write audit movement
      final movDoc =
          _db.collection(AppConstants.collectionStockMovements).doc();
      final ingredientName = snap.data()!['name'] as String? ?? '';
      tx.set(movDoc, {
        'branchIds': branchIds,
        'ingredientId': ingredientId,
        'ingredientName': ingredientName,
        'movementType': movementType,
        'quantity': actualDelta,
        'balanceBefore': current,
        'balanceAfter': newStock,
        'referenceId': referenceId,
        'reason': reason,
        if (warning != null) 'warning': warning,
        'recordedBy': recordedBy,
        'createdAt': Timestamp.fromDate(DateTime.now()),
      });
    });

    return actualDelta;
  }

  // ─── FETCH ────────────────────────────────────────────────────────────────

  Future<IngredientModel?> getIngredient(String id) async {
    final doc = await _col.doc(id).get();
    if (!doc.exists) return null;
    return IngredientModel.fromFirestore(doc);
  }

  Future<IngredientModel?> findByBarcode(String barcode, List<String> branchIds) async {
    final qs = await _col.where('barcode', isEqualTo: barcode).limit(1).get();
    if (qs.docs.isEmpty) return null;
    
    final ingredient = IngredientModel.fromFirestore(qs.docs.first);
    if (!ingredient.isActive) return null;
    
    if (branchIds.isEmpty) return ingredient;
    final hasAccess = ingredient.branchIds.any((b) => branchIds.contains(b)) ||
                      ingredient.branchStocks.keys.any((b) => branchIds.contains(b));
    return hasAccess ? ingredient : null;
  }

  /// One-time fetch of all unique ingredients in the master catalog.
  Future<List<IngredientModel>> getAllGlobalIngredients() async {
    final snap = await _col.get();
    return snap.docs.map((d) => IngredientModel.fromFirestore(d)).toList();
  }

  /// One-time fetch of multiple ingredients by IDs (for recipe cost calc).
  Future<Map<String, double>> getCostMap(List<String> ingredientIds) async {
    if (ingredientIds.isEmpty) return {};
    final snaps = await Future.wait(
      ingredientIds.map((id) => _col.doc(id).get()),
    );
    final map = <String, double>{};
    for (final snap in snaps) {
      if (snap.exists) {
        map[snap.id] = (snap.data()!['costPerUnit'] as num?)?.toDouble() ?? 0.0;
      }
    }
    return map;
  }

  // ─── UNIT CONVERSION ─────────────────────────────────────────────────────

  /// Converts [quantity] from [fromUnit] to [toUnit].
  /// Returns null if no conversion is possible.
  static double? convertUnit(double quantity, String fromUnit, String toUnit) {
    if (fromUnit == toUnit) return quantity;
    const conversions = <String, Map<String, double>>{
      'kg': {'g': 1000},
      'g': {'kg': 0.001},
      'L': {'mL': 1000},
      'mL': {'L': 0.001},
    };
    final factor = conversions[fromUnit]?[toUnit];
    return factor != null ? quantity * factor : null;
  }

  // ─── IDEMPOTENT MIGRATION ────────────────────────────────────────────────

  /// One-time utility to scan all ingredients and ensure every active branch
  /// has a 0.0 slot in all branch maps (stocks, reserved, inTransit, thresholds).
  /// Safe to run multiple times.
  Future<void> repairIngredientBranchSync() async {
    final branchesSnap = await _db.collection(AppConstants.collectionBranch).get();
    final allBranchIds = branchesSnap.docs.map((d) => d.id).toList();

    final ingredientsSnap = await _col.get();
    
    WriteBatch batch = _db.batch();
    int batchCount = 0;

    for (final doc in ingredientsSnap.docs) {
      final data = doc.data();
      final updates = <String, dynamic>{};
      bool needsUpdate = false;

      final currentBranchIds = List<String>.from(data['branchIds'] ?? []);
      for (final branchId in allBranchIds) {
        if (!currentBranchIds.contains(branchId)) {
          updates['branchIds'] = FieldValue.arrayUnion([branchId]);
          needsUpdate = true;
        }

        final branchStocks = data['branchStocks'] as Map<String, dynamic>? ?? {};
        if (!branchStocks.containsKey(branchId)) {
          updates['branchStocks.$branchId'] = 0.0;
          needsUpdate = true;
        }

        final reserved = data['branchReservedStocks'] as Map<String, dynamic>? ?? {};
        if (!reserved.containsKey(branchId)) {
          updates['branchReservedStocks.$branchId'] = 0.0;
          needsUpdate = true;
        }

        final inTransit = data['branchInTransitStocks'] as Map<String, dynamic>? ?? {};
        if (!inTransit.containsKey(branchId)) {
          updates['branchInTransitStocks.$branchId'] = 0.0;
          needsUpdate = true;
        }
      }

      if (needsUpdate) {
        batch.update(doc.reference, updates);
        batchCount++;

        if (batchCount >= 500) {
          await batch.commit();
          batch = _db.batch();
          batchCount = 0;
        }
      }
    }

    if (batchCount > 0) {
      await batch.commit();
    }
  }
}
