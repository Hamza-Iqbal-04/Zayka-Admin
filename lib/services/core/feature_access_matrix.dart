import '../../Widgets/Permissions.dart';
import 'app_feature_service.dart';
import 'screen_action_service.dart';

class FeatureKey {
  final String module;
  final String? subFeature;

  const FeatureKey(this.module, [this.subFeature]);

  bool allows(AppFeatureService features) {
    if (subFeature == null || subFeature!.trim().isEmpty) {
      return features.isEnabled(module);
    }
    return features.isSubFeatureEnabled(module, subFeature!);
  }

  bool allowsStrict(AppFeatureService features) {
    if (subFeature == null || subFeature!.trim().isEmpty) {
      return features.isEnabledStrict(module);
    }
    return features.isSubFeatureEnabledStrict(module, subFeature!);
  }

  bool allowsRaw(Map<String, dynamic> rawFeatures) {
    final moduleData = rawFeatures[module];
    if (moduleData is! Map) return true;
    final master = moduleData['enabled'];
    final masterEnabled = master is bool ? master : true;
    if (subFeature == null || subFeature!.trim().isEmpty) {
      return masterEnabled;
    }
    if (!masterEnabled) return false;
    final subValue = moduleData[subFeature];
    return subValue is bool ? subValue : true;
  }

  bool allowsRawStrict(Map<String, dynamic> rawFeatures) {
    final moduleData = rawFeatures[module];
    if (moduleData is! Map) return false;
    if (moduleData['enabled'] != true) return false;
    if (subFeature == null || subFeature!.trim().isEmpty) {
      return true;
    }
    return moduleData[subFeature] == true;
  }
}

class FeatureAccessRequirement {
  final String label;
  final List<FeatureKey> anyOf;
  final bool Function(AppFeatureService features)? customAllows;
  final bool Function(Map<String, dynamic> rawFeatures)? customAllowsRaw;
  final bool Function(AppFeatureService features)? customAllowsOperational;
  final bool Function(Map<String, dynamic> rawFeatures)?
      customAllowsRawOperational;

  const FeatureAccessRequirement({
    required this.label,
    this.anyOf = const [],
    this.customAllows,
    this.customAllowsRaw,
    this.customAllowsOperational,
    this.customAllowsRawOperational,
  });

  bool allows(AppFeatureService features, {bool isDevAdmin = false}) {
    if (isDevAdmin) return true;
    final custom = customAllows;
    if (custom != null) return custom(features);
    if (anyOf.isEmpty) return true;
    return anyOf.any((key) => key.allows(features));
  }

  bool allowsOperational(AppFeatureService features) {
    final custom = customAllowsOperational;
    if (custom != null) return custom(features);
    return allowsRawOperational(features.operationalModules);
  }

  bool allowsRecovery(
    AppFeatureService features, {
    required bool isDevAdmin,
  }) =>
      allows(features, isDevAdmin: isDevAdmin);

  bool allowsRaw(
    Map<String, dynamic> rawFeatures, {
    bool isDevAdmin = false,
  }) {
    if (isDevAdmin) return true;
    final normalized = AppFeatureService.normalizeFeatureMap(rawFeatures);
    final custom = customAllowsRaw;
    if (custom != null) return custom(normalized);
    if (anyOf.isEmpty) return true;
    return anyOf.any((key) => key.allowsRaw(normalized));
  }

  bool allowsRawOperational(Map<String, dynamic> rawFeatures) {
    final normalized = AppFeatureService.normalizeFeatureMapStrict(rawFeatures);
    final custom = customAllowsRawOperational;
    if (custom != null) return custom(normalized);
    return _allowsRawStrict(normalized, isDevAdmin: false);
  }

  bool allowsRawRecovery(
    Map<String, dynamic> rawFeatures, {
    required bool isDevAdmin,
  }) =>
      allowsRaw(rawFeatures, isDevAdmin: isDevAdmin);

  bool _allowsRawStrict(
    Map<String, dynamic> rawFeatures, {
    bool isDevAdmin = false,
  }) {
    if (isDevAdmin) return true;
    final normalized = AppFeatureService.normalizeFeatureMapStrict(rawFeatures);
    final custom = customAllowsRaw;
    if (custom != null) return custom(normalized);
    if (anyOf.isEmpty) return true;
    return anyOf.any((key) => key.allowsRawStrict(normalized));
  }
}

class FeatureAccessMatrix {
  const FeatureAccessMatrix._();

