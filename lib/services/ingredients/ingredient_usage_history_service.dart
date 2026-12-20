import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
import '../../utils/safe_firestore_value.dart';
import '../inventory/inventory_branch_query_helper.dart';

/// Service for tracking ingredient usage history per menu item.
///
/// Each record captures which ingredient was used, how much, for which menu
/// item, and in which order — enabling full traceability of ingredient
/// consumption across the system.
class IngredientUsageHistoryService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection(AppConstants.collectionIngredientUsageHistory);

  // ---------------------------------------------------------------------------
  // WRITE
  // ---------------------------------------------------------------------------

  /// Write a single usage history entry within an existing Firestore
  /// [transaction]. This is typically called from
  /// [InventoryService._applyInventoryDeltaInTransaction].
  void writeInTransaction({
    required Transaction transaction,
    required String ingredientId,
    required String ingredientName,
    required String menuItemId,
    required String menuItemName,
    required double quantity,
    required String unit,
    required String orderId,
    required List<String> branchIds,
    required String movementType,
    required String recordedBy,
    String? recipeId,
  }) {
    final docRef = _col.doc();
    transaction.set(docRef, {
      'ingredientId': ingredientId,
      'ingredientName': ingredientName,
      'menuItemId': menuItemId,
      'menuItemName': menuItemName,
      'quantity': quantity,
      'unit': unit,
      'orderId': orderId,
      'branchIds': branchIds,
      'movementType': movementType,
      'recipeId': recipeId ?? '',
      'recordedBy': recordedBy,
      'usedAt': FieldValue.serverTimestamp(),
    });
  }

  // ---------------------------------------------------------------------------
  // READ
  // ---------------------------------------------------------------------------

  /// Get usage history for a specific ingredient, ordered by most recent.
  Future<List<Map<String, dynamic>>> getUsageHistory(
    String ingredientId, {
    List<String> branchIds = const [],
    bool isSuperAdmin = false,
  }) async {
    if (ingredientId.isEmpty) return [];
    final docs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: _col.where('ingredientId', isEqualTo: ingredientId),
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin || branchIds.isEmpty,
    );
    final rows = docs.map((d) => {'id': d.id, ...d.data()}).toList();
    rows.sort((a, b) {
      final da = SafeFirestoreValue.timestamp(a['usedAt']) ?? DateTime(0);
      final db = SafeFirestoreValue.timestamp(b['usedAt']) ?? DateTime(0);
      return db.compareTo(da);
    });
    return rows.take(100).toList();
  }

  /// Get usage history filtered by menu item.
  Future<List<Map<String, dynamic>>> getUsageHistoryByMenuItem(
    String menuItemId, {
    List<String> branchIds = const [],
    bool isSuperAdmin = false,
  }) async {
    if (menuItemId.isEmpty) return [];
    final docs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: _col.where('menuItemId', isEqualTo: menuItemId),
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin || branchIds.isEmpty,
    );
    final rows = docs.map((d) => {'id': d.id, ...d.data()}).toList();
    rows.sort((a, b) {
      final da = SafeFirestoreValue.timestamp(a['usedAt']) ?? DateTime(0);
      final db = SafeFirestoreValue.timestamp(b['usedAt']) ?? DateTime(0);
      return db.compareTo(da);
    });
    return rows.take(200).toList();
  }

  /// Get usage history filtered by branch.
  Future<List<Map<String, dynamic>>> getUsageHistoryByBranch(
      List<String> branchIds,
      {int limit = 50}) async {
    if (branchIds.isEmpty) return [];
    final docs = await InventoryBranchQueryHelper.getBranchDocs(
      baseQuery: _col,
      branchIds: branchIds,
    );
    final rows = docs.map((d) => {'id': d.id, ...d.data()}).toList();
    rows.sort((a, b) {
      final da = SafeFirestoreValue.timestamp(a['usedAt']) ?? DateTime(0);
      final db = SafeFirestoreValue.timestamp(b['usedAt']) ?? DateTime(0);
      return db.compareTo(da);
    });
    return rows.take(limit).toList();
  }

  // ---------------------------------------------------------------------------
  // HELPERS (static, for unit testing)
  // ---------------------------------------------------------------------------

  /// Build a usage history record map (useful for testing payloads).
  static Map<String, dynamic> buildRecord({
    required String ingredientId,
    required String ingredientName,
    required String menuItemId,
    required String menuItemName,
    required double quantity,
    required String unit,
    required String orderId,
    required List<String> branchIds,
    required String movementType,
    required String recordedBy,
    String? recipeId,
  }) {
    return {
      'ingredientId': ingredientId,
      'ingredientName': ingredientName,
      'menuItemId': menuItemId,
      'menuItemName': menuItemName,
      'quantity': quantity,
      'unit': unit,
      'orderId': orderId,
      'branchIds': branchIds,
      'movementType': movementType,
      'recipeId': recipeId ?? '',
      'recordedBy': recordedBy,
    };
  }
}
