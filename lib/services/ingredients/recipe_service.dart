import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../inventory/offline_inventory_queue.dart';
import '../inventory/inventory_branch_query_helper.dart';
import 'ingredient_service.dart';

class RecipeService {
  final _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection(AppConstants.collectionRecipes);

  // ─── STREAMS ──────────────────────────────────────────────────────────────

  Stream<List<RecipeModel>> streamRecipes(
    List<String> branchIds, {
    bool isSuperAdmin = false,
  }) {
    final scopedBranchIds =
        InventoryBranchQueryHelper.normalizeBranchIds(branchIds);
    if (scopedBranchIds.isEmpty && !isSuperAdmin) {
      return const Stream.empty();
    }
    final q = _col.where('isActive', isEqualTo: true);
    if (scopedBranchIds.isEmpty && isSuperAdmin) {
      return q.snapshots().map((snap) {
        final recipes =
            snap.docs.map((d) => RecipeModel.fromFirestore(d)).toList();
        recipes.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        return recipes;
      });
    }
    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: q,
      branchIds: scopedBranchIds,
      isSuperAdmin: isSuperAdmin,
    ).map((docs) {
      final recipes = docs.map((d) => RecipeModel.fromFirestore(d)).toList();
      recipes.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return recipes;
    });
  }

  // ─── COST CALCULATION ────────────────────────────────────────────────────

  /// Calculates total cost from current ingredient prices (from Firestore).
  /// ✅ Unit-aware: converts recipe line unit → ingredient base unit before costing.
  /// e.g. recipe uses 2g but ingredient is priced per kg → converts to 0.002kg first.
  Future<double> calculateCost(List<RecipeIngredientLine> lines) async {
    if (lines.isEmpty) return 0.0;

    final ids = lines
        .map((l) => l.ingredientId.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (ids.isEmpty) return 0.0;

    final Map<String, Map<String, dynamic>> ingredientData = {};
    final snaps = await Future.wait(
      ids.map((id) =>
          _db.collection(AppConstants.collectionIngredients).doc(id).get()),
    );
    for (final snap in snaps) {
      if (snap.exists && snap.data() != null) {
        ingredientData[snap.id] = snap.data()!;
      }
    }

    return _computeCostFromData(lines, ingredientData);
  }

  /// Shared static cost helper using in-memory [IngredientModel]s so UI forms
  /// and services stay perfectly aligned with Firestore/Cloud Functions math.
  /// Returns `totalCost` rounded to 4 decimals plus `unconvertibleCount`.
  static ({double totalCost, int unconvertibleCount}) computeCostBreakdown({
    required List<RecipeIngredientLine> lines,
    required Map<String, IngredientModel> ingredientsById,
  }) {
    double total = 0.0;
    int unconvertibleCount = 0;
    for (final line in lines) {
      final id = line.ingredientId.trim();
      if (id.isEmpty || !line.quantity.isFinite || line.quantity <= 0) continue;
      final ing = ingredientsById[id];
      if (ing == null) continue;

      final lineCost = computeLineCost(line: line, ingredient: ing);
      if (lineCost == null) {
        unconvertibleCount++;
        continue;
      }
      total += lineCost;
    }
    return (
      totalCost: double.parse(total.toStringAsFixed(4)),
      unconvertibleCount: unconvertibleCount,
    );
  }

  /// Computes the yield-adjusted, unit-converted cost for a single recipe line.
  /// Returns `null` if the line unit cannot be converted to the ingredient unit.
  static double? computeLineCost({
    required RecipeIngredientLine line,
    required IngredientModel ingredient,
  }) {
    if (!line.quantity.isFinite || line.quantity <= 0) return 0.0;
    double qty = line.quantity;
    final lineUnit = line.unit.trim();
    final ingUnit = ingredient.unit.trim();
    if (lineUnit.isNotEmpty &&
        ingUnit.isNotEmpty &&
        !IngredientService.unitsAreEquivalent(lineUnit, ingUnit)) {
      final converted = IngredientService.convertUnit(qty, lineUnit, ingUnit);
      if (converted == null) return null;
      qty = converted;
    }
    if (!qty.isFinite || qty <= 0) return 0.0;
    final unitCost = ingredient.safeCostPerUnit;
    final rawYield = line.yieldPercent ?? ingredient.yieldPercent;
    final effectiveYield =
        (rawYield.isFinite && rawYield > 0 && rawYield <= 100)
            ? rawYield / 100.0
            : 1.0;
    return (unitCost * qty) / effectiveYield;
  }

  /// ✅ CORE: Compute cost with full unit-aware conversion and yield override support.
  /// Used by both calculateCost() and recalculateAllCosts() to ensure consistency.
  double _computeCostFromData(
    List<RecipeIngredientLine> lines,
    Map<String, Map<String, dynamic>> ingredientData,
  ) {
    double total = 0.0;
    for (final line in lines) {
      if (line.ingredientId.trim().isEmpty ||
          !line.quantity.isFinite ||
          line.quantity <= 0) {
        continue;
      }
      final data = ingredientData[line.ingredientId];
      if (data == null) continue;

      final rawCost = (data['costPerUnit'] as num?)?.toDouble() ?? 0.0;
      final costPerUnit = (rawCost.isFinite && rawCost > 0) ? rawCost : 0.0;
      final ingUnit = (data['unit'] ?? '').toString().trim();

      double qty = line.quantity;

      // ✅ Unit-aware conversion: recipe line unit → ingredient base unit
      final lineUnit = line.unit.trim();
      if (lineUnit.isNotEmpty &&
          ingUnit.isNotEmpty &&
          !IngredientService.unitsAreEquivalent(lineUnit, ingUnit)) {
        final converted = IngredientService.convertUnit(qty, lineUnit, ingUnit);
        if (converted == null) {
          debugPrint(
            '⚠️ [RecipeCost] Incompatible unit conversion: cannot convert "$lineUnit" to "$ingUnit" '
            'for ingredient "${data['name']}" (ID: ${line.ingredientId}). Line cost bypassed.',
          );
          continue;
        }
        qty = converted;
      }

      if (qty.isFinite && qty > 0) {
        // ✅ Yield-aware cost: line override first, then ingredient yieldPercent
        final rawYield =
            line.yieldPercent ?? (data['yieldPercent'] as num?)?.toDouble() ?? 100.0;
        final effectiveYield =
            (rawYield.isFinite && rawYield > 0 && rawYield <= 100)
                ? rawYield / 100.0
                : 1.0;
        total += (costPerUnit * qty) / effectiveYield;
      }
    }
    return double.parse(total.toStringAsFixed(4));
  }

  Future<List<String>> _collectAllergenTags(
    List<RecipeIngredientLine> lines,
  ) async {
    final allergenTags = <String>{};
    final ingredientIds = lines
        .map((l) => l.ingredientId.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    if (ingredientIds.isEmpty) return [];

    final snaps = await Future.wait(
      ingredientIds.map((id) =>
          _db.collection(AppConstants.collectionIngredients).doc(id).get()),
    );

    for (final snap in snaps) {
      if (snap.exists && snap.data() != null) {
        final tags = List<String>.from(
          snap.data()?['allergenTags'] ?? const [],
        );
        allergenTags.addAll(tags);
      }
    }
    return allergenTags.toList();
  }

  Future<void> _assertMenuItemNotAlreadyLinked(
    String menuItemId, {
    String? excludeRecipeId,
  }) async {
    if (menuItemId.trim().isEmpty) return;
    final existing = await _col
        .where('linkedMenuItemId', isEqualTo: menuItemId)
        .where('isActive', isEqualTo: true)
        .limit(2)
        .get();
    final docs = existing.docs.where((d) => d.id != excludeRecipeId).toList();
    if (docs.isNotEmpty) {
      final existingName = docs.first.data()['name'] ?? 'Another recipe';
      throw Exception(
        '"$existingName" is already linked to this menu item. Unlink it first before saving.',
      );
    }
  }

  // ─── CRUD ─────────────────────────────────────────────────────────────────

  /// Optional: when false, skips writing `menu_items/{linkedMenuItemId}` (caller handles it).
  Future<void> addRecipe(RecipeModel recipe, {bool syncMenuItem = true}) async {
    if (recipe.linkedMenuItemId?.isNotEmpty == true) {
      await _assertMenuItemNotAlreadyLinked(recipe.linkedMenuItemId!);
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'recipe.add',
        branchIds: recipe.branchIds,
        description: 'Add recipe ${recipe.name}',
        idempotencyKey:
            'recipe_add_${recipe.name}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'id': recipe.id,
          'data': recipe.toFirestore(),
        },
      );
      return;
    }
    final cost = await calculateCost(recipe.ingredients);
    final inferredAllergens = await _collectAllergenTags(recipe.ingredients);
    final combinedAllergens = {
      ...recipe.allergenTags,
      ...inferredAllergens,
    }.toList();
    final now = DateTime.now();
    final docRef = recipe.id.isNotEmpty ? _col.doc(recipe.id) : _col.doc();

    final saved = recipe.copyWith(
      id: docRef.id,
      totalCost: cost,
      costCalculatedAt: now,
      createdAt: now,
      updatedAt: now,
      allergenTags: combinedAllergens,
    );

    // Atomic batch write for recipe and linked menu item
    final batch = _db.batch();
    batch.set(docRef, saved.toFirestore());

    if (syncMenuItem && saved.linkedMenuItemId?.isNotEmpty == true) {
      batch.set(
        _db.collection(AppConstants.collectionMenuItems).doc(saved.linkedMenuItemId!),
        {
          'recipeId': docRef.id,
          'dishCost': cost,
          'updatedAt': Timestamp.fromDate(now),
        },
        SetOptions(merge: true),
      );
    }
    await batch.commit();
  }

  Future<void> updateRecipe(
    RecipeModel recipe, {
    String? previousLinkedMenuItemId,
  }) async {
    if (recipe.linkedMenuItemId?.isNotEmpty == true) {
      await _assertMenuItemNotAlreadyLinked(
        recipe.linkedMenuItemId!,
        excludeRecipeId: recipe.id,
      );
    }
    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'recipe.update',
        branchIds: recipe.branchIds,
        description: 'Update recipe ${recipe.name}',
        idempotencyKey:
            'recipe_update_${recipe.id}_${DateTime.now().millisecondsSinceEpoch}',
        payload: {
          'id': recipe.id,
          'data': recipe.toFirestore(),
          'previousLinkedMenuItemId': previousLinkedMenuItemId,
        },
      );
      return;
    }
    final cost = await calculateCost(recipe.ingredients);
    final inferredAllergens = await _collectAllergenTags(recipe.ingredients);
    final combinedAllergens = {
      ...recipe.allergenTags,
      ...inferredAllergens,
    }.toList();
    final now = DateTime.now();

    final saved = recipe.copyWith(
      totalCost: cost,
      costCalculatedAt: now,
      updatedAt: now,
      allergenTags: combinedAllergens,
    );

    // Atomic batch write
    final batch = _db.batch();
    final nowTimestamp = Timestamp.fromDate(now);

    batch.update(_col.doc(recipe.id), {
      ...saved.toFirestore(),
      'updatedAt': nowTimestamp,
    });

    // Unlink old menu item if the linked item changed
    if (previousLinkedMenuItemId != null &&
        previousLinkedMenuItemId.isNotEmpty &&
        previousLinkedMenuItemId != recipe.linkedMenuItemId) {
      batch.update(
        _db.collection(AppConstants.collectionMenuItems).doc(previousLinkedMenuItemId),
        {
          'recipeId': FieldValue.delete(),
          'dishCost': 0.0,
          'updatedAt': nowTimestamp,
        },
      );
    }

    // Write dishCost to the linked menu item atomically
    if (recipe.linkedMenuItemId?.isNotEmpty == true) {
      batch.set(
        _db.collection(AppConstants.collectionMenuItems).doc(recipe.linkedMenuItemId!),
        {
          'recipeId': recipe.id,
          'dishCost': cost,
          'updatedAt': nowTimestamp,
        },
        SetOptions(merge: true),
      );
    }
    await batch.commit();
  }

  Future<void> deleteRecipe(String id) async {
    // Read recipe doc first to obtain linkedMenuItemId
    final docSnap = await _col.doc(id).get();
    final linkedMenuItemId =
        (docSnap.data()?['linkedMenuItemId'] ?? '').toString().trim();

    if (!await ConnectionUtils.hasInternetConnection()) {
      await OfflineInventoryQueue.queueOperation(
        type: 'recipe.delete',
        description: 'Delete recipe $id',
        idempotencyKey: 'recipe_delete_$id',
        payload: {'id': id},
      );
      return;
    }

    final batch = _db.batch();
    final now = Timestamp.fromDate(DateTime.now());

    batch.update(_col.doc(id), {
      'isActive': false,
      'updatedAt': now,
    });

    // Unlink recipe from menu item and zero out dishCost atomically
    if (linkedMenuItemId.isNotEmpty) {
      batch.update(
        _db.collection(AppConstants.collectionMenuItems).doc(linkedMenuItemId),
        {
          'recipeId': FieldValue.delete(),
          'dishCost': 0.0,
          'updatedAt': now,
        },
      );
    }

    await batch.commit();
  }

  // ─── RECALCULATE COSTS ───────────────────────────────────────────────────

  /// Recalculates totalCost for all recipes affected by an ingredient or list of branches.
  /// If [targetIngredientId] is specified, finds all active recipes across ALL branches
  /// containing that ingredient.
  /// If [branchIds] is empty and [targetIngredientId] is null, recalculates across all active recipes network-wide.
  Future<int> recalculateCosts({
    String? targetIngredientId,
    List<String> branchIds = const [],
  }) async {
    Query<Map<String, dynamic>> baseQuery =
        _col.where('isActive', isEqualTo: true);
    List<RecipeModel> recipes;

    if (targetIngredientId != null && targetIngredientId.isNotEmpty) {
      // 1. Query only active recipes containing this ingredient (indexed array-contains)
      final snap = await baseQuery
          .where('ingredientIds', arrayContains: targetIngredientId)
          .get();
      recipes = snap.docs.map((d) => RecipeModel.fromFirestore(d)).toList();
    } else if (branchIds.isEmpty) {
      // 2. Network-wide recalculation (SuperAdmin or Global)
      final snap = await baseQuery.get();
      recipes = snap.docs.map((d) => RecipeModel.fromFirestore(d)).toList();
    } else {
      // 3. Scoped branch recalculation
      final docs = await InventoryBranchQueryHelper.getBranchDocs(
        baseQuery: baseQuery,
        branchIds: branchIds,
      );
      recipes = docs.map((d) => RecipeModel.fromFirestore(d)).toList();
    }

    if (recipes.isEmpty) return 0;

    // Collect all unique ingredient IDs across matched recipes
    final allIngredientIds = recipes
        .expand((r) => r.ingredients.map((l) => l.ingredientId.trim()))
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    // Fetch all ingredient documents in chunks
    final Map<String, Map<String, dynamic>> ingredientData = {};
    const chunkSize = 30;
    for (int i = 0; i < allIngredientIds.length; i += chunkSize) {
      final chunk = allIngredientIds.sublist(
        i,
        i + chunkSize > allIngredientIds.length
            ? allIngredientIds.length
            : i + chunkSize,
      );
      final snaps = await Future.wait(
        chunk.map((id) =>
            _db.collection(AppConstants.collectionIngredients).doc(id).get()),
      );
      for (final s in snaps) {
        if (s.exists && s.data() != null) ingredientData[s.id] = s.data()!;
      }
    }

    // Pre-check linked menu_items existence so deleted items aren't resurrected as stub docs.
    final menuItemsCol = _db.collection(AppConstants.collectionMenuItems);
    final linkedMenuIds = recipes
        .map((r) => (r.linkedMenuItemId ?? '').trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final existingMenuItemIds = <String>{};
    for (int i = 0; i < linkedMenuIds.length; i += chunkSize) {
      final chunk = linkedMenuIds.sublist(
        i,
        i + chunkSize > linkedMenuIds.length
            ? linkedMenuIds.length
            : i + chunkSize,
      );
      final snaps =
          await Future.wait(chunk.map((id) => menuItemsCol.doc(id).get()));
      for (final s in snaps) {
        if (s.exists) existingMenuItemIds.add(s.id);
      }
    }

    // Atomic batch execution with 490 op guard
    const maxOpsPerBatch = 490;
    WriteBatch batch = _db.batch();
    int batchOpCount = 0;
    int updatedCount = 0;
    final now = Timestamp.fromDate(DateTime.now());

    for (final recipe in recipes) {
      final newCost = _computeCostFromData(recipe.ingredients, ingredientData);

      batch.update(_col.doc(recipe.id), {
        'totalCost': newCost,
        'costCalculatedAt': now,
        'updatedAt': now,
      });
      batchOpCount++;

      final linkedId = (recipe.linkedMenuItemId ?? '').trim();
      if (linkedId.isNotEmpty && existingMenuItemIds.contains(linkedId)) {
        batch.update(
          menuItemsCol.doc(linkedId),
          {
            'dishCost': newCost,
            'recipeId': recipe.id,
            'updatedAt': now,
          },
        );
        batchOpCount++;
      }

      if (batchOpCount >= maxOpsPerBatch) {
        await batch.commit();
        batch = _db.batch();
        batchOpCount = 0;
      }
      updatedCount++;
    }

    if (batchOpCount > 0) {
      await batch.commit();
    }

    return updatedCount;
  }

  /// Backward-compatible alias for recalculateCosts.
  Future<int> recalculateAllCosts(List<String> branchIds) =>
      recalculateCosts(branchIds: branchIds);

  // ─── ONE-TIME REPAIR ──────────────────────────────────────────────────────

  /// Scans all active recipes and writes the correct dishCost to each linked
  /// menu_item. Idempotent — safe to run multiple times.
  /// Use this to repair existing data that was saved before this fix.
  Future<int> syncDishCostToMenuItems() async {
    final snap = await _col.where('isActive', isEqualTo: true).get();
    final recipes = snap.docs.map((d) => RecipeModel.fromFirestore(d)).toList();

    if (recipes.isEmpty) return 0;

    final allIds = recipes
        .expand((r) => r.ingredients.map((l) => l.ingredientId))
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    final Map<String, Map<String, dynamic>> ingredientData = {};
    const chunkSize = 30;
    for (int i = 0; i < allIds.length; i += chunkSize) {
      final chunk = allIds.sublist(
          i, i + chunkSize > allIds.length ? allIds.length : i + chunkSize);
      final snaps = await Future.wait(
        chunk.map((id) =>
            _db.collection(AppConstants.collectionIngredients).doc(id).get()),
      );
      for (final s in snaps) {
        if (s.exists) ingredientData[s.id] = s.data()!;
      }
    }

    final menuItemsCol = _db.collection(AppConstants.collectionMenuItems);
    final linkedMenuIds = recipes
        .map((r) => (r.linkedMenuItemId ?? '').trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final existingMenuItemIds = <String>{};
    for (int i = 0; i < linkedMenuIds.length; i += chunkSize) {
      final chunk = linkedMenuIds.sublist(
          i, i + chunkSize > linkedMenuIds.length ? linkedMenuIds.length : i + chunkSize);
      final snaps =
          await Future.wait(chunk.map((id) => menuItemsCol.doc(id).get()));
      for (final s in snaps) {
        if (s.exists) existingMenuItemIds.add(s.id);
      }
    }

    WriteBatch batch = _db.batch();
    int batchCount = 0;
    int synced = 0;
    final now = Timestamp.fromDate(DateTime.now());

    for (final recipe in recipes) {
      final linkedId = (recipe.linkedMenuItemId ?? '').trim();
      if (linkedId.isEmpty || !existingMenuItemIds.contains(linkedId)) continue;
      final newCost = _computeCostFromData(recipe.ingredients, ingredientData);
      batch.update(
        menuItemsCol.doc(linkedId),
        {
          'dishCost': newCost,
          'recipeId': recipe.id,
          'updatedAt': now,
        },
      );
      batchCount++;
      synced++;

      if (batchCount >= 450) {
        await batch.commit();
        batch = _db.batch();
        batchCount = 0;
      }
    }

    if (batchCount > 0) await batch.commit();
    return synced;
  }

  // ─── FETCH ────────────────────────────────────────────────────────────────

  Future<RecipeModel?> getRecipe(String id) async {
    final doc = await _col.doc(id).get();
    if (!doc.exists) return null;
    return RecipeModel.fromFirestore(doc);
  }

  Future<List<RecipeModel>> getRecipesByIds(List<String> ids) async {
    if (ids.isEmpty) return [];
    final snaps = await Future.wait(ids.map((id) => _col.doc(id).get()));
    return snaps
        .where((s) => s.exists)
        .map((s) => RecipeModel.fromFirestore(s))
        .toList();
  }
}