  static bool _payrollOperational(AppFeatureService features) =>
      features.isSubFeatureEnabled('finance', 'payroll') &&
      features.isSubFeatureEnabled('human_resources', 'attendance');

  static bool _payrollOperationalRaw(Map<String, dynamic> features) =>
      const FeatureKey('finance', 'payroll').allowsRaw(features) &&
      const FeatureKey('human_resources', 'attendance').allowsRaw(features);

  static bool _payrollOperationalStrict(AppFeatureService features) =>
      features.isSubFeatureEnabledStrict('finance', 'payroll') &&
      features.isSubFeatureEnabledStrict('human_resources', 'attendance');

  static bool _payrollOperationalRawStrict(Map<String, dynamic> features) =>
      const FeatureKey('finance', 'payroll').allowsRawStrict(features) &&
      const FeatureKey('human_resources', 'attendance').allowsRawStrict(features);

  static bool _isIngredientsAllowed(AppFeatureService features) =>
      features.isSubFeatureEnabled('supply_chain', 'ingredients');

  static bool _isIngredientsAllowedRaw(Map<String, dynamic> features) =>
      const FeatureKey('supply_chain', 'ingredients').allowsRaw(features);

  static bool _isRecipesAllowed(AppFeatureService features) =>
      features.isSubFeatureEnabled('supply_chain', 'recipes');

  static bool _isRecipesAllowedRaw(Map<String, dynamic> features) =>
      const FeatureKey('supply_chain', 'recipes').allowsRaw(features);

  static bool _menuInventoryIntegration(AppFeatureService features) =>
      features.isSubFeatureEnabled('settings', 'menu_management') &&
      features.isSubFeatureEnabled('inventory', 'stock_management') &&
      features.isSubFeatureEnabled('supply_chain', 'ingredients') &&
      features.isSubFeatureEnabled('supply_chain', 'recipes');

  static bool _menuInventoryIntegrationRaw(Map<String, dynamic> features) =>
      const FeatureKey('settings', 'menu_management').allowsRaw(features) &&
      const FeatureKey('inventory', 'stock_management').allowsRaw(features) &&
      const FeatureKey('supply_chain', 'ingredients').allowsRaw(features) &&
      const FeatureKey('supply_chain', 'recipes').allowsRaw(features);

  static bool _inventoryWorkspace(AppFeatureService features) {
    if (!features.isEnabled('inventory')) return false;
    return features.isSubFeatureEnabled('inventory', 'stock_management') ||
        features.isSubFeatureEnabled('inventory', 'waste_tracking') ||
        features.isSubFeatureEnabled('inventory', 'stocktake') ||
        features.isSubFeatureEnabled('inventory', 'actual_vs_theoretical') ||
        features.isSubFeatureEnabled('inventory', 'global_stock_visibility');
  }

  static bool _inventoryWorkspaceRaw(Map<String, dynamic> features) =>
      const FeatureKey('inventory').allowsRaw(features) &&
      (const FeatureKey('inventory', 'stock_management').allowsRaw(features) ||
          const FeatureKey('inventory', 'waste_tracking').allowsRaw(features) ||
          const FeatureKey('inventory', 'stocktake').allowsRaw(features) ||
          const FeatureKey('inventory', 'actual_vs_theoretical')
              .allowsRaw(features) ||
          const FeatureKey('inventory', 'global_stock_visibility')
              .allowsRaw(features));

  static const FeatureAccessRequirement always = FeatureAccessRequirement(
    label: 'Available',
  );

  static final FeatureAccessRequirement unknownRoute = FeatureAccessRequirement(
    label: 'Unknown destination',
    customAllows: (_) => false,
    customAllowsRaw: (_) => false,
  );

  static final FeatureAccessRequirement unknownSettingsSection =
      FeatureAccessRequirement(
    label: 'Unknown settings section',
    customAllows: (_) => false,
    customAllowsRaw: (_) => false,
  );

  static final FeatureAccessRequirement unknownReportSection =
      FeatureAccessRequirement(
    label: 'Unknown report section',
    customAllows: (_) => false,
    customAllowsRaw: (_) => false,
  );

  static final FeatureAccessRequirement menuInventoryIntegration =
      FeatureAccessRequirement(
    label: 'Recipe-Based Stock Control',
    customAllows: _menuInventoryIntegration,
    customAllowsRaw: _menuInventoryIntegrationRaw,
  );

  static final FeatureAccessRequirement unknownStaffPermission =
      FeatureAccessRequirement(
    label: 'Unknown staff permission',
    customAllows: (_) => false,
    customAllowsRaw: (_) => false,
  );

