import 'dart:async';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
import '../../Models/IngredientModel.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../utils/perishable_batch_utils.dart';
import '../inventory/offline_inventory_queue.dart';
import '../inventory/inventory_branch_query_helper.dart';
import '../inventory/inventory_feature_guard.dart';


class IngredientService {
  final _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection(AppConstants.collectionIngredients);

  String _clean(String? value) => (value ?? '').trim();

  String _firstNonEmpty(Iterable<String?> values, {String fallback = ''}) {
    for (final value in values) {
      final clean = _clean(value);
      if (clean.isNotEmpty) return clean;
    }
    return fallback;
  }

  double _safeStockDouble(dynamic value, {bool allowNegative = false}) {
    final parsed = value is num ? value.toDouble() : double.tryParse('$value');
    if (parsed == null || parsed.isNaN || parsed.isInfinite) return 0.0;
    if (!allowNegative && parsed < 0) return 0.0;
    return parsed;
  }

  Map<String, dynamic> _actorFields({
    String? recordedBy,
    String? recordedByName,
    String? recordedByEmail,
    String? recordedByUid,
  }) {
    final actor = _firstNonEmpty(
      [recordedBy, recordedByEmail, recordedByUid, recordedByName],
      fallback: 'system',
    );
    return {
      'recordedBy': actor,
      if (_clean(recordedByName).isNotEmpty)
        'recordedByName': _clean(recordedByName),
      if (_clean(recordedByEmail).isNotEmpty)
        'recordedByEmail': _clean(recordedByEmail),
      if (_clean(recordedByUid).isNotEmpty)
        'recordedByUid': _clean(recordedByUid),
    };
  }

  void _writeStockMovement(
    WriteBatch batch, {
    required String ingredientId,
    required String ingredientName,
    required String branchId,
    required double quantity,
    required double balanceBefore,
    required double balanceAfter,
    required String movementType,
    required String sourceType,
    required String reason,
    required String unit,
    required double unitCost,
    required Map<String, dynamic> actorFields,
    String? referenceId,
  }) {
    if (!quantity.isFinite || quantity.abs() < 0.000001) return;
    final movementRef =
        _db.collection(AppConstants.collectionStockMovements).doc();
    batch.set(movementRef, {
      'branchIds': [branchId],
      'ingredientId': ingredientId,
      'ingredientName': ingredientName,
      'movementType': movementType,
      'operationId': movementRef.id,
      'sourceType': sourceType,
      'sourceScreen': 'ingredient_form',
      'quantity': quantity,
      'unit': unit,
      'unitCost': unitCost,
      'balanceBefore': balanceBefore,
      'balanceAfter': balanceAfter,
      'referenceId': referenceId ?? ingredientId,
      'reason': reason,
      ...actorFields,
      'createdAt': Timestamp.fromDate(DateTime.now()),
    });
  }

  // ─── STREAMS ──────────────────────────────────────────────────────────────

