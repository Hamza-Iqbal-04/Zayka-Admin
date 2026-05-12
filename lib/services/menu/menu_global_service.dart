import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';

/// Result of a global-data inheritance operation for a new branch.
class GlobalInheritResult {
  final int ingredientsPatched;
  final int menuItemsPatched;
  final int menuCategoriesPatched;
  final int recipesPatched;
  final List<String> errors;

  const GlobalInheritResult({
    this.ingredientsPatched = 0,
    this.menuItemsPatched = 0,
    this.menuCategoriesPatched = 0,
    this.recipesPatched = 0,
    this.errors = const [],
  });

  bool get hasErrors => errors.isNotEmpty;
  int get total =>
      ingredientsPatched +
      menuItemsPatched +
      menuCategoriesPatched +
      recipesPatched;
}

typedef InheritProgressCallback = void Function(
  String phase,
  int done,
  int total,
);

class MenuGlobalService {
  static final _db = FirebaseFirestore.instance;

  // ─── Make a menu item global ─────────────────────────────────────────────

  /// Sets `isGlobal: true` on a menu item and adds ALL current branch IDs.
  /// Idempotent — safe to call multiple times.
  static Future<void> makeMenuItemGlobal(String itemId) async {
    final branchSnap =
        await _db.collection(AppConstants.collectionBranch).get();
    final allBranchIds = branchSnap.docs.map((d) => d.id).toList();

    await _db.collection(AppConstants.collectionMenuItems).doc(itemId).update({
      'isGlobal': true,
      'branchIds': FieldValue.arrayUnion(allBranchIds),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Removes `isGlobal` flag. `branchIds` is trimmed to only [remainingBranchIds].
  static Future<void> makeMenuItemBranchOnly(
      String itemId, List<String> remainingBranchIds) async {
    await _db.collection(AppConstants.collectionMenuItems).doc(itemId).update({
      'isGlobal': false,
      'branchIds': remainingBranchIds,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  // ─── Make a recipe global ─────────────────────────────────────────────────

  static Future<void> makeRecipeGlobal(String recipeId) async {
    final branchSnap =
        await _db.collection(AppConstants.collectionBranch).get();
    final allBranchIds = branchSnap.docs.map((d) => d.id).toList();

    await _db.collection(AppConstants.collectionRecipes).doc(recipeId).update({
      'isGlobal': true,
      'branchIds': FieldValue.arrayUnion(allBranchIds),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  static Future<void> makeRecipeBranchOnly(
      String recipeId, List<String> remainingBranchIds) async {
    await _db.collection(AppConstants.collectionRecipes).doc(recipeId).update({
      'isGlobal': false,
      'branchIds': remainingBranchIds,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  // ─── New branch inheritance ───────────────────────────────────────────────

  /// Called immediately after a new branch document is created.
  ///
  /// Finds all documents with `isGlobal == true` across:
  ///   - ingredients
  ///   - menu_items
  ///   - recipes
  ///
  /// and adds [newBranchId] to each. For ingredients, also initializes
  /// stock/reserved/inTransit map slots to 0.0.
  ///
  /// Uses chunked batches (max 499 ops each) to stay within Firestore limits.
  /// Reports progress via [onProgress] callback if provided.
  static Future<GlobalInheritResult> inheritGlobalData(
    String newBranchId, {
    InheritProgressCallback? onProgress,
  }) async {
    int ingCount = 0;
    int menuCount = 0;
    int categoryCount = 0;
    int recipeCount = 0;
    final errors = <String>[];

    // ── 1. Ingredients ───────────────────────────────────────────────────────
    try {
      // All ingredients get the new branch slot (existing behaviour), but
      // only `isGlobal:true` ones that may lack the slot need patching.
      // For robustness we patch ALL ingredients (idempotent).
      final ingSnap =
          await _db.collection(AppConstants.collectionIngredients).get();

      onProgress?.call('Syncing ingredients', 0, ingSnap.docs.length);

      WriteBatch batch = _db.batch();
      int ops = 0;

      for (final doc in ingSnap.docs) {
        batch.update(doc.reference, {
          'branchIds': FieldValue.arrayUnion([newBranchId]),
          'branchStocks.$newBranchId': 0.0,
          'branchReservedStocks.$newBranchId': 0.0,
          'branchInTransitStocks.$newBranchId': 0.0,
          'branchMinThresholds.$newBranchId': 0.0,
        });
        ops++;
        ingCount++;

        if (ops >= 499) {
          await batch.commit();
          batch = _db.batch();
          ops = 0;
        }
        onProgress?.call('Syncing ingredients', ingCount, ingSnap.docs.length);
      }
      if (ops > 0) await batch.commit();
    } catch (e) {
      errors.add('Ingredients: $e');
    }

    // ── 2. Menu items ────────────────────────────────────────────────────────
    try {
      final menuSnap =
          await _db.collection(AppConstants.collectionMenuItems).get();

      onProgress?.call('Syncing menu items', 0, menuSnap.docs.length);

      WriteBatch batch = _db.batch();
      int ops = 0;

      for (final doc in menuSnap.docs) {
        batch.update(doc.reference, {
          'branchIds': FieldValue.arrayUnion([newBranchId]),
          'updatedAt': FieldValue.serverTimestamp(),
        });
        ops++;
        menuCount++;

        if (ops >= 499) {
          await batch.commit();
          batch = _db.batch();
          ops = 0;
        }
        onProgress?.call('Syncing menu items', menuCount, menuSnap.docs.length);
      }
      if (ops > 0) await batch.commit();
    } catch (e) {
      errors.add('Menu items: $e');
    }

    // ── 3. Menu categories ───────────────────────────────────────────────────
    try {
      final categorySnap =
          await _db.collection(AppConstants.collectionMenuCategories).get();

      onProgress?.call('Syncing menu categories', 0, categorySnap.docs.length);

      WriteBatch batch = _db.batch();
      int ops = 0;

      for (final doc in categorySnap.docs) {
        batch.update(doc.reference, {
          'branchIds': FieldValue.arrayUnion([newBranchId]),
          'updatedAt': FieldValue.serverTimestamp(),
        });
        ops++;
        categoryCount++;

        if (ops >= 499) {
          await batch.commit();
          batch = _db.batch();
          ops = 0;
        }
        onProgress?.call(
          'Syncing menu categories',
          categoryCount,
          categorySnap.docs.length,
        );
      }
      if (ops > 0) await batch.commit();
    } catch (e) {
      errors.add('Menu categories: $e');
    }

    // ── 4. Recipes and preparation steps ─────────────────────────────────────
    try {
      final recipeSnap =
          await _db.collection(AppConstants.collectionRecipes).get();

      onProgress?.call('Syncing recipes', 0, recipeSnap.docs.length);

      WriteBatch batch = _db.batch();
      int ops = 0;

      for (final doc in recipeSnap.docs) {
        batch.update(doc.reference, {
          'branchIds': FieldValue.arrayUnion([newBranchId]),
          'updatedAt': FieldValue.serverTimestamp(),
        });
        ops++;
        recipeCount++;

        if (ops >= 499) {
          await batch.commit();
          batch = _db.batch();
          ops = 0;
        }
        onProgress?.call(
            'Syncing recipes', recipeCount, recipeSnap.docs.length);
      }
      if (ops > 0) await batch.commit();
    } catch (e) {
      errors.add('Recipes: $e');
    }

    onProgress?.call('Done', 1, 1);

    return GlobalInheritResult(
      ingredientsPatched: ingCount,
      menuItemsPatched: menuCount,
      menuCategoriesPatched: categoryCount,
      recipesPatched: recipeCount,
      errors: errors,
    );
  }

  // ─── Helpers: fetch all global menu items / recipes ──────────────────────

  static Future<List<QueryDocumentSnapshot>> getGlobalMenuItems() async {
    final snap = await _db
        .collection(AppConstants.collectionMenuItems)
        .where('isGlobal', isEqualTo: true)
        .get();
    return snap.docs;
  }

  static Future<List<QueryDocumentSnapshot>> getGlobalRecipes() async {
    final snap = await _db
        .collection(AppConstants.collectionRecipes)
        .where('isGlobal', isEqualTo: true)
        .get();
    return snap.docs;
  }
}