  static final Map<AppTab, FeatureAccessRequirement> tabRequirements = {
    AppTab.dashboard: always,
    AppTab.pos: const FeatureAccessRequirement(
      label: 'POS',
      anyOf: [FeatureKey('pos')],
    ),
    AppTab.orders: const FeatureAccessRequirement(
      label: 'Order History',
      anyOf: [FeatureKey('orders', 'order_history')],
    ),
    AppTab.riders: const FeatureAccessRequirement(
      label: 'Riders',
      anyOf: [FeatureKey('delivery', 'riders')],
    ),
    AppTab.manualAssignment: const FeatureAccessRequirement(
      label: 'Manual Assignment',
      anyOf: [
        FeatureKey('delivery', 'manual_assignment'),
        FeatureKey('orders', 'manual_assignment'),
      ],
    ),
    AppTab.inventory: FeatureAccessRequirement(
      label: 'Inventory',
      customAllows: _inventoryWorkspace,
      customAllowsRaw: _inventoryWorkspaceRaw,
    ),
    AppTab.centralKitchen: const FeatureAccessRequirement(
      label: 'Central Kitchen',
      anyOf: [FeatureKey('inventory', 'central_kitchen')],
    ),
    AppTab.purchases: const FeatureAccessRequirement(
      label: 'Procurement',
      anyOf: [FeatureKey('supply_chain', 'purchase_orders')],
    ),
    AppTab.suppliers: const FeatureAccessRequirement(
      label: 'Suppliers',
      anyOf: [FeatureKey('supply_chain', 'suppliers')],
    ),
    AppTab.kitchenDisplay: const FeatureAccessRequirement(
      label: 'Kitchen Display System',
      anyOf: [FeatureKey('pos', 'kitchen_display')],
    ),
    AppTab.expenses: const FeatureAccessRequirement(
      label: 'Expenses',
      anyOf: [FeatureKey('finance', 'expenses')],
    ),
    AppTab.payroll: FeatureAccessRequirement(
      label: 'Payroll',
      customAllows: _payrollOperational,
      customAllowsRaw: _payrollOperationalRaw,
      customAllowsOperational: _payrollOperationalStrict,
      customAllowsRawOperational: _payrollOperationalRawStrict,
    ),
    AppTab.promotions: FeatureAccessRequirement(
      label: 'Promotions',
      customAllows: (features) =>
          features.isEnabled('promotions') &&
          (features.isSubFeatureEnabled('promotions', 'coupons') ||
              features.isSubFeatureEnabled('promotions', 'combo_meals') ||
              features.isSubFeatureEnabled('promotions', 'promo_sales')),
      customAllowsRaw: (features) =>
          const FeatureKey('promotions').allowsRaw(features) &&
          (const FeatureKey('promotions', 'coupons').allowsRaw(features) ||
              const FeatureKey('promotions', 'combo_meals')
                  .allowsRaw(features) ||
              const FeatureKey('promotions', 'promo_sales')
                  .allowsRaw(features)),
    ),
    AppTab.customerOutreach: const FeatureAccessRequirement(
      label: 'Customer Outreach',
      anyOf: [FeatureKey('promotions', 'customer_outreach')],
    ),
    AppTab.reportSales: const FeatureAccessRequirement(
      label: 'Sales Report',
      anyOf: [FeatureKey('reports', 'sales_report')],
    ),
    AppTab.reportFinance: const FeatureAccessRequirement(
      label: 'Finance Report',
      anyOf: [FeatureKey('reports', 'finance_report')],
    ),
    AppTab.reportOperations: const FeatureAccessRequirement(
      label: 'Operations Report',
      anyOf: [FeatureKey('reports', 'operations_report')],
    ),
    AppTab.attendance: const FeatureAccessRequirement(
      label: 'Attendance',
      anyOf: [FeatureKey('human_resources', 'attendance')],
    ),
    AppTab.staffManagement: const FeatureAccessRequirement(
      label: 'Staff Management',
      anyOf: [FeatureKey('human_resources', 'staff_management')],
    ),
    AppTab.analytics: const FeatureAccessRequirement(
      label: 'Reports',
      anyOf: [FeatureKey('reports')],
    ),
    AppTab.settings: const FeatureAccessRequirement(
      label: 'Settings',
      anyOf: [FeatureKey('settings')],
    ),
    AppTab.devControlPanel: always,
  };

  static FeatureAccessRequirement forTab(AppTab tab) =>
      tabRequirements[tab] ?? always;

