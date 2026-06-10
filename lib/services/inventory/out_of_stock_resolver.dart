import 'menu_item_stock_assessment_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// OutOfStockReason
// ─────────────────────────────────────────────────────────────────────────────

/// Represents the reason a menu item is showing as out of stock.
///
/// Priority order (highest → lowest): [manual] > [ingredient] > [none].
enum OutOfStockReason {
  /// Item is in stock — no OOS condition applies.
  none,

  /// Item was manually marked out of stock by a staff member.
  /// This applies on ALL tiers (Basic, Intermediate, Elite, Custom).
  manual,

  /// Item is automatically out of stock due to insufficient ingredient stock.
  ///
  /// Only surfaced when ingredient tracking is fully enabled
  /// (supply_chain.ingredients + supply_chain.recipes +
  ///  inventory.stock_management + settings.menu_management).
  ingredient,
}

// ─────────────────────────────────────────────────────────────────────────────
// OutOfStockResolver
// ─────────────────────────────────────────────────────────────────────────────

/// Single source of truth for evaluating menu item out-of-stock status.
///
/// ## Usage
///
/// All UI components that display OOS badges MUST use this resolver
/// instead of calling [MenuItemStockAssessmentService] directly.
///
/// Pass `ingredientTrackingEnabled` from
/// `FeatureAccessMatrix.menuInventoryIntegration.allowsOperational(features)`.
///
/// ## Tier behaviour
///
/// | Tier         | Manual OOS | Ingredient OOS |
/// |--------------|------------|----------------|
/// | Basic        | ✅ shown    | ❌ suppressed  |
/// | Intermediate | ✅ shown    | ❌ suppressed  |
/// | Elite/Custom | ✅ shown    | ✅ shown       |
///
/// When a restaurant **downgrades** from Elite to Basic, Firestore menu-item
/// documents may still contain stale `computedIngredientOutOfStockBranches`
/// or `dynamicOutOfStockBranches` fields written by the Elite-tier logic.
/// This resolver guarantees those stale fields are NEVER surfaced in the UI
/// when `ingredientTrackingEnabled == false`.
class OutOfStockResolver {
  const OutOfStockResolver._();

  // ─── Single-branch resolution ─────────────────────────────────────────────

  /// Returns `true` if the menu item is manually out of stock for [branchId].
  ///
  /// Works on every tier — manual OOS is always respected.
  static bool isManualOOS(Map<String, dynamic> data, String branchId) {
    final clean = branchId.trim();
    if (clean.isEmpty) return false;
    return MenuItemStockAssessmentService.isManuallyOutOfStockForBranch(
        data, clean);
  }

  /// Returns `true` if the menu item is ingredient-based out of stock for
  /// [branchId].
  ///
  /// Always returns `false` when [ingredientTrackingEnabled] is `false`,
  /// regardless of what computed fields exist in [data].  This is the tier
  /// gate: Basic and Intermediate tiers set this to `false`.
  static bool isIngredientOOS(
    Map<String, dynamic> data,
    String branchId, {
    required bool ingredientTrackingEnabled,
  }) {
    if (!ingredientTrackingEnabled) return false;
    final clean = branchId.trim();
    if (clean.isEmpty) return false;
    return MenuItemStockAssessmentService.isComputedIngredientOutOfStockForBranch(
        data, clean);
  }

  /// Returns `true` if the menu item is out of stock for any reason for
  /// [branchId].
  static bool isOutOfStockForBranch(
    Map<String, dynamic> data,
    String branchId, {
    required bool ingredientTrackingEnabled,
  }) {
    final clean = branchId.trim();
    if (clean.isEmpty) return false;
    return isManualOOS(data, clean) ||
        isIngredientOOS(data, clean,
            ingredientTrackingEnabled: ingredientTrackingEnabled);
  }

