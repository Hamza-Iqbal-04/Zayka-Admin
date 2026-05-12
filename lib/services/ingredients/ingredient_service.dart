import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
import '../../Models/IngredientModel.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../inventory/offline_inventory_queue.dart';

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
      final all =
          snap.docs.map((d) => IngredientModel.fromFirestore(d)).toList();
      return all
          .where((i) => i.branchIds.any((b) => branchIds.contains(b)))
          .toList();
    });
  }

  /// Including inactive (for admin management list).
  Stream<List<IngredientModel>> streamAllIngredients(List<String> branchIds) {
    if (branchIds.isEmpty) return const Stream.empty();

    final q = _col;

    return q.orderBy('name').snapshots().map((snap) {
      final all =
          snap.docs.map((d) => IngredientModel.fromFirestore(d)).toList();
      return all
          .where((i) => i.branchIds.any((b) => branchIds.contains(b)))
          .toList();
    });
  }

  // ─── CRUD ─────────────────────────────────────────────────────────────────

  Future<void> addIngredient(IngredientModel ingredient) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'ingredient.add',
        branchIds: ingredient.branchIds,
        description: 'Add ingredient ${ingredient.name}',
        idempotencyKey:
            'ingredient_add_${ingredient.name}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'id': ingredient.id,
          'data': ingredient.toFirestore(),
        },
      );
      return;
    }
    final batch = _db.batch();

    // Fetch all active branches
    final branchesSnap =
        await _db.collection(AppConstants.collectionBranch).get();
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
      initialBranchStocks[branchId] = ingredient.branchStocks[branchId] ?? 0.0;
      initialBranchReservedStocks[branchId] = 0.0;
      initialBranchInTransitStocks[branchId] = 0.0;
      initialBranchMinThresholds[branchId] =
          ingredient.branchMinThresholds[branchId] ?? 0.0;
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
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'ingredient.update',
        branchIds: updated.branchIds,
        description: 'Update ingredient ${updated.name}',
        idempotencyKey:
            'ingredient_update_${updated.id}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'id': updated.id,
          'data': updated.toFirestore(),
          'previousSupplierIds': previousSupplierIds,
        },
      );
      return;
    }
    final batch = _db.batch();
    final docRef = _col.doc(updated.id);
    final normalized = updated.isGlobal
        ? await _withAllBranchSlots(updated)
        : _withBranchSlots(updated, updated.branchIds);

    batch.update(docRef, {
      ...normalized.toFirestore(),
      'updatedAt': Timestamp.fromDate(DateTime.now()),
    });

    // Bidirectional sync: compute added/removed supplier links
    final added = normalized.supplierIds
        .where((s) => !previousSupplierIds.contains(s))
        .toList();
    final removed = previousSupplierIds
        .where((s) => !normalized.supplierIds.contains(s))
        .toList();

    await _syncSuppliersAdd(batch, normalized.id, added);
    await _syncSuppliersRemove(batch, normalized.id, removed);

    await batch.commit();
  }

  Future<IngredientModel> _withAllBranchSlots(
      IngredientModel ingredient) async {
    final branchesSnap =
        await _db.collection(AppConstants.collectionBranch).get();
    final allBranchIds = branchesSnap.docs.map((d) => d.id).toList();
    return _withBranchSlots(ingredient, allBranchIds);
  }

  IngredientModel _withBranchSlots(
    IngredientModel ingredient,
    Iterable<String> branchIds,
  ) {
    final ids = {
      ...ingredient.branchIds,
      ...branchIds.map((id) => id.trim()).where((id) => id.isNotEmpty),
    }.toList()
      ..sort();
    final stocks = Map<String, double>.from(ingredient.branchStocks);
    final reserved = Map<String, double>.from(ingredient.branchReservedStocks);
    final inTransit =
        Map<String, double>.from(ingredient.branchInTransitStocks);
    final mins = Map<String, double>.from(ingredient.branchMinThresholds);
    final par = Map<String, double>.from(ingredient.branchParLevels);
    for (final branchId in ids) {
      stocks.putIfAbsent(branchId, () => 0.0);
      reserved.putIfAbsent(branchId, () => 0.0);
      inTransit.putIfAbsent(branchId, () => 0.0);
      mins.putIfAbsent(branchId, () => 0.0);
      par.putIfAbsent(branchId, () => 0.0);
    }
    return ingredient.copyWith(
      branchIds: ids,
      branchStocks: stocks,
      branchReservedStocks: reserved,
      branchInTransitStocks: inTransit,
      branchMinThresholds: mins,
      branchParLevels: par,
    );
  }

  /// Soft-delete — sets isActive = false.
  Future<void> deleteIngredient(String id, List<String> supplierIds) async {
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'ingredient.delete',
        description: 'Delete ingredient $id',
        idempotencyKey: 'ingredient_delete_$id',
        payload: {
          'id': id,
          'supplierIds': supplierIds,
        },
      );
      return;
    }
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
      if (sid.trim().isEmpty) continue;
      batch.set(
          suppCol.doc(sid),
          {
            'ingredientIds': FieldValue.arrayUnion([ingredientId]),
          },
          SetOptions(merge: true));
    }
  }

  Future<void> _syncSuppliersRemove(
    WriteBatch batch,
    String ingredientId,
    List<String> supplierIds,
  ) async {
    final suppCol = _db.collection(AppConstants.collectionSuppliers);
    for (final sid in supplierIds) {
      if (sid.trim().isEmpty) continue;
      batch.set(
          suppCol.doc(sid),
          {
            'ingredientIds': FieldValue.arrayRemove([ingredientId]),
          },
          SetOptions(merge: true));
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
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'ingredient.adjust_stock',
        branchIds: branchIds,
        createdBy: recordedBy,
        description: 'Adjust stock for $ingredientId',
        idempotencyKey:
            'ingredient_adjust_${ingredientId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'ingredientId': ingredientId,
          'branchIds': branchIds,
          'delta': delta,
          'movementType': movementType,
          'recordedBy': recordedBy,
          'referenceId': referenceId,
          'reason': reason,
          'expiryDate': expiryDate,
        },
      );
      return delta;
    }
    final docRef = _col.doc(ingredientId);

    double actualDelta = delta;

    await _db.runTransaction<void>((tx) async {
      final snap = await tx.get(docRef);
      if (!snap.exists) throw Exception('Ingredient not found');

      final ingData = snap.data() as Map<String, dynamic>;
      final targetBranch = branchIds.isNotEmpty ? branchIds.first : 'default';
      final branchStocks =
          ingData['branchStocks'] as Map<String, dynamic>? ?? {};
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
        final branchBatchesMap =
            ingData['branchExpiryBatches'] as Map<String, dynamic>? ?? {};
        List<dynamic> targetBatchesRaw =
            branchBatchesMap[targetBranch] as List<dynamic>? ?? [];
        List<Map<String, dynamic>> targetBatches = targetBatchesRaw
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();

        if (actualDelta > 0) {
          // Addition: append a new batch
          targetBatches.add({
            'quantity': actualDelta,
            'expiryDate':
                expiryDate != null ? Timestamp.fromDate(expiryDate) : null,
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

  Future<IngredientModel?> findByBarcode(
      String barcode, List<String> branchIds) async {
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

  /// Normalizes a unit string to its canonical form for conversion lookups.
  static String _normalizeUnit(String unit) {
    final lower = unit.trim().toLowerCase();
    const aliases = <String, String>{
      'kg': 'kg',
      'kgs': 'kg',
      'kilogram': 'kg',
      'kilograms': 'kg',
      'g': 'g',
      'gm': 'g',
      'gms': 'g',
      'gram': 'g',
      'grams': 'g',
      'l': 'l',
      'ltr': 'l',
      'litre': 'l',
      'liter': 'l',
      'litres': 'l',
      'liters': 'l',
      'ml': 'ml',
      'millilitre': 'ml',
      'milliliter': 'ml',
      'pieces': 'pieces',
      'pcs': 'pieces',
      'piece': 'pieces',
      'unit': 'pieces',
      'units': 'pieces',
      'dozen': 'dozen',
      'doz': 'dozen',
      'bunch': 'bunch',
      'lb': 'lb',
      'lbs': 'lb',
      'pound': 'lb',
      'pounds': 'lb',
      'oz': 'oz',
      'ounce': 'oz',
      'ounces': 'oz',
      'gal': 'gal',
      'gallon': 'gal',
      'gallons': 'gal',
      'quart': 'quart',
      'quarts': 'quart',
      'pint': 'pint',
      'pints': 'pint',
      'cup': 'cup',
      'cups': 'cup',
      'tbsp': 'tbsp',
      'tablespoon': 'tbsp',
      'tablespoons': 'tbsp',
      'tsp': 'tsp',
      'teaspoon': 'tsp',
      'teaspoons': 'tsp',
      'pinch': 'pinch',
      'box': 'box',
      'pkt': 'pkt',
      'packet': 'pkt',
    };
    return aliases[lower] ?? lower;
  }

  static String normalizeUnit(String unit) => _normalizeUnit(unit);

  static bool unitsAreEquivalent(String a, String b) =>
      _normalizeUnit(a) == _normalizeUnit(b);

  static bool canConvertUnit(String fromUnit, String toUnit) {
    final from = fromUnit.trim();
    final to = toUnit.trim();
    if (from.isEmpty || to.isEmpty) return true;
    return convertUnit(1, from, to) != null;
  }

  /// Converts [quantity] from [fromUnit] to [toUnit].
  /// Returns null if no conversion is possible (incompatible unit families).
  /// Case-insensitive and alias-aware for industry-grade robustness.
  static double? convertUnit(double quantity, String fromUnit, String toUnit) {
    final from = _normalizeUnit(fromUnit);
    final to = _normalizeUnit(toUnit);
    if (from == to) return quantity;

    // Comprehensive conversion factors: from → to → factor
    const conversions = <String, Map<String, double>>{
      // ── Weight ──────────────────────────────────
      'kg': {'g': 1000, 'lb': 2.20462, 'oz': 35.274},
      'g': {'kg': 0.001, 'lb': 0.00220462, 'oz': 0.035274},
      'lb': {'kg': 0.453592, 'g': 453.592, 'oz': 16},
      'oz': {'kg': 0.0283495, 'g': 28.3495, 'lb': 0.0625},
      // ── Volume ──────────────────────────────────
      'l': {
        'ml': 1000,
        'gal': 0.264172,
        'quart': 1.05669,
        'pint': 2.11338,
        'cup': 4.16667,
        'tbsp': 67.628,
        'tsp': 202.884
      },
      'ml': {'l': 0.001, 'tsp': 0.202884, 'tbsp': 0.067628, 'cup': 0.00416667},
      'gal': {'l': 3.78541, 'ml': 3785.41, 'quart': 4, 'pint': 8, 'cup': 16},
      'quart': {'l': 0.946353, 'ml': 946.353, 'gal': 0.25, 'pint': 2, 'cup': 4},
      'pint': {
        'l': 0.473176,
        'ml': 473.176,
        'gal': 0.125,
        'quart': 0.5,
        'cup': 2
      },
      'cup': {'ml': 240, 'l': 0.24, 'tbsp': 16, 'tsp': 48},
      'tbsp': {'ml': 14.787, 'l': 0.014787, 'tsp': 3, 'cup': 0.0625},
      'tsp': {'ml': 4.929, 'l': 0.004929, 'tbsp': 0.333333, 'cup': 0.0208333},
      // ── Count ───────────────────────────────────
      'dozen': {'pieces': 12},
      'pieces': {'dozen': 0.0833333},
    };

    final factor = conversions[from]?[to];
    return factor != null ? quantity * factor : null;
  }

  // ─── UNIT PROPAGATION ──────────────────────────────────────────────────

  /// When an ingredient's unit changes, update all active recipes that
  /// reference this ingredient so their RecipeIngredientLine.unit stays
  /// in sync. Also converts the quantity so the physical amount stays the same.
  Future<void> propagateUnitChange({
    required String ingredientId,
    required String oldUnit,
    required String newUnit,
  }) async {
    if (oldUnit == newUnit) return;
    final normalized = _normalizeUnit(oldUnit) == _normalizeUnit(newUnit);
    if (normalized) return; // Same canonical unit, no need to propagate

    final recipesSnap = await _db
        .collection(AppConstants.collectionRecipes)
        .where('isActive', isEqualTo: true)
        .get();

    WriteBatch batch = _db.batch();
    int batchCount = 0;

    for (final doc in recipesSnap.docs) {
      final data = doc.data();
      final ingredientsRaw = data['ingredients'] as List<dynamic>? ?? [];
      bool changed = false;

      final updatedIngredients = ingredientsRaw.map((raw) {
        final line = Map<String, dynamic>.from(raw as Map);
        if (line['ingredientId'] == ingredientId) {
          final oldLineUnit = (line['unit'] ?? '').toString();
          // Only update if the line's unit matches the old ingredient unit
          if (_normalizeUnit(oldLineUnit) == _normalizeUnit(oldUnit)) {
            final oldQty = (line['quantity'] as num?)?.toDouble() ?? 0.0;
            // Convert the quantity so physical amount stays the same
            final convertedQty = convertUnit(oldQty, oldUnit, newUnit);
            line['unit'] = newUnit;
            if (convertedQty != null) {
              line['quantity'] = convertedQty;
            }
            changed = true;
          }
        }
        return line;
      }).toList();

      if (changed) {
        batch.update(doc.reference, {
          'ingredients': updatedIngredients,
          'updatedAt': Timestamp.fromDate(DateTime.now()),
        });
        batchCount++;

        if (batchCount >= 450) {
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

  // ─── IDEMPOTENT MIGRATION ────────────────────────────────────────────────

  /// One-time utility to scan all ingredients and ensure every active branch
  /// has a 0.0 slot in all branch maps (stocks, reserved, inTransit, thresholds).
  /// Safe to run multiple times.
  Future<void> repairIngredientBranchSync() async {
    final branchesSnap =
        await _db.collection(AppConstants.collectionBranch).get();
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

        final branchStocks =
            data['branchStocks'] as Map<String, dynamic>? ?? {};
        if (!branchStocks.containsKey(branchId)) {
          updates['branchStocks.$branchId'] = 0.0;
          needsUpdate = true;
        }

        final reserved =
            data['branchReservedStocks'] as Map<String, dynamic>? ?? {};
        if (!reserved.containsKey(branchId)) {
          updates['branchReservedStocks.$branchId'] = 0.0;
          needsUpdate = true;
        }

        final inTransit =
            data['branchInTransitStocks'] as Map<String, dynamic>? ?? {};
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