  static bool canOpenTab(
    AppFeatureService features,
    AppTab tab, {
    required bool isDevAdmin,
  }) =>
      isTabAllowed(features, tab, isDevAdmin: isDevAdmin);

  static bool isTabAllowed(
    AppFeatureService features,
    AppTab tab, {
    required bool isDevAdmin,
  }) {
    if (isDevAdmin) return true;
    if (tab == AppTab.devControlPanel) return isDevAdmin;
    return forTab(tab).allowsOperational(features);
  }

  static AppTab tabForRouteKey(String routeKey) {
    final normalized = routeKey.trim().toLowerCase();
    return switch (normalized) {
      'manual_assignment' ||
      'rider_assignment' ||
      'assignments' =>
        AppTab.manualAssignment,
      'inventory' ||
      'inventory_menu_items' =>
        AppTab.inventory,
      'menu_items' || 'menu_management' || 'menu_categories' => AppTab.settings,
      'stock' ||
      'stock_management' ||
      'stock_overview' ||
      'stock_list' ||
      'quick_stock_in' ||
      'expired_stock_writeoff' ||
      'ingredient_import' ||
      'add_ingredient' ||
      'network_stock' ||
      'stock_network' ||
      'waste' ||
      'stocktake' ||
      'audit' ||
      'inventory_audit' ||
      'inventory_diagnostics' ||
      'pos_inventory_diagnostics' ||
      'actual_vs_theoretical' ||
      'global_stock' ||
      'global_stock_visibility' ||
      'menu_categories' ||
      'categories' ||
      'ingredients' ||
      'recipes' ||
      'ai_reorder' ||
      'ai_trending' =>
        AppTab.inventory,
      'central_kitchen' || 'stock_transfer' => AppTab.centralKitchen,
      'attendance' || 'hr' => AppTab.attendance,
      'staff' || 'staff_management' => AppTab.staffManagement,
      'orders' || 'order' => AppTab.orders,
      'riders' || 'rider' || 'live_riders' || 'rider_live_map' => AppTab.riders,
      'procurement' ||
      'purchase_orders' ||
      'purchase_request' ||
      'po_receiving' =>
        AppTab.purchases,
      'suppliers' || 'supplier' || 'supplier_prices' => AppTab.suppliers,
      'floor_plan' => AppTab.pos,
      'pos' ||
      'qr_requests' ||
      'qr_service_requests' ||
      'request_bill' ||
      'call_waiter' ||
      'bulk_orders' ||
      'bulk_order' ||
      'cash_register' ||
      'register' ||
      'delivery_orders' ||
      'split_billing' ||
      'table_reservations' ||
      'reservations' ||
      'reservation' =>
        AppTab.pos,
      'kds' || 'kitchen_display' => AppTab.kitchenDisplay,
      'expenses' || 'expense' => AppTab.expenses,
      'payroll' => AppTab.payroll,
      'promotions' ||
      'promotion' ||
      'coupons' ||
      'coupon' ||
      'combo_meals' ||
      'promo_sales' =>
        AppTab.promotions,
      'customer_outreach' || 'customers' => AppTab.customerOutreach,
      'reports' || 'analytics' => AppTab.reportSales,
      'settings' => AppTab.settings,
      _ => AppTab.dashboard,
    };
  }

