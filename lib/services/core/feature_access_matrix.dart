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
}

class FeatureAccessRequirement {
  final String label;
  final List<FeatureKey> anyOf;
  final bool Function(AppFeatureService features)? customAllows;
  final bool Function(Map<String, dynamic> rawFeatures)? customAllowsRaw;

  const FeatureAccessRequirement({
    required this.label,
    this.anyOf = const [],
    this.customAllows,
    this.customAllowsRaw,
  });

  bool allows(AppFeatureService features, {bool isDevAdmin = false}) {
    if (isDevAdmin) return true;
    final custom = customAllows;
    if (custom != null) return custom(features);
    if (anyOf.isEmpty) return true;
    return anyOf.any((key) => key.allows(features));
  }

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
}

class FeatureAccessMatrix {
  const FeatureAccessMatrix._();

  static const FeatureAccessRequirement always = FeatureAccessRequirement(
    label: 'Available',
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
      customAllows: (features) =>
          features.isEnabled('inventory') &&
          (features.isSubFeatureEnabled('inventory', 'stock_management') ||
              features.isSubFeatureEnabled('inventory', 'waste_tracking') ||
              features.isSubFeatureEnabled('inventory', 'stocktake') ||
              features.isSubFeatureEnabled(
                  'inventory', 'actual_vs_theoretical') ||
              features.isSubFeatureEnabled(
                  'inventory', 'global_stock_visibility') ||
              features.isSubFeatureEnabled('supply_chain', 'ingredients') ||
              features.isSubFeatureEnabled('supply_chain', 'recipes')),
      customAllowsRaw: (features) =>
          const FeatureKey('inventory').allowsRaw(features) &&
          (const FeatureKey('inventory', 'stock_management')
                  .allowsRaw(features) ||
              const FeatureKey('inventory', 'waste_tracking')
                  .allowsRaw(features) ||
              const FeatureKey('inventory', 'stocktake').allowsRaw(features) ||
              const FeatureKey('inventory', 'actual_vs_theoretical')
                  .allowsRaw(features) ||
              const FeatureKey('inventory', 'global_stock_visibility')
                  .allowsRaw(features) ||
              const FeatureKey('supply_chain', 'ingredients')
                  .allowsRaw(features) ||
              const FeatureKey('supply_chain', 'recipes').allowsRaw(features)),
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
    AppTab.payroll: const FeatureAccessRequirement(
      label: 'Payroll',
      anyOf: [FeatureKey('finance', 'payroll')],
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
    if (tab == AppTab.devControlPanel) return isDevAdmin;
    return forTab(tab).allows(features, isDevAdmin: isDevAdmin);
  }

  static AppTab tabForRouteKey(String routeKey) {
    final normalized = routeKey.trim().toLowerCase();
    return switch (normalized) {
      'manual_assignment' ||
      'rider_assignment' ||
      'assignments' =>
        AppTab.manualAssignment,
      'inventory' || 'inventory_menu_items' || 'menu_items' => AppTab.inventory,
      'central_kitchen' || 'stock_transfer' => AppTab.centralKitchen,
      'attendance' || 'hr' => AppTab.attendance,
      'orders' || 'order' => AppTab.orders,
      'procurement' ||
      'purchase_orders' ||
      'purchase_request' =>
        AppTab.purchases,
      'floor_plan' => AppTab.pos,
      'pos' => AppTab.pos,
      'kds' || 'kitchen_display' => AppTab.kitchenDisplay,
      'expenses' || 'expense' => AppTab.expenses,
      'payroll' => AppTab.payroll,
      'promotions' || 'promotion' => AppTab.promotions,
      'customer_outreach' || 'customers' => AppTab.customerOutreach,
      'reports' || 'analytics' => AppTab.reportSales,
      _ => AppTab.dashboard,
    };
  }

  static FeatureAccessRequirement requirementForRouteKey(String routeKey) {
    final normalized = routeKey.trim().toLowerCase();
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
    return forTab(tabForRouteKey(normalized));
  }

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
      _ => always,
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
    ).allows(features, isDevAdmin: isDevAdmin);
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
    return requirementForScreenAction(action)
        .allows(features, isDevAdmin: isDevAdmin);
  }

  static FeatureAccessRequirement requirementForDashboardTarget(AppTab tab) =>
      forTab(tab);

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
      'payroll_summary' => const FeatureAccessRequirement(
          label: 'Payroll Report',
          anyOf: [
            FeatureKey('reports', 'finance_report'),
            FeatureKey('finance', 'payroll'),
          ],
        ),
      'supplier_summary' => const FeatureAccessRequirement(
          label: 'Supplier Purchases Report',
          anyOf: [
            FeatureKey('reports', 'finance_report'),
            FeatureKey('supply_chain', 'purchase_orders'),
            FeatureKey('supply_chain', 'suppliers'),
          ],
        ),
      'inventory_stock' => const FeatureAccessRequirement(
          label: 'Inventory Stock Report',
          anyOf: [
            FeatureKey('reports', 'operations_report'),
            FeatureKey('inventory', 'stock_management'),
            FeatureKey('inventory', 'global_stock_visibility'),
          ],
        ),
      'staff_summary' => const FeatureAccessRequirement(
          label: 'Staff Report',
          anyOf: [
            FeatureKey('reports', 'operations_report'),
            FeatureKey('human_resources', 'staff_management'),
            FeatureKey('human_resources', 'attendance'),
          ],
        ),
      'ck_transfers' => const FeatureAccessRequirement(
          label: 'Central Kitchen Transfers Report',
          anyOf: [
            FeatureKey('reports', 'operations_report'),
            FeatureKey('inventory', 'central_kitchen'),
          ],
        ),
      'promotions_performance' => forTab(AppTab.promotions),
      _ => forTab(AppTab.reportSales),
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
        .where((section) => requirementForReportSection(section)
            .allows(features, isDevAdmin: isDevAdmin))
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
            .allowsRaw(rawFeatures, isDevAdmin: isDevAdmin))
        .toSet();
  }

  static bool canExportAnyReport(
    AppFeatureService features, {
    required bool isDevAdmin,
  }) {
    if (isDevAdmin) return true;
    return forTab(AppTab.reportSales).allows(features) ||
        forTab(AppTab.reportFinance).allows(features) ||
        forTab(AppTab.reportOperations).allows(features) ||
        forTab(AppTab.promotions).allows(features) ||
        forTab(AppTab.inventory).allows(features) ||
        forTab(AppTab.purchases).allows(features) ||
        forTab(AppTab.suppliers).allows(features) ||
        forTab(AppTab.staffManagement).allows(features) ||
        forTab(AppTab.attendance).allows(features);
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