  /// Returns the [OutOfStockReason] for [branchId].
  ///
  /// Priority: **manual** > **ingredient** > **none**.
  static OutOfStockReason resolveReasonForBranch(
    Map<String, dynamic> data,
    String branchId, {
    required bool ingredientTrackingEnabled,
  }) {
    final clean = branchId.trim();
    if (clean.isEmpty) return OutOfStockReason.none;
    if (isManualOOS(data, clean)) return OutOfStockReason.manual;
    if (isIngredientOOS(data, clean,
        ingredientTrackingEnabled: ingredientTrackingEnabled)) {
      return OutOfStockReason.ingredient;
    }
    return OutOfStockReason.none;
  }

  // ─── Multi-branch resolution (super-admin / no branch selected) ───────────

  /// Returns `true` if the item is out of stock for ANY of [branchIds].
  static bool isOutOfStockForAnyBranch(
    Map<String, dynamic> data,
    List<String> branchIds, {
    required bool ingredientTrackingEnabled,
  }) {
    if (branchIds.isEmpty) return false;
    return branchIds.any((id) => isOutOfStockForBranch(
          data,
          id,
          ingredientTrackingEnabled: ingredientTrackingEnabled,
        ));
  }

  /// Returns the highest-priority [OutOfStockReason] across [branchIds].
  ///
  /// If ANY branch is manually OOS, [OutOfStockReason.manual] is returned
  /// (takes priority over ingredient OOS).
  static OutOfStockReason resolveReasonForAnyBranch(
    Map<String, dynamic> data,
    List<String> branchIds, {
    required bool ingredientTrackingEnabled,
  }) {
    if (branchIds.isEmpty) return OutOfStockReason.none;

    var anyIngredientOOS = false;
    for (final id in branchIds) {
      final reason = resolveReasonForBranch(
        data,
        id,
        ingredientTrackingEnabled: ingredientTrackingEnabled,
      );
      if (reason == OutOfStockReason.manual) return OutOfStockReason.manual;
      if (reason == OutOfStockReason.ingredient) anyIngredientOOS = true;
    }
    return anyIngredientOOS
        ? OutOfStockReason.ingredient
        : OutOfStockReason.none;
  }

  // ─── Convenience resolution ────────────────────────────────────────────────

  /// Resolves the OOS reason using [selectedBranchId] when non-null/non-empty,
  /// falling back to checking all [fallbackBranchIds].
  ///
  /// This is the primary method for widget `build` methods where the branch
  /// filter may or may not have a specific branch selected.
  ///
  /// ```dart
  /// final reason = OutOfStockResolver.resolve(
  ///   data,
  ///   selectedBranchId: branchFilter.selectedBranchId,
  ///   fallbackBranchIds: userScope.branchIds,
  ///   ingredientTrackingEnabled: menuInventoryIntegrationEnabled,
  /// );
  /// final isOOS = reason != OutOfStockReason.none;
  /// ```
  static OutOfStockReason resolve(
    Map<String, dynamic> data, {
    String? selectedBranchId,
    List<String> fallbackBranchIds = const [],
    required bool ingredientTrackingEnabled,
  }) {
    final clean = selectedBranchId?.trim() ?? '';
    if (clean.isNotEmpty) {
      return resolveReasonForBranch(
        data,
        clean,
        ingredientTrackingEnabled: ingredientTrackingEnabled,
      );
    }
    return resolveReasonForAnyBranch(
      data,
      fallbackBranchIds,
      ingredientTrackingEnabled: ingredientTrackingEnabled,
    );
  }

  // ─── Boolean convenience shortcut ─────────────────────────────────────────

  /// Convenience shortcut: `true` when [resolve] returns anything other than
  /// [OutOfStockReason.none].
  static bool isOutOfStock(
    Map<String, dynamic> data, {
    String? selectedBranchId,
    List<String> fallbackBranchIds = const [],
    required bool ingredientTrackingEnabled,
  }) =>
      resolve(
        data,
        selectedBranchId: selectedBranchId,
        fallbackBranchIds: fallbackBranchIds,
        ingredientTrackingEnabled: ingredientTrackingEnabled,
      ) !=
      OutOfStockReason.none;
}