  static FeatureAccessRequirement requirementForRouteKey(String routeKey) {
    final normalized = routeKey.trim().toLowerCase();
    if (normalized.isEmpty) return unknownRoute;
    if (normalized == 'pos') return forTab(AppTab.pos);
    if (normalized == 'floor_plan') {
      return const FeatureAccessRequirement(
        label: 'Floor Management',
        anyOf: [FeatureKey('pos', 'floor_management')],
      );
    }
    if (normalized == 'qr_requests' ||
        normalized == 'qr_service_requests' ||
        normalized == 'request_bill' ||
        normalized == 'call_waiter') {
      return const FeatureAccessRequirement(
        label: 'QR Ordering',
        anyOf: [FeatureKey('pos', 'qr_ordering')],
      );
    }
    if (normalized == 'bulk_orders' || normalized == 'bulk_order') {
      return const FeatureAccessRequirement(
        label: 'Bulk Orders',
        anyOf: [FeatureKey('pos', 'bulk_orders')],
      );
    }
    if (normalized == 'table_reservations' ||
        normalized == 'reservations' ||
        normalized == 'reservation') {
      return const FeatureAccessRequirement(
        label: 'Table Reservations',
        anyOf: [FeatureKey('pos', 'table_reservations')],
      );
    }
    if (normalized == 'cash_register' || normalized == 'register') {
      return const FeatureAccessRequirement(
        label: 'Cash Register',
        anyOf: [FeatureKey('pos', 'cash_register')],
      );
    }
    if (normalized == 'delivery_orders') {
      return const FeatureAccessRequirement(
        label: 'Delivery Orders',
        anyOf: [FeatureKey('pos', 'delivery_orders')],
      );
    }
    if (normalized == 'split_billing') {
      return const FeatureAccessRequirement(
        label: 'Split Billing',
        anyOf: [FeatureKey('pos', 'split_billing')],
      );
    }
    if (normalized == 'stock' ||
        normalized == 'stock_management' ||
        normalized == 'stock_overview' ||
        normalized == 'stock_list' ||
        normalized == 'quick_stock_in' ||
        normalized == 'inventory_diagnostics' ||
        normalized == 'pos_inventory_diagnostics') {
      return const FeatureAccessRequirement(
        label: 'Stock Management',
        anyOf: [FeatureKey('inventory', 'stock_management')],
      );
    }
    if (normalized == 'expired_stock_writeoff' ||
        normalized == 'expired_stock_write_off') {
      return const FeatureAccessRequirement(
        label: 'Expired Stock Write-Off',
        anyOf: [
          FeatureKey('inventory', 'stock_management'),
          FeatureKey('inventory', 'waste_tracking'),
        ],
      );
    }
    if (normalized == 'ingredient_import' || normalized == 'add_ingredient') {
      return FeatureAccessRequirement(
        label: 'Ingredients',
        customAllows: _isIngredientsAllowed,
        customAllowsRaw: _isIngredientsAllowedRaw,
      );
    }
    if (normalized == 'waste') {
      return const FeatureAccessRequirement(
        label: 'Waste Tracking',
        anyOf: [FeatureKey('inventory', 'waste_tracking')],
      );
    }
    if (normalized == 'stocktake') {
      return const FeatureAccessRequirement(
        label: 'Stocktake',
        anyOf: [FeatureKey('inventory', 'stocktake')],
      );
    }
    if (normalized == 'actual_vs_theoretical' ||
        normalized == 'audit' ||
        normalized == 'inventory_audit') {
      return const FeatureAccessRequirement(
        label: 'Actual vs Theoretical',
        anyOf: [FeatureKey('inventory', 'actual_vs_theoretical')],
      );
    }
    if (normalized == 'global_stock' ||
        normalized == 'global_stock_visibility' ||
        normalized == 'network_stock' ||
        normalized == 'stock_network') {
      return const FeatureAccessRequirement(
        label: 'Global Stock Visibility',
        anyOf: [FeatureKey('inventory', 'global_stock_visibility')],
      );
    }
    if (normalized == 'menu_categories' ||
        normalized == 'categories' ||
        normalized == 'menu_management' ||
        normalized == 'inventory_menu_items' ||
        normalized == 'menu_items') {
      return const FeatureAccessRequirement(
        label: 'Menu Management',
        anyOf: [FeatureKey('settings', 'menu_management')],
      );
    }
    if (normalized == 'ingredients') {
      return FeatureAccessRequirement(
        label: 'Ingredients',
        customAllows: _isIngredientsAllowed,
        customAllowsRaw: _isIngredientsAllowedRaw,
      );
    }
    if (normalized == 'recipes') {
      return FeatureAccessRequirement(
        label: 'Recipes',
        customAllows: _isRecipesAllowed,
        customAllowsRaw: _isRecipesAllowedRaw,
      );
    }
    if (normalized == 'menu_inventory_integration' ||
        normalized == 'recipe_stock_control' ||
        normalized == 'recipe_based_stock_control') {
      return menuInventoryIntegration;
    }
    if (normalized == 'ai_reorder') {
      return const FeatureAccessRequirement(
        label: 'Smart Stock Analyzer',
        anyOf: [FeatureKey('ai', 'ai_reorder')],
      );
    }
    if (normalized == 'ai_trending') {
      return const FeatureAccessRequirement(
        label: 'AI Trending',
        anyOf: [FeatureKey('ai', 'ai_trending')],
      );
    }
    if (normalized == 'suppliers' ||
        normalized == 'supplier' ||
        normalized == 'supplier_prices') {
      return forTab(AppTab.suppliers);
    }
    if (normalized == 'coupons' || normalized == 'coupon') {
      return const FeatureAccessRequirement(
        label: 'Coupons',
        anyOf: [FeatureKey('promotions', 'coupons')],
      );
    }
    if (normalized == 'combo_meals') {
      return const FeatureAccessRequirement(
        label: 'Combo Meals',
        anyOf: [FeatureKey('promotions', 'combo_meals')],
      );
    }
    if (normalized == 'promo_sales') {
      return const FeatureAccessRequirement(
        label: 'Promo Sales',
        anyOf: [FeatureKey('promotions', 'promo_sales')],
      );
    }
    if (normalized == 'staff' || normalized == 'staff_management') {
      return forTab(AppTab.staffManagement);
    }
    if (normalized == 'settings') return forTab(AppTab.settings);

    final target = tabForRouteKey(normalized);
    if (target == AppTab.dashboard && normalized != 'dashboard') {
      return unknownRoute;
    }
    return forTab(target);
  }

