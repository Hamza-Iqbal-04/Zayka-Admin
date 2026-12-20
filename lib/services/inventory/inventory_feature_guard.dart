import 'package:cloud_firestore/cloud_firestore.dart';

import '../core/feature_access_matrix.dart';

enum RecipeStockControlStatus {
  enabled,
  disabled,
  unavailable,
}

class InventoryFeatureSkip {
  final String reason;
  final String message;
  final bool isTerminal;

  const InventoryFeatureSkip({
    required this.reason,
    required this.message,
    this.isTerminal = true,
  });
}

class InventoryFeatureGuard {
  InventoryFeatureGuard._();

  static final FirebaseFirestore _db = FirebaseFirestore.instance;

  static Future<Map<String, dynamic>> _loadOperationalFeatures({
    required String action,
  }) async {
    try {
      final snap = await _db.collection('config').doc('app_features').get();
      if (!snap.exists) {
        throw StateError(
          'Feature configuration is unavailable. Refresh and try again.',
        );
      }
      return snap.data() ?? const <String, dynamic>{};
    } catch (error) {
      if (error is StateError) rethrow;
      throw StateError(
        'Feature configuration is unavailable while $action. Refresh and try again.',
      );
    }
  }

  static Future<void> requireRouteKey(
    String routeKey, {
    required String action,
  }) async {
    final features = await _loadOperationalFeatures(action: action);
    final requirement = FeatureAccessMatrix.requirementForRouteKey(routeKey);
    if (!requirement.allowsRawOperational(features)) {
      throw StateError('${requirement.label} is not enabled for this tier.');
    }
  }

  static Future<void> requireRequirement(
    FeatureAccessRequirement requirement, {
    required String action,
  }) async {
    final features = await _loadOperationalFeatures(action: action);
    if (!requirement.allowsRawOperational(features)) {
      throw StateError('${requirement.label} is not enabled for this tier.');
    }
  }

  static Future<RecipeStockControlStatus> checkRecipeStockControl({
    required String action,
  }) async {
    try {
      final features = await _loadOperationalFeatures(action: action);
      final allowed = FeatureAccessMatrix.menuInventoryIntegration
          .allowsRawOperational(features);
      return allowed
          ? RecipeStockControlStatus.enabled
          : RecipeStockControlStatus.disabled;
    } catch (_) {
      return RecipeStockControlStatus.unavailable;
    }
  }

  static Future<bool> isRecipeStockControlEnabled({
    required String action,
  }) async {
    return (await checkRecipeStockControl(action: action)) ==
        RecipeStockControlStatus.enabled;
  }

  static Future<InventoryFeatureSkip?> offlineSkipForType(String type) async {
    final requirement = _requirementForOfflineType(type);
    if (requirement == null) return null;
    try {
      final features = await _loadOperationalFeatures(
        action: 'syncing offline inventory operation',
      );
      if (requirement.allowsRawOperational(features)) return null;
      return InventoryFeatureSkip(
        reason: 'feature_disabled',
        message: '${requirement.label} is not enabled for this tier.',
        isTerminal: true,
      );
    } catch (_) {
      return const InventoryFeatureSkip(
        reason: 'feature_config_unavailable',
        message: 'Feature configuration is unavailable. Retry sync later.',
        isTerminal: false,
      );
    }
  }

  static FeatureAccessRequirement? _requirementForOfflineType(String type) {
    switch (type) {
      case 'inventory.manual_adjust_stock':
      case 'ingredient.adjust_stock':
        return FeatureAccessMatrix.requirementForRouteKey('stock_management');
      case 'inventory.apply_stocktake':
      case 'inventory.approve_stocktake':
      case 'inventory.reject_stocktake':
        return FeatureAccessMatrix.requirementForRouteKey('stocktake');
      case 'inventory.deduct_order':
      case 'inventory.restore_order':
        return FeatureAccessMatrix.menuInventoryIntegration;
      case 'ingredient.add':
      case 'ingredient.update':
      case 'ingredient.delete':
        return FeatureAccessMatrix.requirementForRouteKey('add_ingredient');
      case 'recipe.add':
      case 'recipe.update':
      case 'recipe.delete':
        return FeatureAccessMatrix.requirementForRouteKey('recipes');
      case 'supplier.save':
        return FeatureAccessMatrix.requirementForRouteKey('suppliers');
      case 'purchase_order.create':
      case 'purchase_order.update':
      case 'purchase_order.delete':
      case 'purchase_order.receive':
      case 'purchase_order.direct_receive':
        return FeatureAccessMatrix.requirementForRouteKey('purchase_orders');
      case 'central_kitchen.create_transfer':
      case 'central_kitchen.approve_dispatch':
      case 'central_kitchen.receive':
      case 'central_kitchen.cancel':
      case 'central_kitchen.branch_request':
      case 'production.create_batch':
      case 'production.start':
      case 'production.complete':
      case 'production.cancel':
      case 'replenishment.create_branch_order':
      case 'replenishment.submit_branch_order':
      case 'replenishment.approve_branch_order':
      case 'replenishment.reject_branch_order':
      case 'replenishment.fulfill_branch_order':
      case 'replenishment.update_par_level':
      case 'replenishment.batch_update_par_levels':
        return FeatureAccessMatrix.requirementForRouteKey('central_kitchen');
      case 'waste.add':
      case 'waste.delete':
        return FeatureAccessMatrix.requirementForRouteKey('waste');
    }
    return null;
  }
}
