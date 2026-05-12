import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
import '../menu/menu_global_service.dart';

class BranchService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _branchCol =>
      _db.collection(AppConstants.collectionBranch);

  /// Creates a new branch document, then runs the full global-data inheritance
  /// pipeline (ingredients, global menu items, global recipes).
  ///
  /// [onProgress] receives (phase, done, total) for progress dialog updates.
  /// Returns the new branch ID.
  Future<String> createBranch(
    Map<String, dynamic> branchData, {
    InheritProgressCallback? onProgress,
  }) async {
    // ── 1. Create the branch document ─────────────────────────────────────
    final preferredId = _safeBranchDocId(branchData['name']?.toString() ?? '');
    final docRef =
        preferredId.isEmpty ? _branchCol.doc() : _branchCol.doc(preferredId);
    final newBranchId = docRef.id;
    final existing = await docRef.get();
    if (existing.exists) {
      throw StateError('A branch with this name already exists.');
    }

    await docRef.set({
      ...branchData,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });

    // ── 2. Inherit all global data into the new branch ────────────────────
    onProgress?.call('Starting inheritance', 0, 1);

    final result = await MenuGlobalService.inheritGlobalData(
      newBranchId,
      onProgress: onProgress,
    );

    if (result.hasErrors) {
      // Non-fatal: branch was created, but some data sync failed.
      // Caller can check result.errors for partial-failure messaging.
      for (final err in result.errors) {
        // ignore: avoid_print
        print('[BranchService] Inheritance error: $err');
      }
    }

    return newBranchId;
  }

  /// Returns a human-readable summary of the inheritance result.
  static String formatInheritSummary(GlobalInheritResult result) {
    final parts = <String>[];
    if (result.ingredientsPatched > 0) {
      parts.add(
          '${result.ingredientsPatched} ingredient${result.ingredientsPatched == 1 ? '' : 's'}');
    }
    if (result.menuItemsPatched > 0) {
      parts.add(
          '${result.menuItemsPatched} menu item${result.menuItemsPatched == 1 ? '' : 's'}');
    }
    if (result.menuCategoriesPatched > 0) {
      parts.add(
          '${result.menuCategoriesPatched} categor${result.menuCategoriesPatched == 1 ? 'y' : 'ies'}');
    }
    if (result.recipesPatched > 0) {
      parts.add(
          '${result.recipesPatched} recipe${result.recipesPatched == 1 ? '' : 's'} / preparation step set${result.recipesPatched == 1 ? '' : 's'}');
    }
    if (parts.isEmpty) return 'No global data found to inherit.';
    return 'Inherited: ${parts.join(', ')}.';
  }

  static String _safeBranchDocId(String value) {
    return value
        .trim()
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll('/', '_')
        .replaceAll(RegExp(r'[^A-Za-z0-9@._-]'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
  }
}