  static bool canOpenRouteKey(
    AppFeatureService features,
    String routeKey, {
    required bool isDevAdmin,
  }) {
    if (isDevAdmin) return true;
    return requirementForRouteKey(routeKey).allowsOperational(features);
  }

  static FeatureAccessRequirement requirementForNotification({
    String routeKey = '',
    String category = '',
  }) {
    final normalizedRoute = routeKey.trim().toLowerCase();
    if (normalizedRoute.isNotEmpty) {
      return requirementForRouteKey(normalizedRoute);
    }

    return switch (category.trim().toLowerCase()) {
      'attendance' || 'hr' => forTab(AppTab.attendance),
      'orders' || 'order' => forTab(AppTab.orders),
      'pos' => forTab(AppTab.pos),
      'inventory' => forTab(AppTab.inventory),
      'central_kitchen' || 'ck' => forTab(AppTab.centralKitchen),
      'procurement' || 'purchase' || 'purchases' => forTab(AppTab.purchases),
      'suppliers' || 'supplier' => forTab(AppTab.suppliers),
      'finance' || 'expenses' || 'expense' => forTab(AppTab.expenses),
      'payroll' => forTab(AppTab.payroll),
      'promotions' || 'promotion' => forTab(AppTab.promotions),
      'delivery' || 'riders' || 'rider' => forTab(AppTab.riders),
      _ => unknownRoute,
    };
  }

  static bool canShowNotification(
    AppFeatureService features, {
    String routeKey = '',
    String category = '',
  }) =>
      requirementForNotification(routeKey: routeKey, category: category)
          .allowsOperational(features);

  static bool canShowNotificationRaw(
    Map<String, dynamic> rawFeatures, {
    String routeKey = '',
    String category = '',
  }) =>
      requirementForNotification(routeKey: routeKey, category: category)
          .allowsRawOperational(rawFeatures);

  static FeatureAccessRequirement requirementForInternalRoute(String name) =>
      requirementForRouteKey(name);

  static FeatureAccessRequirement requirementForSettingsSection(
    String section,
  ) {
    return switch (section.trim().toLowerCase()) {
      'timings' => const FeatureAccessRequirement(
          label: 'Timing Management',
          anyOf: [FeatureKey('settings', 'timing_management')],
        ),
      'history' => const FeatureAccessRequirement(
          label: 'Order History',
          anyOf: [FeatureKey('orders', 'order_history')],
        ),
      'branches' => const FeatureAccessRequirement(
          label: 'Branch Management',
          anyOf: [FeatureKey('settings', 'branch_management')],
        ),
      'aggregators' => const FeatureAccessRequirement(
          label: 'Aggregator Settings',
          anyOf: [FeatureKey('settings', 'aggregator_settings')],
        ),
      'promotions' => forTab(AppTab.promotions),
      'tables' => const FeatureAccessRequirement(
          label: 'Table Management',
          anyOf: [FeatureKey('settings', 'table_management')],
        ),
      'app_theme' => const FeatureAccessRequirement(
          label: 'Theme Settings',
          anyOf: [FeatureKey('settings', 'theme_settings')],
        ),
      'ingredients_recipes' => const FeatureAccessRequirement(
          label: 'Ingredients & Recipes',
          anyOf: [FeatureKey('settings', 'ingredients_recipes')],
        ),
      _ => unknownSettingsSection,
    };
  }

  static bool isPosSubFeatureAllowed(
    AppFeatureService features,
    String subFeature, {
    required bool isDevAdmin,
  }) {
    return FeatureAccessRequirement(
      label: subFeature.replaceAll('_', ' '),
      anyOf: [FeatureKey('pos', subFeature)],
    ).allowsOperational(features);
  }