  /// All active ingredients for a branch, ordered by name.
  Stream<List<IngredientModel>> streamIngredients(List<String> branchIds) {
    final scopedBranchIds =
        InventoryBranchQueryHelper.normalizeBranchIds(branchIds);
    if (scopedBranchIds.isEmpty) return const Stream.empty();

    final q = _col.where('isActive', isEqualTo: true);

    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: q,
      branchIds: scopedBranchIds,
    ).map((docs) {
      final items = docs.map((d) => IngredientModel.fromFirestore(d)).toList();
      items
          .sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return items;
    });
  }

  /// Including inactive (for admin management list).
  Stream<List<IngredientModel>> streamAllIngredients(List<String> branchIds) {
    final scopedBranchIds =
        InventoryBranchQueryHelper.normalizeBranchIds(branchIds);
    if (scopedBranchIds.isEmpty) return const Stream.empty();

    final q = _col;

    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: q,
      branchIds: scopedBranchIds,
    ).map((docs) {
      final items = docs.map((d) => IngredientModel.fromFirestore(d)).toList();
      items
          .sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return items;
    });
  }

  // ─── CRUD ─────────────────────────────────────────────────────────────────

  Future<void> addIngredient(
    IngredientModel ingredient, {
    String? recordedBy,
    String? recordedByName,
    String? recordedByEmail,
    String? recordedByUid,
  }) async {
    await InventoryFeatureGuard.requireRouteKey(
      'add_ingredient',
      action: 'adding an ingredient',
    );
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'ingredient.add',
        branchIds: ingredient.branchIds,
        createdBy: _firstNonEmpty(
          [recordedBy, recordedByEmail, recordedByUid],
          fallback: 'system',
        ),
        description: 'Add ingredient ${ingredient.name}',
        idempotencyKey:
            'ingredient_add_${ingredient.name}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'id': ingredient.id,
          'data': ingredient.toFirestore(),
          'recordedBy': recordedBy,
          'recordedByName': recordedByName,
          'recordedByEmail': recordedByEmail,
          'recordedByUid': recordedByUid,
        },
      );
      return;
    }
    final batch = _db.batch();

    // Fetch all active branches
    final branchesSnap =
        await _db.collection(AppConstants.collectionBranch).get();
    final allBranchIds = branchesSnap.docs.map((d) => d.id).toList();

    // [PHASE A] Duplicate Name Check
    final existing = await _col
        .where('name', isEqualTo: ingredient.name.trim())
        .limit(1)
        .get();
    if (existing.docs.isNotEmpty) {
      throw Exception(
        '"${ingredient.name.trim()}" already exists. '
        'Edit the existing ingredient instead of creating a duplicate.',
      );
    }

    // [PHASE B] Auto-generated Firestore ID
    final docRef = ingredient.id.isNotEmpty ? _col.doc(ingredient.id) : _col.doc();
    final docId = docRef.id;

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

    final actorFields = _actorFields(
      recordedBy: recordedBy,
      recordedByName: recordedByName,
      recordedByEmail: recordedByEmail,
      recordedByUid: recordedByUid,
    );
    for (final entry in initialBranchStocks.entries) {
      final quantity = entry.value;
      if (quantity.abs() < 0.000001) continue;
      _writeStockMovement(
        batch,
        ingredientId: docRef.id,
        ingredientName: ingredient.name,
        branchId: entry.key,
        quantity: quantity,
        balanceBefore: 0.0,
        balanceAfter: quantity,
        movementType: 'ingredient_initial_stock',
        sourceType: 'ingredient_create',
        reason: 'Initial ingredient stock',
        unit: ingredient.unit,
        unitCost: ingredient.costPerUnit,
        actorFields: actorFields,
        referenceId: docRef.id,
      );
    }

    // Bidirectional sync: add this ingredient to each linked supplier
    await _syncSuppliersAdd(batch, docRef.id, ingredient.supplierIds);

    await batch.commit();
  }

  Future<void> updateIngredient(
    IngredientModel updated,
    List<String> previousSupplierIds, {
    String? recordedBy,
    String? recordedByName,
    String? recordedByEmail,
    String? recordedByUid,
  }) async {
    await InventoryFeatureGuard.requireRouteKey(
      'add_ingredient',
      action: 'updating an ingredient',
    );
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'ingredient.update',
        branchIds: updated.branchIds,
        createdBy: _firstNonEmpty(
          [recordedBy, recordedByEmail, recordedByUid],
          fallback: 'system',
        ),
        description: 'Update ingredient ${updated.name}',
        idempotencyKey:
            'ingredient_update_${updated.id}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'id': updated.id,
          'data': updated.toFirestore(),
          'previousSupplierIds': previousSupplierIds,
          'recordedBy': recordedBy,
          'recordedByName': recordedByName,
          'recordedByEmail': recordedByEmail,
          'recordedByUid': recordedByUid,
        },
      );
      return;
    }
    final docRef = _col.doc(updated.id);
    final previousSnap = await docRef.get();
    final normalized = updated.isGlobal
        ? await _withAllBranchSlots(updated)
        : _withBranchSlots(updated, updated.branchIds);
    final batch = _db.batch();

    batch.update(docRef, {
      ...normalized.toFirestore(),
      'updatedAt': Timestamp.fromDate(DateTime.now()),
    });

    if (previousSnap.exists) {
      final previousData = previousSnap.data() ?? const <String, dynamic>{};
      final previousStocks =
          previousData['branchStocks'] as Map<String, dynamic>? ?? {};
      final actorFields = _actorFields(
        recordedBy: recordedBy,
        recordedByName: recordedByName,
        recordedByEmail: recordedByEmail,
        recordedByUid: recordedByUid,
      );
      final branchKeys = <String>{
        ...previousStocks.keys.map((key) => key.toString()),
        ...normalized.branchStocks.keys,
      }..removeWhere((branchId) => branchId.trim().isEmpty);
      for (final branchId in branchKeys) {
        final before = _safeStockDouble(previousStocks[branchId]);
        final after = normalized.branchStocks[branchId] ?? 0.0;
        final delta = after - before;
        if (delta.abs() < 0.000001) continue;
        _writeStockMovement(
          batch,
          ingredientId: normalized.id,
          ingredientName: normalized.name,
          branchId: branchId,
          quantity: delta,
          balanceBefore: before,
          balanceAfter: after,
          movementType: 'manual_adjustment',
          sourceType: 'ingredient_edit_stock',
          reason: 'Ingredient stock edited',
          unit: normalized.unit,
          unitCost: normalized.costPerUnit,
          actorFields: actorFields,
          referenceId: normalized.id,
        );
      }
    }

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

    // Trigger cascading recipe cost recalculation in the background
    // unawaited(RecipeService().recalculateAllCosts(normalized.branchIds));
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
    await InventoryFeatureGuard.requireRouteKey(
      'add_ingredient',
      action: 'deleting an ingredient',
    );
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
    String? recordedByName,
    String? recordedByEmail,
    String? recordedByUid,
    String? referenceId,
    String? reason,
    DateTime? expiryDate,
  }) async {
    await InventoryFeatureGuard.requireRouteKey(
      'stock_management',
      action: 'adjusting ingredient stock',
    );
    final targetBranch = InventoryBranchQueryHelper.requireSingleBranchId(
      branchIds,
      action: 'adjusting ingredient stock',
    );
    final scopedBranchIds = [targetBranch];
    if (!delta.isFinite) {
      throw ArgumentError('Stock adjustment must be a valid number.');
    }
    if (delta == 0) {
      return 0;
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'ingredient.adjust_stock',
        branchIds: scopedBranchIds,
        createdBy: recordedBy,
        description: 'Adjust stock for $ingredientId',
        idempotencyKey:
            'ingredient_adjust_${ingredientId}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'ingredientId': ingredientId,
          'branchIds': scopedBranchIds,
          'delta': delta,
          'movementType': movementType,
          'recordedBy': recordedBy,
          'recordedByName': recordedByName,
          'recordedByEmail': recordedByEmail,
          'recordedByUid': recordedByUid,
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
      final model = IngredientModel.fromMap(ingredientId, ingData);
      final current = model.getStock(targetBranch);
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
      var batchAllocations = <Map<String, dynamic>>[];

      final isPerishable = ingData['isPerishable'] == true;
      if (isPerishable) {
        final existingBatches =
            PerishableBatchUtils.batchesForBranch(ingData, targetBranch);

        if (actualDelta > 0) {
          final receivedAt = TimeUtils.nowQatar();
          final batchMutation = PerishableBatchUtils.addBatch(
            existingBatches,
            quantity: actualDelta,
            branchId: targetBranch,
            unit: (ingData['unit'] ?? '').toString(),
            costPerUnit: _safeDouble(ingData['costPerUnit']),
            receivedAt: receivedAt,
            sourceType: movementType == 'manual_adjustment'
                ? 'manual_stock_in'
                : movementType,
            sourceId: referenceId,
            expiryDate: expiryDate,
            shelfLifeDaysSnapshot: _safeInt(ingData['shelfLifeDays']),
          );
          updates['branchExpiryBatches.$targetBranch'] = batchMutation.batches;
          batchAllocations = batchMutation.allocations;
        } else if (actualDelta < 0) {
          final batchMutation = PerishableBatchUtils.consumeFifo(
            existingBatches,
            quantity: actualDelta.abs(),
            includeExpired: true,
            includeUnknown: true,
          );
          updates['branchExpiryBatches.$targetBranch'] = batchMutation.batches;
          batchAllocations = batchMutation.allocations;
        }
      }

      tx.update(docRef, updates);

      // Write audit movement
      final movDoc =
          _db.collection(AppConstants.collectionStockMovements).doc();
      final ingredientName = snap.data()!['name'] as String? ?? '';
      tx.set(movDoc, {
        'branchIds': scopedBranchIds,
        'ingredientId': ingredientId,
        'ingredientName': ingredientName,
        'movementType': movementType,
        'operationId': movDoc.id,
        'sourceType': referenceId == null ? 'manual_adjustment' : movementType,
        'sourceScreen': 'inventory_stock',
        'quantity': actualDelta,
        'balanceBefore': current,
        'balanceAfter': newStock,
        'referenceId': referenceId,
        'reason': reason,
        if (warning != null) 'warning': warning,
        if (batchAllocations.isNotEmpty) 'batchAllocations': batchAllocations,
        ..._actorFields(
          recordedBy: recordedBy,
          recordedByName: recordedByName,
          recordedByEmail: recordedByEmail,
          recordedByUid: recordedByUid,
        ),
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
    final snap = await _col.where('isGlobal', isEqualTo: true).limit(50).get();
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
      'l': 'L',
      'ltr': 'L',
      'litre': 'L',
      'liter': 'L',
      'litres': 'L',
      'liters': 'L',
      'ml': 'mL',
      'millilitre': 'mL',
      'milliliter': 'mL',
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
      'L': {
        'mL': 1000,
        'gal': 0.264172,
        'quart': 1.05669,
        'pint': 2.11338,
        'cup': 4.16667,
        'tbsp': 67.628,
        'tsp': 202.884
      },
      'mL': {'L': 0.001, 'tsp': 0.202884, 'tbsp': 0.067628, 'cup': 0.00416667},
      'gal': {'L': 3.78541, 'mL': 3785.41, 'quart': 4, 'pint': 8, 'cup': 16},
      'quart': {'L': 0.946353, 'mL': 946.353, 'gal': 0.25, 'pint': 2, 'cup': 4},
      'pint': {
        'L': 0.473176,
        'mL': 473.176,
        'gal': 0.125,
        'quart': 0.5,
        'cup': 2
      },
      'cup': {'mL': 240, 'L': 0.24, 'tbsp': 16, 'tsp': 48},
      'tbsp': {'mL': 14.787, 'L': 0.014787, 'tsp': 3, 'cup': 0.0625},
      'tsp': {'mL': 4.929, 'L': 0.004929, 'tbsp': 0.333333, 'cup': 0.0208333},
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

  static double _safeDouble(dynamic value) {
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

  static int? _safeInt(dynamic value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }
}
