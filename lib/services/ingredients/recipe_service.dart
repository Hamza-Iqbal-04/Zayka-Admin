import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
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

  Stream<List<RecipeModel>> streamRecipes(List<String> branchIds) {
    if (branchIds.isEmpty) return const Stream.empty();
    final q = _col.where('isActive', isEqualTo: true);
    return InventoryBranchQueryHelper.streamBranchDocs(
      baseQuery: q,
      branchIds: branchIds,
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

  /// ✅ CORE: Compute cost with full unit-aware conversion.
  /// Used by both calculateCost() and recalculateAllCosts() to ensure consistency.
  double _computeCostFromData(
    List<RecipeIngredientLine> lines,
    Map<String, Map<String, dynamic>> ingredientData,
  ) {
    double total = 0.0;
    for (final line in lines) {
      if (line.ingredientId.trim().isEmpty || line.quantity <= 0) continue;
      final data = ingredientData[line.ingredientId];
      if (data == null) continue;

      final costPerUnit = (data['costPerUnit'] as num?)?.toDouble() ?? 0.0;
      final ingUnit = (data['unit'] ?? '').toString().trim();

      double qty = line.quantity;

      // ✅ Unit-aware conversion: recipe line unit → ingredient base unit
      // Example: line has 0.002 kg, ingredient unit is kg → no conversion needed.
      //          line has 2 g, ingredient unit is kg → 2 × 0.001 = 0.002 kg ✅
      final lineUnit = line.unit.trim();
      if (lineUnit.isNotEmpty && ingUnit.isNotEmpty && lineUnit != ingUnit) {
        final converted = IngredientService.convertUnit(qty, lineUnit, ingUnit);
        if (converted == null) {
          // Do not silently cost an incompatible unit as if it matched the
          // storage unit; save screens validate this, but old data may exist.
          continue;
        }
        qty = converted;
      }

      if (qty.isFinite && qty > 0) {
        total += costPerUnit * qty;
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

  Future<void> addRecipe(RecipeModel recipe) async {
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
      createdAt: now,
      updatedAt: now,
      allergenTags: combinedAllergens,
    );
    final recipeData = saved.toFirestore();
    await docRef.set(recipeData);

    // Bidirectional: write recipeId + dishCost back to the linked menu item
    if (saved.linkedMenuItemId?.isNotEmpty == true) {
      await _db
          .collection(AppConstants.collectionMenuItems)
          .doc(saved.linkedMenuItemId)
          .update({
        'recipeId': docRef.id,
        // ✅ FIX: propagate dishCost so dashboards & analytics have correct COGS
        'dishCost': cost,
      }).catchError((_) {});
    }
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

    final saved = recipe.copyWith(
      totalCost: cost,
      allergenTags: combinedAllergens,
    );
    await _col.doc(recipe.id).update({
      ...saved.toFirestore(),
      'updatedAt': Timestamp.fromDate(DateTime.now()),
    });

    // Unlink old menu item if the linked item changed
    if (previousLinkedMenuItemId != null &&
        previousLinkedMenuItemId.isNotEmpty &&
        previousLinkedMenuItemId != recipe.linkedMenuItemId) {
      await _db
          .collection(AppConstants.collectionMenuItems)
          .doc(previousLinkedMenuItemId)
          .update({'recipeId': FieldValue.delete()}).catchError((_) {});
    }

    // ✅ FIX: write dishCost to the linked menu item so analytics reads correct COGS
    if (recipe.linkedMenuItemId?.isNotEmpty == true) {
      await _db
          .collection(AppConstants.collectionMenuItems)
          .doc(recipe.linkedMenuItemId)
          .update({
        'recipeId': recipe.id,
        'dishCost': cost,
      }).catchError((_) {});
    }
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
    await _col.doc(id).update({
      'isActive': false,
      'updatedAt': Timestamp.fromDate(DateTime.now()),
    });

    // Unlink recipe from menu item and zero out dishCost
    if (linkedMenuItemId.isNotEmpty) {
      await _db
          .collection(AppConstants.collectionMenuItems)
          .doc(linkedMenuItemId)
          .update({
        'recipeId': FieldValue.delete(),
        'dishCost': 0.0,
      }).catchError((_) {});
    }
  }

  // ─── RECALCULATE ALL COSTS ────────────────────────────────────────────────

  /// Batch-recalculates totalCost for all active recipes in a branch using
  /// ✅ unit-aware conversion (e.g. 2g ingredient priced per kg → 0.002 × price).
  /// Also propagates dishCost to each recipe's linked menu_item.
  /// Returns the count of recipes updated.
  Future<int> recalculateAllCosts(List<String> branchIds) async {
    if (branchIds.isEmpty) return 0;

    // 1. Fetch all active recipes for these branches
    final q = _col.where('isActive', isEqualTo: true);
    final docs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: q,
      branchIds: branchIds,
    );
    final recipes = docs.map((d) => RecipeModel.fromFirestore(d)).toList();

    if (recipes.isEmpty) return 0;

    // 2. Collect all unique ingredient IDs across all recipes
    final allIds = recipes
        .expand((r) => r.ingredients.map((l) => l.ingredientId))
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    // 3. ✅ FIX: Fetch FULL ingredient docs (unit + costPerUnit) for unit conversion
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

    // 4. Batch write: max 200 recipes × 2 ops (recipe + menu_item) = 400 ops < 500 limit
    const batchSize = 200;
    int updated = 0;
    final menuItemsCol = _db.collection(AppConstants.collectionMenuItems);

    for (int i = 0; i < recipes.length; i += batchSize) {
      final chunk = recipes.sublist(
        i,
        i + batchSize > recipes.length ? recipes.length : i + batchSize,
      );
      final batch = _db.batch();
      for (final recipe in chunk) {
        // ✅ FIX: unit-aware cost
        final newCost =
            _computeCostFromData(recipe.ingredients, ingredientData);
        final now = Timestamp.fromDate(DateTime.now());

        batch.update(_col.doc(recipe.id), {
          'totalCost': newCost,
          'updatedAt': now,
        });

        // ✅ FIX: Propagate dishCost to linked menu_item
        if (recipe.linkedMenuItemId?.isNotEmpty == true) {
          batch.set(
              menuItemsCol.doc(recipe.linkedMenuItemId!),
              {
                'dishCost': newCost,
                'recipeId': recipe.id,
              },
              SetOptions(merge: true));
        }

        updated++;
      }
      await batch.commit();
    }

    return updated;
  }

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
    WriteBatch batch = _db.batch();
    int batchCount = 0;
    int synced = 0;

    for (final recipe in recipes) {
      if (recipe.linkedMenuItemId?.isNotEmpty != true) continue;
      final newCost = _computeCostFromData(recipe.ingredients, ingredientData);
      batch.set(
          menuItemsCol.doc(recipe.linkedMenuItemId!),
          {
            'dishCost': newCost,
            'recipeId': recipe.id,
          },
          SetOptions(merge: true));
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