  static FeatureAccessRequirement requirementForPosSubFeature(
    String subFeature, {
    String? label,
  }) {
    return FeatureAccessRequirement(
      label: label ?? _titleize(subFeature),
      anyOf: [FeatureKey('pos', subFeature)],
    );
  }

  static FeatureAccessRequirement requirementForScreenAction(
    ScreenAction action,
  ) {
    return switch (action) {
      ScreenAction.addStaff => forTab(AppTab.staffManagement),
      ScreenAction.addRider => forTab(AppTab.riders),
      ScreenAction.newPurchaseOrder => forTab(AppTab.purchases),
      ScreenAction.importSuppliers => forTab(AppTab.suppliers),
      ScreenAction.addSupplier => forTab(AppTab.suppliers),
      ScreenAction.quickStockIn => const FeatureAccessRequirement(
          label: 'Stock Management',
          anyOf: [FeatureKey('inventory', 'stock_management')],
        ),
      ScreenAction.newExpense => forTab(AppTab.expenses),
      ScreenAction.setBudgets => forTab(AppTab.expenses),
      ScreenAction.newTransfer => forTab(AppTab.centralKitchen),
      ScreenAction.runPayroll => forTab(AppTab.payroll),
      ScreenAction.savePayroll => forTab(AppTab.payroll),
      ScreenAction.exportPayroll => forTab(AppTab.payroll),
    };
  }

  static bool canRunScreenAction(
    AppFeatureService features,
    ScreenAction action, {
    required bool isDevAdmin,
  }) {
    return requirementForScreenAction(action).allowsOperational(features);
  }

  static bool canRunAction(
    AppFeatureService features,
    ScreenAction action, {
    required bool isDevAdmin,
  }) =>
      canRunScreenAction(features, action, isDevAdmin: isDevAdmin);

  static FeatureAccessRequirement requirementForDashboardTarget(AppTab tab) =>
      forTab(tab);

  static FeatureAccessRequirement requirementForStaffPermission(
    String permissionKey,
  ) {
    return switch (permissionKey.trim()) {
      Permissions.canViewDashboard => always,
      Permissions.canViewAnalytics ||
      Permissions.canManageAnalytics =>
        const FeatureAccessRequirement(
          label: 'Reports',
          anyOf: [
            FeatureKey('reports', 'sales_report'),
            FeatureKey('reports', 'finance_report'),
            FeatureKey('reports', 'operations_report'),
          ],
        ),
      Permissions.canManagePOS => forTab(AppTab.pos),
      Permissions.canViewKitchenDisplay => forTab(AppTab.kitchenDisplay),
      Permissions.canManageOrders => forTab(AppTab.orders),
      Permissions.canManageRiders => forTab(AppTab.riders),
      Permissions.canManageManualAssignment => forTab(AppTab.manualAssignment),
      Permissions.canManageInventory => forTab(AppTab.inventory),
      Permissions.canManageIngredients => FeatureAccessRequirement(
          label: 'Ingredients',
          customAllows: _isIngredientsAllowed,
          customAllowsRaw: _isIngredientsAllowedRaw,
        ),
      Permissions.canManagePurchases => const FeatureAccessRequirement(
          label: 'Procurement & Suppliers',
          anyOf: [
            FeatureKey('supply_chain', 'purchase_orders'),
            FeatureKey('supply_chain', 'suppliers'),
          ],
        ),
      Permissions.canMakePurchaseOrder => forTab(AppTab.purchases),
      Permissions.canManageWaste => const FeatureAccessRequirement(
          label: 'Waste Tracking',
          anyOf: [FeatureKey('inventory', 'waste_tracking')],
        ),
      Permissions.canManageExpenses => forTab(AppTab.expenses),
      Permissions.canManageWallet => const FeatureAccessRequirement(
          label: 'Wallet',
          anyOf: [FeatureKey('finance', 'wallet')],
        ),
      Permissions.canManageStaff => forTab(AppTab.staffManagement),
      Permissions.canManageAttendance => forTab(AppTab.attendance),
      Permissions.canManagePayroll => forTab(AppTab.payroll),
      Permissions.canManageSettings => forTab(AppTab.settings),
      Permissions.canManageCoupons => const FeatureAccessRequirement(
          label: 'Coupons',
          anyOf: [FeatureKey('promotions', 'coupons')],
        ),
      Permissions.canManagePromotions => forTab(AppTab.promotions),
      Permissions.canManageCustomerOutreach => forTab(AppTab.customerOutreach),
      Permissions.canManageCentralKitchen => forTab(AppTab.centralKitchen),
      _ => unknownStaffPermission,
    };
  }

  static bool canAssignStaffPermission(
    AppFeatureService features,
    String permissionKey, {
    required bool isDevAdmin,
  }) {
    return requirementForStaffPermission(permissionKey)
        .allowsOperational(features);
  }

  static bool canAssignStaffPermissionRaw(
    Map<String, dynamic> rawFeatures,
    String permissionKey, {
    bool isDevAdmin = false,
  }) {
    return requirementForStaffPermission(permissionKey)
        .allowsRawOperational(rawFeatures);
  }

  static FeatureAccessRequirement requirementForReportSection(String section) {
    return switch (section.trim().toLowerCase()) {
      'sales_summary' ||
      'order_details' ||
      'revenue_by_source' ||
      'aggregator_summary' ||
      'aggregator_commission' ||
      'aggregator_sales_history' ||
      'revenue_by_branch' ||
      'item_wise_sales' ||
      'customer_summary' =>
        forTab(AppTab.reportSales),
      'expense_summary' ||
      'cash_flow' ||
      'balance_sheet' ||
      'profit_margin' =>
        forTab(AppTab.reportFinance),
      'payroll_summary' => FeatureAccessRequirement(
          label: 'Payroll Report',
          customAllows: _payrollOperational,
          customAllowsRaw: _payrollOperationalRaw,
        ),
      'supplier_summary' => const FeatureAccessRequirement(
          label: 'Supplier Purchases Report',
          anyOf: [FeatureKey('reports', 'finance_report')],
        ),
      'inventory_stock' => const FeatureAccessRequirement(
          label: 'Inventory Stock Report',
          anyOf: [FeatureKey('reports', 'operations_report')],
        ),
      'staff_summary' => const FeatureAccessRequirement(
          label: 'Staff Report',
          anyOf: [FeatureKey('reports', 'operations_report')],
        ),
      'ck_transfers' => const FeatureAccessRequirement(
          label: 'Central Kitchen Transfers Report',
          anyOf: [FeatureKey('reports', 'operations_report')],
        ),
      'promotions_performance' => forTab(AppTab.promotions),
      _ => unknownReportSection,
    };
  }

  static Set<String> allowedReportSections(
    AppFeatureService features,
    Iterable<String> sections, {
    required bool isDevAdmin,
  }) {
    return sections
        .map((section) => section.trim().toLowerCase())
        .where((section) => section.isNotEmpty)
        .where((section) =>
            requirementForReportSection(section).allowsOperational(features))
        .toSet();
  }

  static Set<String> allowedReportSectionsRaw(
    Map<String, dynamic> rawFeatures,
    Iterable<String> sections, {
    bool isDevAdmin = false,
  }) {
    return sections
        .map((section) => section.trim().toLowerCase())
        .where((section) => section.isNotEmpty)
        .where((section) => requirementForReportSection(section)
            .allowsRawOperational(rawFeatures))
        .toSet();
  }

  static bool canExportAnyReport(
    AppFeatureService features, {
    required bool isDevAdmin,
  }) {
    return forTab(AppTab.reportSales).allowsOperational(features) ||
        forTab(AppTab.reportFinance).allowsOperational(features) ||
        forTab(AppTab.reportOperations).allowsOperational(features) ||
        requirementForReportSection('promotions_performance')
            .allowsOperational(features);
  }

  static bool canExportAnyReportRaw(
    Map<String, dynamic> rawFeatures, {
    bool isDevAdmin = false,
  }) {
    return forTab(AppTab.reportSales).allowsRawOperational(rawFeatures) ||
        forTab(AppTab.reportFinance).allowsRawOperational(rawFeatures) ||
        forTab(AppTab.reportOperations).allowsRawOperational(rawFeatures) ||
        requirementForReportSection('promotions_performance')
            .allowsRawOperational(rawFeatures);
  }

  static bool canExportSection(
    AppFeatureService features,
    String section, {
    required bool isDevAdmin,
  }) {
    return requirementForReportSection(section).allowsOperational(features);
  }

  static String unavailableMessage(FeatureAccessRequirement requirement) =>
      '${requirement.label} is not enabled for this tier.';

  static String _titleize(String value) {
    final words = value
        .replaceAll('_', ' ')
        .split(' ')
        .where((word) => word.trim().isNotEmpty)
        .map((word) => word[0].toUpperCase() + word.substring(1));
    return words.join(' ');
  }
}
