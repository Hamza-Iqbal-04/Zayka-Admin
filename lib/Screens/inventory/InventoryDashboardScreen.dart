import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../Models/IngredientModel.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/AppCachedImage.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/LargeScreenSafeSection.dart';
import '../../main.dart';
import '../../services/inventory/inventory_service.dart';
import '../../services/inventory/out_of_stock_resolver.dart';
import '../../services/inventory/inventory_branch_query_helper.dart';
import '../../services/export/csv_export_service.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/safe_firestore_value.dart';
import '../../utils/unit_utils.dart';
import '../management/MenuManagementWidgets.dart';
import '../purchases/CreatePurchaseOrderScreen.dart';
import '../large/DishEditScreenLarge.dart';
import 'IngredientStockListScreen.dart';
import 'StocktakeScreen.dart';
import 'WasteDashboardScreen.dart';
import 'WasteEntryScreenLarge.dart';
import '../../Widgets/IngredientFormSheet.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../settings/RecipesScreen.dart';
import '../../services/export/export_report_service.dart';
import '../../services/inventory/bulk_import_service.dart';
import 'bulk_upload_studio.dart';
import 'QuickStockInScreen.dart';
import '../../Widgets/Permissions.dart';

import 'GlobalStockVisibilityScreen.dart';
import 'ActualVsTheoreticalScreen.dart';
import 'components/expired_stock_review_panel.dart';
import '../../Widgets/ai/reorder_predictions_panel.dart';
import '../../Widgets/ai/trending_suggestions_panel.dart';
import '../../utils/currency_formatter.dart';
import '../../Widgets/AppScreenHeader.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/core/global_search_service.dart';
import '../../services/core/screen_action_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../Widgets/large_kpi_card.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../theme/app_theme_tokens.dart';
import '../../services/core/app_config_service.dart';

String? _firstInventoryBranch(Iterable<String> branchIds) {
  for (final id in branchIds) {
    final clean = id.trim();
    if (clean.isNotEmpty) return clean;
  }
  return null;
}

String _movementUnit(Map<String, dynamic> movement) {
  for (final key in const ['unit', 'ingredientUnit', 'stockUnit']) {
    final value = movement[key]?.toString().trim() ?? '';
    if (value.isNotEmpty) return value;
  }
  return '';
}

class _InventoryTabSpec {
  final String routeKey;
  final String label;
  final IconData icon;

  const _InventoryTabSpec({
    required this.routeKey,
    required this.label,
    required this.icon,
  });
}

class InventoryDashboardScreen extends StatefulWidget {
  const InventoryDashboardScreen({super.key});

  @override
  State<InventoryDashboardScreen> createState() =>
      _InventoryDashboardScreenState();
}

class _InventoryDashboardScreenState extends State<InventoryDashboardScreen>
    with TickerProviderStateMixin {
  late TabController _tabController;
  final TextEditingController _searchController = TextEditingController();
  bool _isImportingIngredients = false;
  bool _isExporting = false;
  List<_InventoryTabSpec> _visibleTabs = const [];
  String _tabSignature = '';
  String? _selectedTabKey;
  ScreenActionService? _screenActionService;
  static const String _inventoryChromeOwner = 'inventory_dashboard';

  List<_InventoryTabSpec> get _allTabs {
    final menuLabel = context.read<AppConfigService>().menuLabel;
    return [
      const _InventoryTabSpec(
        routeKey: 'stock_overview',
        label: 'Stock Overview',
        icon: Icons.dashboard_outlined,
      ),
      const _InventoryTabSpec(
        routeKey: 'network_stock',
        label: 'Network Stock',
        icon: Icons.public_outlined,
      ),
      const _InventoryTabSpec(
        routeKey: 'stock_list',
        label: 'Stock List',
        icon: Icons.inventory_2_outlined,
      ),
      const _InventoryTabSpec(
        routeKey: 'stocktake',
        label: 'Stocktake',
        icon: Icons.fact_check_outlined,
      ),
      const _InventoryTabSpec(
        routeKey: 'waste',
        label: 'Waste',
        icon: Icons.delete_sweep_outlined,
      ),
      const _InventoryTabSpec(
        routeKey: 'inventory_audit',
        label: 'Audit',
        icon: Icons.analytics_outlined,
      ),
      const _InventoryTabSpec(
        routeKey: 'menu_categories',
        label: 'Categories',
        icon: Icons.category_outlined,
      ),
      _InventoryTabSpec(
        routeKey: 'menu_items',
        label: menuLabel,
        icon: Icons.restaurant_menu_outlined,
      ),
      const _InventoryTabSpec(
        routeKey: 'recipes',
        label: 'Recipes',
        icon: Icons.menu_book_outlined,
      ),
      const _InventoryTabSpec(
        routeKey: 'ai_trending',
        label: 'Trending ✨',
        icon: Icons.auto_awesome_outlined,
      ),
    ];
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 1, vsync: this);
    _tabController.addListener(_onTabChanged);
  }

  @override
  void dispose() {
    _screenActionService?.clearInventoryTabs(_inventoryChromeOwner);
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _screenActionService ??= context.read<ScreenActionService>();
  }

  void _onTabChanged() {
    if (_visibleTabs.isNotEmpty && _tabController.index < _visibleTabs.length) {
      _selectedTabKey = _visibleTabs[_tabController.index].routeKey;
    }
    _publishInventoryChromeTabs(_visibleTabs);
    if (mounted) setState(() {});
  }

  List<String> get _tabLabels => _visibleTabs.map((tab) => tab.label).toList();

  List<IconData> get _tabIcons => _visibleTabs.map((tab) => tab.icon).toList();

  List<_InventoryTabSpec> _allowedTabs(AppFeatureService features) {
    return _allTabs
        .where((tab) => FeatureAccessMatrix.requirementForRouteKey(tab.routeKey)
            .allowsOperational(features))
        .toList(growable: false);
  }

  void _syncTabController(List<_InventoryTabSpec> tabs) {
    final signature = tabs.map((tab) => tab.routeKey).join('|');
    final length = tabs.isEmpty ? 1 : tabs.length;
    if (_tabSignature == signature && _tabController.length == length) {
      return;
    }
    final oldKey = _selectedTabKey;
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    final keyIndex =
        oldKey == null ? -1 : tabs.indexWhere((tab) => tab.routeKey == oldKey);
    final safeIndex = keyIndex >= 0 ? keyIndex : 0;
    _tabController = TabController(
      length: length,
      vsync: this,
      initialIndex: tabs.isEmpty ? 0 : safeIndex,
    );
    _tabController.addListener(_onTabChanged);
    _tabSignature = signature;
    _selectedTabKey = tabs.isEmpty ? null : tabs[safeIndex].routeKey;
  }

  void _publishInventoryChromeTabs(List<_InventoryTabSpec> tabs) {
    final service = _screenActionService;
    if (service == null) return;
    final selectedKey = tabs.isEmpty
        ? null
        : tabs[_tabController.index.clamp(0, tabs.length - 1).toInt()].routeKey;
    service.setInventoryTabs(
      owner: _inventoryChromeOwner,
      tabs: tabs
          .map(
            (tab) => ScreenChromeTab(
              key: tab.routeKey,
              label: tab.label,
              icon: tab.icon,
            ),
          )
          .toList(growable: false),
      selectedKey: selectedKey,
      onSelected: _selectInventoryChromeTab,
    );
  }

  void _selectInventoryChromeTab(String routeKey) {
    if (!mounted) return;
    _animateToTab(routeKey, _visibleTabs);
  }

  void _showSnackBar(
    String message, {
    Color backgroundColor = Colors.red,
  }) {
    if (!mounted) {
      return;
    }
    if (backgroundColor == Colors.red) {
      showAppErrorDialog(context, Exception(message));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: backgroundColor,
      ),
    );
  }

  Future<void> _handleBulkUpload(BuildContext context) async {
    if (_isImportingIngredients) {
      return;
    }

    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final branchIds = userScope.branchIds.isNotEmpty
        ? userScope.branchIds
        : branchFilter.getFilterBranchIds(userScope.branchIds);

    final branchNames = <String, String>{};
    for (final id in branchIds) {
      branchNames[id] = branchFilter.getBranchName(id);
    }

    setState(() => _isImportingIngredients = true);
    try {
      final result = await showBulkUploadStudio(
        context,
        service: BulkImportService(),
        availableBranchIds: userScope.branchIds,
        branchNames: branchNames,
      );
      if (result == null || !mounted) return;

      final summary = StringBuffer('Bulk import complete: ')
        ..write('${result.ingredientsCreated + result.ingredientsUpdated} ingredients, ')
        ..write('${result.recipesCreated + result.recipesUpdated} recipes, ')
        ..write('${result.menuItemsCreated + result.menuItemsUpdated} menu items');
      if (result.imagesUploaded > 0) {
        summary.write(', ${result.imagesUploaded} images uploaded');
      }
      _showSnackBar(summary.toString(), backgroundColor: Colors.green);
    } catch (error, stackTrace) {
      debugPrint('Bulk import failed: $error\n$stackTrace');
      _showSnackBar(
        'Bulk import could not start. Check the file and try again.',
      );
    } finally {
      if (mounted) {
        setState(() => _isImportingIngredients = false);
      }
    }
  }

  Future<void> _handleInventoryExport(BuildContext context) async {
    if (_isExporting) return;
    _isExporting = true;
    try {
      final requirement =
          FeatureAccessMatrix.requirementForReportSection('inventory_stock');
      if (!requirement.allowsOperational(context.read<AppFeatureService>())) {
        _showSnackBar(FeatureAccessMatrix.unavailableMessage(requirement));
        return;
      }
      final selectedFormat = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text(
            'Export Inventory',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.table_view, color: Colors.green),
                title: const Text('CSV Format'),
                onTap: () => Navigator.pop(ctx, 'csv'),
              ),
              ListTile(
                leading: const Icon(Icons.table_chart, color: Colors.blue),
                title: const Text('Excel Format'),
                onTap: () => Navigator.pop(ctx, 'excel'),
              ),
              ListTile(
                leading: const Icon(Icons.picture_as_pdf, color: Colors.red),
                title: const Text('PDF Format'),
                onTap: () => Navigator.pop(ctx, 'pdf'),
              ),
            ],
          ),
        ),
      );

      if (selectedFormat == null) return;
      if (!context.mounted) return;

      final userScope = context.read<UserScopeService>();
      final branchFilter = context.read<BranchFilterService>();
      final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);

      if (branchIds.isEmpty) {
        _showSnackBar('Select at least one branch before exporting inventory.');
        return;
      }

      final range = DateTimeRange(
        start: DateTime.now().subtract(const Duration(days: 30)),
        end: DateTime.now(),
      );

      if (selectedFormat == 'csv') {
        if (branchIds.length != 1) {
          _showSnackBar(
            'CSV inventory export works on one branch at a time. Please select a single branch.',
            backgroundColor: Colors.orange,
          );
          return;
        }

        final ingredients = await InventoryService().getIngredients(
          branchIds,
          isSuperAdmin: userScope.isSuperAdmin,
        );
        if (ingredients.isEmpty) {
          _showSnackBar(
            'No inventory items available to export.',
            backgroundColor: Colors.orange,
          );
          return;
        }

        final exportBranchId = _firstInventoryBranch(branchIds);
        if (exportBranchId == null) {
          _showSnackBar(
            'Select a branch before exporting inventory stock.',
            backgroundColor: Colors.orange,
          );
          return;
        }

        if (!context.mounted) return;
        await CsvExportService.exportInventoryStockFromData(
          context,
          ingredients,
          branchId: exportBranchId,
        );
        return;
      }

      _showSnackBar(
        'Generating ${selectedFormat.toUpperCase()} report...',
        backgroundColor: const Color(0xFF4A148C),
      );
      if (!context.mounted) return;
      await ExportReportService.generateReport(
        context: context,
        dateRange: range,
        format: selectedFormat,
        selectedSections: {'inventory_stock'},
        branchIds: branchIds,
        branchFilter: branchFilter,
        userScope: userScope,
      );
    } catch (e) {
      _showSnackBar('Inventory export failed. Please try again.');
    } finally {
      _isExporting = false;
    }
  }

  void _openAddIngredientForm(BuildContext context) {
    final requirement = FeatureAccessMatrix.requirementForRouteKey(
      'add_ingredient',
    );
    if (!requirement.allowsOperational(context.read<AppFeatureService>())) {
      _showSnackBar(FeatureAccessMatrix.unavailableMessage(requirement));
      return;
    }
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    if (!userScope.can(Permissions.canManageIngredients)) {
      _showSnackBar('You do not have permission to manage ingredients.');
      return;
    }
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final effectiveBranchIds =
        branchIds.isNotEmpty ? branchIds : userScope.branchIds;

    if (effectiveBranchIds.isEmpty) {
      _showSnackBar('Select at least one branch before adding an ingredient.');
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => IngredientFormSheet(
        existing: null,
        branchIds: effectiveBranchIds,
        service: IngredientService(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final searchService = context.watch<GlobalSearchService>();
    final actionService = context.watch<ScreenActionService>();
    final featureSnapshot = context.select<
        AppFeatureService,
        ({
          String signature,
          AppFeatureService service,
        })>((features) => (
          signature: features.accessSignature,
          service: features,
        ));
    final featureService = featureSnapshot.service;
    final aiReorderEnabled = FeatureAccessMatrix.requirementForRouteKey(
      'ai_reorder',
    ).allowsOperational(featureService);
    final canWriteOffExpired = FeatureAccessMatrix.requirementForRouteKey(
      'expired_stock_writeoff',
    ).allowsOperational(featureService);
    final visibleTabs = _allowedTabs(featureService);
    _visibleTabs = visibleTabs;
    _syncTabController(visibleTabs);
    final currentSearchQuery = searchService.query;

    // Handle AppBar actions
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _publishInventoryChromeTabs(visibleTabs);
      if (actionService.pendingAction == ScreenAction.quickStockIn) {
        actionService.clearAction();
        final requirement = FeatureAccessMatrix.requirementForScreenAction(
          ScreenAction.quickStockIn,
        );
        if (!requirement.allowsOperational(featureService)) {
          _showSnackBar(FeatureAccessMatrix.unavailableMessage(requirement));
          return;
        }
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const QuickStockInScreen()),
        );
      }
    });

    final isMobile = ResponsiveHelper.isMobile(context);
    final showBodyInventorySwitcher = !isMobile && visibleTabs.length > 3;

    return ColoredBox(
      color: context.appColors.pageBackground,
      child: visibleTabs.isEmpty
          ? _buildFeatureUnavailableState(
              'Inventory is not enabled for this tier.',
            )
          : Column(
              children: [
                if (isMobile)
                  QoreMobileTabBar(
                    controller: _tabController,
                    isScrollable: true,
                    margin: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                    tabs: List.generate(
                      visibleTabs.length,
                      (i) => Tab(
                        icon: Icon(visibleTabs[i].icon, size: 18),
                        text: visibleTabs[i].label,
                      ),
                    ),
                  )
                else if (showBodyInventorySwitcher)
                  _buildLargeInventorySwitcher(visibleTabs),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: visibleTabs
                        .map(
                          (tab) => _buildInventoryTab(
                            tab,
                            currentSearchQuery,
                            aiReorderEnabled,
                            canWriteOffExpired,
                            visibleTabs,
                          ),
                        )
                        .toList(),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildLargeInventorySwitcher(List<_InventoryTabSpec> tabs) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    final selectedIndex = tabs.isEmpty
        ? 0
        : _tabController.index.clamp(0, tabs.length - 1).toInt();
    final compact = ResponsiveHelper.isCompactWithinLarge(context);

    return Container(
      width: double.infinity,
      margin: EdgeInsets.fromLTRB(
        compact ? 14 : 24,
        compact ? 10 : 18,
        compact ? 14 : 24,
        compact ? 8 : 12,
      ),
      padding: EdgeInsets.all(compact ? 6 : 8),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(compact ? 14 : 18),
        border: Border.all(color: colors.border),
      ),
      child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: List.generate(tabs.length, (i) {
                  final tab = tabs[i];
                  final selected = selectedIndex == i;
                  final foreground = selected ? Colors.white : colors.textSecondary;
                  final background = selected ? colors.primary : Colors.transparent;

                  return Padding(
                    padding: EdgeInsets.only(
                      right: i == tabs.length - 1 ? 0 : (compact ? 6 : 8),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () => _tabController.animateTo(i),
                        borderRadius: BorderRadius.circular(compact ? 11 : 14),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOutCubic,
                          constraints: BoxConstraints(
                            minHeight: compact ? 38 : 46,
                          ),
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 12 : 16,
                            vertical: compact ? 7 : 11,
                          ),
                          decoration: BoxDecoration(
                            color: background,
                            borderRadius:
                                BorderRadius.circular(compact ? 11 : 14),
                            border: Border.all(
                              color: selected
                                  ? colors.primary
                                  : colors.border.withValues(alpha: 0.8),
                            ),
                            boxShadow:
                                selected ? colors.panelShadow(blur: 12, y: 4) : null,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                tab.icon,
                                size: compact ? 16 : 18,
                                color: foreground,
                              ),
                              SizedBox(width: compact ? 6 : 8),
                              Text(
                                tab.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.outfit(
                                  fontSize: compact ? 13 : 14,
                                  fontWeight:
                                      selected ? FontWeight.w800 : FontWeight.w700,
                                  color: foreground,
                                  letterSpacing: 0,
                                  textStyle: theme.textTheme.labelLarge,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ),
    );
  }

  Widget _buildInventoryTab(
    _InventoryTabSpec tab,
    String currentSearchQuery,
    bool aiReorderEnabled,
    bool canWriteOffExpired,
    List<_InventoryTabSpec> visibleTabs,
  ) {
    switch (tab.routeKey) {
      case 'stock_overview':
        return _StockOverviewTab(
          showAiReorder: aiReorderEnabled,
          showExpiredWriteOff: canWriteOffExpired,
          onGoStockList: () => _animateToTab('stock_list', visibleTabs),
          onGoStocktake: () => _animateToTab('stocktake', visibleTabs),
          onGoWaste: () => _animateToTab('waste', visibleTabs),
        );
      case 'network_stock':
        return const GlobalStockVisibilityScreen();
      case 'stock_list':
        return const IngredientStockListScreen();
      case 'stocktake':
        return const StocktakeScreen();
      case 'waste':
        return const WasteDashboardScreen();
      case 'inventory_audit':
        return const ActualVsTheoreticalScreen();
      case 'menu_categories':
        return _CategoriesManagementTab(searchQuery: currentSearchQuery);
      case 'menu_items':
        return _MenuItemsManagementTab(searchQuery: currentSearchQuery);
      case 'recipes':
        return const RecipesScreen();
      case 'ai_trending':
        return const TrendingSuggestionsPanel();
    }
    return _buildFeatureUnavailableState(
      '${tab.label} is not enabled for this tier.',
    );
  }

  void _animateToTab(String routeKey, List<_InventoryTabSpec> tabs) {
    final index = tabs.indexWhere((tab) => tab.routeKey == routeKey);
    if (index >= 0 && index < _tabController.length) {
      _tabController.animateTo(index);
    }
  }

  Widget _buildFeatureUnavailableState(String message) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 460),
        margin: EdgeInsets.all(compact ? 16 : 24),
        padding: EdgeInsets.all(compact ? 20 : 28),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF202124) : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Theme.of(context).dividerColor),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(isDark ? 0.25 : 0.06),
              blurRadius: 28,
              offset: const Offset(0, 14),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lock_outline_rounded,
              size: 40,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).textTheme.bodyLarge?.color,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Enable the feature in App Control to use this workspace.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.color
                    ?.withOpacity(0.65),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(
      int idx, bool isCategoryTab, bool isMenuTab, bool isRecipeTab) {
    final featureService = context.watch<AppFeatureService>();
    final canQuickStockIn = FeatureAccessMatrix.requirementForScreenAction(
      ScreenAction.quickStockIn,
    ).allowsOperational(featureService);
    final canManageIngredients = FeatureAccessMatrix.requirementForRouteKey(
      'add_ingredient',
    ).allowsOperational(featureService);
    final userScope = context.watch<UserScopeService>();
    final hasIngredientsPermission = userScope.can(Permissions.canManageIngredients);

    return AppScreenHeader(
      title: 'Inventory Management',
      subtitle: 'Track stock levels, manage waste, and monitor categories.',
      actions: [
        if (canQuickStockIn)
          AppHeaderButton(
            icon: Icons.qr_code_scanner,
            label: 'Quick Stock-In',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const QuickStockInScreen()),
            ),
          ),
        AppHeaderButton(
          icon: Icons.cloud_upload_rounded,
          label: 'Bulk Upload',
          onTap: () => _handleBulkUpload(context),
        ),
        AppHeaderButton(
          icon: Icons.download_rounded,
          label: 'Export',
          onTap: () => _handleInventoryExport(context),
        ),
        if (idx == 3)
          AppHeaderButton(
            icon: Icons.add_rounded,
            label: 'Add Ingredient',
            filled: true,
            onTap: () => _openAddIngredientForm(context),
          ),
        if (isCategoryTab || isMenuTab)
          AppHeaderButton(
            icon: Icons.add_rounded,
            label: isCategoryTab ? 'Add Category' : 'Add Item',
            filled: true,
            onTap: () {
              if (isCategoryTab) {
                showDialog(
                  context: context,
                  builder: (_) => const CategoryDialog(),
                );
              } else {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const DishEditScreenLarge(),
                  ),
                );
              }
            },
          ),
      ],
      bottomContent: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: List.generate(_tabLabels.length, (i) {
              final selected = _tabController.index == i;
              return Padding(
                padding:
                    EdgeInsets.only(right: i == _tabLabels.length - 1 ? 0 : 12),
                child: InkWell(
                  onTap: () => _tabController.animateTo(i),
                  borderRadius: BorderRadius.circular(12),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 250),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 10),
                    decoration: BoxDecoration(
                      color: selected
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context)
                              .colorScheme
                              .primary
                              .withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: selected
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context)
                                .colorScheme
                                .primary
                                .withOpacity(0.2),
                        width: 1.2,
                      ),
                      boxShadow: selected
                          ? [
                              BoxShadow(
                                color: Theme.of(context)
                                    .colorScheme
                                    .primary
                                    .withOpacity(0.2),
                                blurRadius: 8,
                                offset: const Offset(0, 4),
                              )
                            ]
                          : [],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _tabIcons[i],
                          size: 16,
                          color: selected
                              ? Colors.white
                              : Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _tabLabels[i],
                          style: GoogleFonts.outfit(
                            fontSize: 13,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w600,
                            color: selected
                                ? Colors.white
                                : Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }


}

// ═══════════════════════════════════════════════════════════════════════════
// STOCK OVERVIEW TAB
// ═══════════════════════════════════════════════════════════════════════════
class _StockOverviewTab extends StatefulWidget {
  final bool showAiReorder;
  final bool showExpiredWriteOff;
  final VoidCallback onGoStockList;
  final VoidCallback onGoStocktake;
  final VoidCallback onGoWaste;

  const _StockOverviewTab({
    required this.showAiReorder,
    required this.showExpiredWriteOff,
    required this.onGoStockList,
    required this.onGoStocktake,
    required this.onGoWaste,
  });

  @override
  State<_StockOverviewTab> createState() => _StockOverviewTabState();
}

class _StockOverviewTabState extends State<_StockOverviewTab>
    with AutomaticKeepAliveClientMixin {
  late final InventoryService _service;
  bool _serviceInitialized = false;
  int _rangeDays = 7;
  final ScrollController _scrollController = ScrollController();
  Stream<List<IngredientModel>>? _ingredientsStream;
  Stream<List<Map<String, dynamic>>>? _movementsStream;
  String _overviewStreamKey = '';

  void _ensureOverviewStreams(List<String> branchIds, bool isSuperAdmin) {
    final sorted = List<String>.from(branchIds)..sort();
    final key = '${sorted.join('|')}::$isSuperAdmin';
    if (_ingredientsStream != null &&
        _movementsStream != null &&
        _overviewStreamKey == key) {
      return;
    }
    _overviewStreamKey = key;
    _ingredientsStream = _service.streamIngredients(
      branchIds,
      isSuperAdmin: isSuperAdmin,
    );
    _movementsStream = _service.streamRecentMovements(
      branchIds,
      limit: 500,
      isSuperAdmin: isSuperAdmin,
    );
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _service = Provider.of<InventoryService>(context, listen: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final featureSnapshot = context.select<
        AppFeatureService,
        ({
          String signature,
          AppFeatureService service,
        })>((features) => (
          signature: features.accessSignature,
          service: features,
        ));
    final features = featureSnapshot.service;
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final canLogWaste = FeatureAccessMatrix.requirementForRouteKey('waste')
        .allowsOperational(features);
    final canCreatePurchaseOrder =
        FeatureAccessMatrix.requirementForScreenAction(
      ScreenAction.newPurchaseOrder,
    ).allowsOperational(features);
    final canRunStocktake =
        FeatureAccessMatrix.requirementForRouteKey('stocktake')
            .allowsOperational(features);

    _ensureOverviewStreams(branchIds, userScope.isSuperAdmin);
    return StreamBuilder<List<IngredientModel>>(
      stream: _ingredientsStream,
      builder: (context, ingSnap) {
        if (branchIds.isEmpty && !userScope.isSuperAdmin) {
          return _buildNoBranchState(
            'Select at least one branch to view inventory insights.',
          );
        }
        if (ingSnap.connectionState == ConnectionState.waiting) {
          return const QoreAnalyticsSkeleton();
        }
        if (ingSnap.hasError) {
          return LargeScreenErrorState(
            title: 'Stock overview could not load',
            message:
                'Inventory insights are temporarily unavailable. Refresh Inventory and try again.',
            source: 'InventoryDashboardScreen.stockOverview.ingredients',
            error: ingSnap.error,
            compact: true,
          );
        }
        return _safeStockSection(
          source: 'InventoryDashboardScreen.stockOverview.ingredientsData',
          title: 'Stock overview could not refresh',
          childBuilder: () {
            final items = ingSnap.data ?? [];
            final totalValue = items.fold<double>(
              0,
              (total, i) =>
                  total + (i.getUsableStockForBranches(branchIds) * i.costPerUnit),
            );
            final lowCount =
                items.where((i) => i.isLowStockInAnyBranch(branchIds)).length;
            final outCount =
                items.where((i) => i.isOutOfStockInAnyBranch(branchIds)).length;
            final expiringCount = items
                .where((i) =>
                    i.isExpiringSoonForBranches(branchIds) ||
                    i.isExpiredForBranches(branchIds))
                .length;

            return StreamBuilder<List<Map<String, dynamic>>>(
              stream: _movementsStream,
              builder: (context, movSnap) {
                return _safeStockSection(
                  source: 'InventoryDashboardScreen.stockOverview.movementData',
                  title: 'Stock movement summary could not refresh',
                  childBuilder: () {
                    final movements = movSnap.data ?? [];
                    final now = DateTime.now();
                    final from = now.subtract(
                        Duration(days: _rangeDays == 1 ? 1 : _rangeDays));
                    var malformedMovementCount = 0;
                    final ranged = movements.where((m) {
                      final dt = _movementDate(m['createdAt']);
                      if (dt == null) {
                        if (m['createdAt'] != null) malformedMovementCount++;
                        return false;
                      }
                      return !dt.isBefore(from);
                    }).toList();
                    final movementStreamFailed = movSnap.hasError;
                    final received = ranged.where((m) {
                      final t = (m['movementType'] ?? '').toString();
                      final isInTransit = m['isInTransit'] == true;
                      return !isInTransit && (t == 'receiving' || t == 'transfer_in' || t == 'dish_transfer_in');
                    }).length;
                    final deducted = ranged.where((m) {
                      final t = (m['movementType'] ?? '').toString();
                      return t == 'order_deduction' || t == 'waste' || t == 'transfer_out' || t == 'dish_transfer_out';
                    }).length;
                    final adjusted = ranged
                        .where((m) => m['movementType'] == 'manual_adjustment')
                        .length;
                    final quickActions = <Widget>[
                      if (canLogWaste)
                        _actionButton(
                          icon: Icons.delete_sweep_outlined,
                          label: 'Log Waste',
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const WasteEntryScreenLarge(),
                            ),
                          ),
                        ),
                      if (canCreatePurchaseOrder)
                        _actionButton(
                          icon: Icons.shopping_cart_outlined,
                          label: 'Purchase Order',
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const CreatePurchaseOrderScreen(),
                            ),
                          ),
                        ),
                      if (canRunStocktake)
                        _actionButton(
                          icon: Icons.fact_check_outlined,
                          label: 'Stocktake',
                          onTap: widget.onGoStocktake,
                        ),
                    ];

                    final compactOverview =
                        ResponsiveHelper.isCompactWithinLarge(context);
                    return ListView(
                      key: const PageStorageKey<String>('stock_overview_list'),
                      controller: _scrollController,
                      padding: EdgeInsets.all(compactOverview ? 16 : 24),
                      children: [
                        // ─── KPI Stats ─────────────────────────────────
                        _safeStockSection(
                          source: 'InventoryDashboardScreen.stockOverview.kpis',
                          title: 'Stock KPIs could not refresh',
                          childBuilder: () => _kpiGrid(
                            totalItems: items.length,
                            totalValue: totalValue,
                            lowCount: lowCount,
                            outCount: outCount,
                            expiringCount: expiringCount,
                            onTapLow: widget.onGoStockList,
                            onTapOut: widget.onGoStockList,
                            onTapExpiring: widget.onGoStockList,
                          ),
                        ),
                        if (widget.showExpiredWriteOff) ...[
                          SizedBox(height: compactOverview ? 14 : 18),
                          _safeStockSection(
                            source:
                                'InventoryDashboardScreen.stockOverview.expiryReview',
                            title: 'Expiry review could not refresh',
                            childBuilder: () => ExpiredStockReviewPanel(
                              branchIds: branchIds,
                              userScope: userScope,
                              maxRows: 4,
                            ),
                          ),
                        ],
                        SizedBox(height: compactOverview ? 16 : 24),
                        // ─── AI Reorder + Stock Movement Side-by-Side ──
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final isStacked = constraints.maxWidth < 880;
                            final reorderCard = widget.showAiReorder
                                ? _safeStockSection(
                                    source:
                                        'InventoryDashboardScreen.stockOverview.aiReorder',
                                    title: 'Stock analyzer could not refresh',
                                    childBuilder: () => ConstrainedBox(
                                      constraints:
                                          const BoxConstraints(maxHeight: 580),
                                      child: _card(
                                        title:
                                            'Smart Stock & Reorder Analyzer',
                                        fillContent: true,
                                        trailing: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 4),
                                          decoration: BoxDecoration(
                                            gradient: LinearGradient(
                                              colors: [
                                                Theme.of(context)
                                                    .colorScheme
                                                    .primary
                                                    .withOpacity(0.8),
                                                Theme.of(context)
                                                    .colorScheme
                                                    .primary,
                                              ],
                                            ),
                                            borderRadius:
                                                BorderRadius.circular(20),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: const [
                                              Icon(Icons.speed_rounded,
                                                  color: Colors.white,
                                                  size: 12),
                                              SizedBox(width: 4),
                                              Text('Live Stock Monitor',
                                                  style: TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w600)),
                                            ],
                                          ),
                                        ),
                                        child:
                                            const ReorderPredictionsPanel(),
                                      ),
                                    ),
                                  )
                                : null;

                            final movementCard = _safeStockSection(
                              source:
                                  'InventoryDashboardScreen.stockOverview.movementSummary',
                              title:
                                  'Stock movement summary could not refresh',
                              childBuilder: () =>
                                  _buildMovementSummaryCard(
                                context: context,
                                ranged: ranged,
                                movements: movements,
                                movementStreamFailed:
                                    movementStreamFailed,
                                malformedMovementCount:
                                    malformedMovementCount,
                                received: received,
                                deducted: deducted,
                                adjusted: adjusted,
                              ),
                            );

                            if (isStacked) {
                              return Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.stretch,
                                children: [
                                  if (reorderCard != null) ...[
                                    reorderCard,
                                    const SizedBox(height: 20),
                                  ],
                                  movementCard,
                                ],
                              );
                            }

                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (reorderCard != null) ...[
                                  Expanded(flex: 3, child: reorderCard),
                                  const SizedBox(width: 20),
                                ],
                                Expanded(
                                  flex: widget.showAiReorder ? 2 : 1,
                                  child: movementCard,
                                ),
                              ],
                            );
                          },
                        ),
                        if (quickActions.isNotEmpty) ...[
                          const SizedBox(height: 20),
                          // ─── Quick Actions ─────────────────────────────
                          _safeStockSection(
                            source:
                                'InventoryDashboardScreen.stockOverview.quickActions',
                            title: 'Quick actions could not refresh',
                            childBuilder: () => _card(
                              title: 'Quick Actions',
                              child: Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                children: quickActions,
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _safeStockSection({
    required String source,
    required String title,
    required Widget Function() childBuilder,
  }) {
    return LargeScreenSafeSection(
      source: source,
      title: title,
      message:
          'This stock overview section could not update safely. Refresh Inventory to try again.',
      childBuilder: childBuilder,
    );
  }

  Widget _buildMovementSummaryCard({
    required BuildContext context,
    required List<Map<String, dynamic>> ranged,
    required List<Map<String, dynamic>> movements,
    required bool movementStreamFailed,
    required int malformedMovementCount,
    required int received,
    required int deducted,
    required int adjusted,
  }) {
    return SizedBox(
      height: 580,
      child: GestureDetector(
        onTap: () => _showMovementHistoryDialog(context, ranged),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: _card(
            title: 'Stock Movement Summary',
            trailing: Icon(Icons.open_in_new,
                size: 14,
                color: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.color
                    ?.withOpacity(0.6)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (movementStreamFailed) ...[
                  _inlineInventoryNotice(
                    'Stock movement activity could not refresh. KPIs are still available.',
                    Colors.orange,
                  ),
                  const SizedBox(height: 12),
                ] else if (malformedMovementCount > 0) ...[
                  _inlineInventoryNotice(
                    '$malformedMovementCount movement ${malformedMovementCount == 1 ? 'row was' : 'rows were'} skipped because the timestamp was invalid.',
                    Colors.orange,
                  ),
                  const SizedBox(height: 12),
                ],
                Row(
                  children: [
                    Expanded(child: _rangeChip('Today', 1)),
                    const SizedBox(width: 8),
                    Expanded(child: _rangeChip('7 Days', 7)),
                    const SizedBox(width: 8),
                    Expanded(child: _rangeChip('30 Days', 30)),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                        child: _countTile('Received', received, Colors.green)),
                    const SizedBox(width: 10),
                    Expanded(
                        child: _countTile('Deducted', deducted, Colors.red)),
                    const SizedBox(width: 10),
                    Expanded(
                        child: _countTile('Adjusted', adjusted, Colors.orange)),
                  ],
                ),
                if (ranged.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Divider(color: Theme.of(context).dividerColor, height: 1),
                  const SizedBox(height: 12),
                  Text(
                    'Recent Activity',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.color
                          ?.withOpacity(0.6),
                      letterSpacing: 0.4,
                    ),
                  ),
                  const SizedBox(height: 10),
                  ...ranged.take(5).map((m) {
                    final qty = SafeFirestoreValue.number(m['quantity']);
                    final isPositive = qty >= 0;
                    final name = SafeFirestoreValue.text(m['ingredientName']);
                    final unit = _movementUnit(m);
                    final type = SafeFirestoreValue.text(m['movementType'])
                        .replaceAll('_', ' ');
                    final source = m['sourceBranch'] ??
                        m['supplierName'] ??
                        m['reference'] ??
                        m['notes'];
                    final sourceText =
                        source != null && source.toString().isNotEmpty
                            ? ' • $source'
                            : '';
                    final dt = _movementDate(m['createdAt']);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        children: [
                          Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: (isPositive ? Colors.green : Colors.red)
                                  .withOpacity(0.1),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(
                              isPositive
                                  ? Icons.add_rounded
                                  : Icons.remove_rounded,
                              size: 14,
                              color: isPositive
                                  ? Colors.green.shade600
                                  : Colors.red.shade600,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name.isEmpty ? 'Inventory movement' : name,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Theme.of(context)
                                        .textTheme
                                        .bodyLarge
                                        ?.color,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  '${type.isEmpty ? 'movement' : type}$sourceText',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.color
                                        ?.withOpacity(0.6),
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                UnitUtils.formatQuantity(qty, unit,
                                    signed: true),
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: isPositive
                                      ? Colors.green.shade600
                                      : Colors.red.shade600,
                                ),
                              ),
                              if (dt != null)
                                Text(
                                  dt.toLocal().toString().split(' ').first,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.color
                                        ?.withOpacity(0.6),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _actionButton(
      {required IconData icon,
      required String label,
      required VoidCallback onTap}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primary = Theme.of(context).colorScheme.primary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isDark
                  ? const Color(0xFF3C4043).withOpacity(0.15)
                  : Colors.black.withOpacity(0.06),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: primary),
              const SizedBox(width: 10),
              Text(label,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).textTheme.bodyLarge?.color)),
            ],
          ),
        ),
      ),
    );
  }

  DateTime? _movementDate(dynamic raw) {
    return SafeFirestoreValue.timestamp(raw);
  }

  Widget _inlineInventoryNotice(String message, Color color) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.24)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, color: color, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNoBranchState(String message) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: [
            BoxShadow(
              color: isDark
                  ? Colors.black.withOpacity(0.25)
                  : Colors.black.withOpacity(0.06),
              blurRadius: 32,
              spreadRadius: -4,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.account_tree_outlined,
              size: 34,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).textTheme.bodyLarge?.color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rangeChip(String label, int days) {
    final selected = _rangeDays == days;
    return GestureDetector(
      onTap: () => setState(() => _rangeDays = days),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? Theme.of(context).colorScheme.primary.withOpacity(0.15)
              : Theme.of(context).scaffoldBackgroundColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.primary.withOpacity(0.4)
                : Theme.of(context).dividerColor,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              color: selected
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.color
                      ?.withOpacity(0.6),
              fontWeight: selected ? FontWeight.bold : FontWeight.w500,
              fontSize: 12,
            ),
          ),
        ),
      ),
    );
  }

  Widget _countTile(String label, int value, Color color) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Column(
        children: [
          Text(
            value.toString(),
            style: TextStyle(
                color: color,
                fontWeight: FontWeight.w900,
                fontSize: 28,
                letterSpacing: -1.0),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.color
                  ?.withOpacity(0.6),
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _kpiGrid({
    required int totalItems,
    required double totalValue,
    required int lowCount,
    required int outCount,
    required int expiringCount,
    required VoidCallback onTapLow,
    required VoidCallback onTapOut,
    required VoidCallback onTapExpiring,
  }) {
    final colors = context.appColors;
    final appText =
        Theme.of(context).textTheme.bodyLarge?.color ?? colors.textPrimary;
    final appTextVariant = Theme.of(context).hintColor;

    final maxItems = totalItems > 0 ? (totalItems * 1.25) : 100.0;
    final maxValue = totalValue > 0 ? (totalValue * 1.5) : 10000.0;
    final totalItemsDenom = maxItems > 0 ? maxItems : 1.0;
    final totalValueDenom = maxValue > 0 ? maxValue : 1.0;
    final outDenom = totalItems > 0 ? totalItems.toDouble() : 1.0;
    final lowDenom = totalItems > 0 ? totalItems.toDouble() : 1.0;
    final expiringDenom = totalItems > 0 ? totalItems.toDouble() : 1.0;

    return LargeKpiGrid(
      forceSingleLine: !ResponsiveHelper.isCompactWithinLarge(context),
      cardBg: colors.surface,
      glassBorder: colors.border,
      premiumShadow: colors.panelShadow(blur: 32, y: 12),
      appTextVariant: appTextVariant,
      appText: appText,
      metrics: [
        LargeKpiMetric(
          label: 'Total Items',
          value: totalItems.toString(),
          icon: Icons.category_outlined,
          color: Theme.of(context).colorScheme.primary,
          trend: 'Tracked',
          progress: (totalItems / totalItemsDenom).clamp(0.0, 1.0),
        ),
        LargeKpiMetric(
          label: 'Inventory Value',
          value: CurrencyFormatter.format(totalValue),
          icon: Icons.account_balance_wallet_outlined,
          color: Colors.blue,
          trend: 'Stock value',
          progress: (totalValue / totalValueDenom).clamp(0.0, 1.0),
        ),
        LargeKpiMetric(
          label: 'Out of Stock',
          value: '$outCount',
          icon: Icons.highlight_off_rounded,
          color: Colors.red.shade700,
          onTap: onTapOut,
          tooltip: 'View out-of-stock items',
          trend: outCount > 0 ? 'Action needed' : 'Clear',
          progress: (outCount / outDenom).clamp(0.0, 1.0),
        ),
        LargeKpiMetric(
          label: 'Low Stock',
          value: '$lowCount',
          icon: Icons.warning_amber_rounded,
          color: Colors.orange,
          onTap: onTapLow,
          tooltip: 'View low-stock items',
          trend: lowCount > 0 ? 'Refill soon' : 'Healthy',
          progress: (lowCount / lowDenom).clamp(0.0, 1.0),
        ),
        LargeKpiMetric(
          label: 'Expiring Soon',
          value: '$expiringCount',
          icon: Icons.event_busy_outlined,
          color: Colors.orange.shade700,
          onTap: onTapExpiring,
          tooltip: 'Review expiring stock',
          trend: expiringCount > 0 ? 'Review' : 'Clear',
          progress: (expiringCount / expiringDenom).clamp(0.0, 1.0),
        ),
      ],
    );
  }

  Widget _card({
    required String title,
    required Widget child,
    Widget? trailing,
    bool fillContent = false,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    final premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.25)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      ),
    ];
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      padding: EdgeInsets.all(compact ? 16 : 24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(compact ? 18 : 24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: premiumShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 16 : 18,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                trailing,
              ],
            ],
          ),
          SizedBox(height: compact ? 12 : 16),
          fillContent ? Expanded(child: child) : child,
        ],
      ),
    );
  }

  void _showMovementHistoryDialog(
      BuildContext context, List<Map<String, dynamic>> movements) {
    showDialog(
      context: context,
      builder: (context) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
        final glassBorder = isDark
            ? const Color(0xFF3C4043).withOpacity(0.15)
            : Colors.black.withOpacity(0.06);
        final bounds = ResponsiveHelper.dialogConstraints(
          context,
          maxWidth: 700,
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        );
        final compact = ResponsiveHelper.isCompactWithinLarge(context);
        return Dialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          child: Container(
            width: bounds.maxWidth,
            constraints: BoxConstraints(maxHeight: bounds.maxHeight),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: glassBorder),
              boxShadow: [
                BoxShadow(
                  color: isDark
                      ? Colors.black.withOpacity(0.25)
                      : Colors.black.withOpacity(0.06),
                  blurRadius: 32,
                  spreadRadius: -4,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              children: [
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 16 : 24,
                    vertical: compact ? 12 : 16,
                  ),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(24)),
                    border: Border(bottom: BorderSide(color: glassBorder)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Detailed Stock Movement',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color:
                                Theme.of(context).textTheme.bodyLarge?.color),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: Icon(Icons.close,
                            color: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.color
                                ?.withOpacity(0.6)),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: movements.isEmpty
                      ? Center(
                          child: Text('No movements to show.',
                              style: TextStyle(
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.color
                                      ?.withOpacity(0.6))))
                      : Builder(builder: (context) {
                          final branchFilter =
                              context.read<BranchFilterService>();
                          return ListView.separated(
                            padding: const EdgeInsets.all(24),
                            itemCount: movements.length,
                            separatorBuilder: (_, __) => Divider(
                                color: Theme.of(context).dividerColor,
                                height: 24),
                            itemBuilder: (context, index) {
                              final m = movements[index];
                              final qty =
                                  (m['quantity'] as num?)?.toDouble() ?? 0.0;
                              final isPositive = qty >= 0;
                              final name =
                                  (m['ingredientName'] ?? '').toString();
                              final unit = _movementUnit(m);
                              final type = (m['movementType'] ?? '')
                                  .toString()
                                  .replaceAll('_', ' ');
                              final user =
                                  (m['userEmail'] ?? m['userName'] ?? 'System')
                                      .toString();
                              final dt = SafeFirestoreValue.timestamp(
                                  m['createdAt']);
                              final notes =
                                  (m['notes'] ?? m['reason'] ?? '').toString();
                              final poNumber = m['poNumber']?.toString();

                              final bBefore =
                                  (m['balanceBefore'] as num?)?.toDouble();
                              final bAfter =
                                  (m['balanceAfter'] as num?)?.toDouble();
                              final warning = (m['warning'] ?? '').toString();
                              final refId = m['referenceId']?.toString();
                              final displayRef = poNumber ?? refId;

                              final branchIdsRaw =
                                  m['branchIds'] as List<dynamic>? ?? [];
                              final memBranchIds = branchIdsRaw
                                  .map((e) => e.toString())
                                  .toList();
                              String branchLabel = '';
                              if (memBranchIds.isNotEmpty) {
                                branchLabel = branchFilter
                                    .getBranchName(memBranchIds.first);
                                if (memBranchIds.length > 1) {
                                  branchLabel +=
                                      ' (+${memBranchIds.length - 1} more)';
                                }
                              }

                              final isDarkRow =
                                  Theme.of(context).brightness == Brightness.dark;
                              return Container(
                                margin: const EdgeInsets.only(bottom: 12),
                                padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: isDarkRow
                                    ? const Color(0xFF202124)
                                    : const Color(0xFFF9FAFB),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: isDarkRow
                                      ? const Color(0xFF3C4043)
                                          .withOpacity(0.15)
                                      : Colors.black.withOpacity(0.06),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        width: 42,
                                        height: 42,
                                        decoration: BoxDecoration(
                                          color: (isPositive
                                                  ? Colors.green
                                                  : Colors.red)
                                              .withOpacity(0.1),
                                          borderRadius:
                                              BorderRadius.circular(12),
                                        ),
                                        child: Icon(
                                          isPositive
                                              ? Icons.add_rounded
                                              : Icons.remove_rounded,
                                          size: 20,
                                          color: isPositive
                                              ? Colors.green.shade600
                                              : Colors.red.shade600,
                                        ),
                                      ),
                                      const SizedBox(width: 16),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(name,
                                                style: TextStyle(
                                                    fontSize: 15,
                                                    fontWeight: FontWeight.bold,
                                                    color: Theme.of(context)
                                                        .textTheme
                                                        .bodyLarge
                                                        ?.color)),
                                            const SizedBox(height: 6),
                                            Row(
                                              children: [
                                                Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 8,
                                                      vertical: 3),
                                                  decoration: BoxDecoration(
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .primary
                                                        .withOpacity(0.1),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            6),
                                                  ),
                                                  child: Text(
                                                      type.toUpperCase(),
                                                      style: TextStyle(
                                                          fontSize: 12,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                          color:
                                                              Theme.of(context)
                                                                  .colorScheme
                                                                  .primary)),
                                                ),
                                                if (displayRef != null) ...[
                                                  const SizedBox(width: 10),
                                                  Text('REF: $displayRef',
                                                      style: TextStyle(
                                                          fontSize: 12,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color:
                                                              Theme.of(context)
                                                                  .textTheme
                                                                  .bodyMedium
                                                                  ?.color
                                                                  ?.withOpacity(
                                                                      0.6))),
                                                ],
                                              ],
                                            ),
                                            if ((user.isNotEmpty &&
                                                    user != 'null') ||
                                                branchLabel.isNotEmpty) ...[
                                              const SizedBox(height: 8),
                                              Row(
                                                children: [
                                                  if (user.isNotEmpty &&
                                                      user != 'null') ...[
                                                    Icon(Icons.person_outline,
                                                        size: 14,
                                                        color: Theme.of(context)
                                                            .textTheme
                                                            .bodyMedium
                                                            ?.color
                                                            ?.withOpacity(0.6)),
                                                    const SizedBox(width: 4),
                                                    Text(user,
                                                        style: TextStyle(
                                                            fontSize: 12,
                                                            color: Theme.of(
                                                                    context)
                                                                .textTheme
                                                                .bodyMedium
                                                                ?.color
                                                                ?.withOpacity(
                                                                    0.6))),
                                                  ],
                                                  if (branchLabel
                                                      .isNotEmpty) ...[
                                                    if (user.isNotEmpty &&
                                                        user != 'null')
                                                      const SizedBox(width: 12),
                                                    Icon(
                                                        Icons
                                                            .storefront_rounded,
                                                        size: 14,
                                                        color: Theme.of(context)
                                                            .textTheme
                                                            .bodyMedium
                                                            ?.color
                                                            ?.withOpacity(0.6)),
                                                    const SizedBox(width: 4),
                                                    Flexible(
                                                        child: Text(branchLabel,
                                                            style: TextStyle(
                                                                fontSize: 12,
                                                                color: Theme.of(
                                                                        context)
                                                                    .textTheme
                                                                    .bodyMedium
                                                                    ?.color
                                                                    ?.withOpacity(
                                                                        0.6)),
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis)),
                                                  ]
                                                ],
                                              )
                                            ]
                                          ],
                                        ),
                                      ),
                                      Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        children: [
                                          Text(
                                            UnitUtils.formatQuantity(qty, unit,
                                                signed: true),
                                            style: TextStyle(
                                                fontSize: 18,
                                                fontWeight: FontWeight.w900,
                                                color: isPositive
                                                    ? Colors.green.shade600
                                                    : Colors.red.shade600),
                                          ),
                                          if (dt != null) ...[
                                            const SizedBox(height: 6),
                                            Text(
                                                dt
                                                    .toLocal()
                                                    .toString()
                                                    .split(' ')
                                                    .first,
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: Theme.of(context)
                                                        .textTheme
                                                        .bodyMedium
                                                        ?.color
                                                        ?.withOpacity(0.6))),
                                            Text(
                                                dt
                                                    .toLocal()
                                                    .toString()
                                                    .split(' ')[1]
                                                    .substring(0, 5),
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: Theme.of(context)
                                                        .textTheme
                                                        .bodyMedium
                                                        ?.color
                                                        ?.withOpacity(0.6))),
                                          ],
                                        ],
                                      ),
                                    ],
                                  ),
                                  if ((bBefore != null && bAfter != null) ||
                                      notes.isNotEmpty ||
                                      warning.isNotEmpty) ...[
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 12),
                                      child: Divider(
                                          height: 1,
                                          color:
                                              Theme.of(context).dividerColor),
                                    ),
                                    Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          if (bBefore != null && bAfter != null)
                                            Expanded(
                                              flex: 1,
                                              child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text('Balance Shift',
                                                        style: TextStyle(
                                                            fontSize: 12,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            color: Theme.of(
                                                                    context)
                                                                .textTheme
                                                                .bodyMedium
                                                                ?.color
                                                                ?.withOpacity(
                                                                    0.6))),
                                                    const SizedBox(height: 6),
                                                    Row(
                                                      children: [
                                                        Text(
                                                            UnitUtils
                                                                .formatQuantity(
                                                                    bBefore, unit),
                                                            style: TextStyle(
                                                                fontSize: 13,
                                                                color: Theme.of(
                                                                        context)
                                                                    .textTheme
                                                                    .bodyMedium
                                                                    ?.color
                                                                    ?.withOpacity(
                                                                        0.6),
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600)),
                                                        Padding(
                                                          padding: EdgeInsets
                                                              .symmetric(
                                                                  horizontal:
                                                                      6),
                                                          child: Icon(
                                                              Icons
                                                                  .arrow_forward_rounded,
                                                              size: 14,
                                                              color: Theme.of(
                                                                      context)
                                                                  .textTheme
                                                                  .bodyMedium
                                                                  ?.color
                                                                  ?.withOpacity(
                                                                      0.6)),
                                                        ),
                                                        Text(
                                                            UnitUtils
                                                                .formatQuantity(
                                                                    bAfter,
                                                                    unit),
                                                            style: TextStyle(
                                                                fontSize: 14,
                                                                color: Theme.of(
                                                                        context)
                                                                    .textTheme
                                                                    .bodyLarge
                                                                    ?.color,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w900)),
                                                      ],
                                                    ),
                                                  ]),
                                            ),
                                          if (notes.isNotEmpty ||
                                              warning.isNotEmpty)
                                            Expanded(
                                                flex: 2,
                                                child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      if (notes.isNotEmpty) ...[
                                                        Text('Notes',
                                                            style: TextStyle(
                                                                fontSize: 12,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .bold,
                                                                color: Theme.of(
                                                                        context)
                                                                    .textTheme
                                                                    .bodyMedium
                                                                    ?.color
                                                                    ?.withOpacity(
                                                                        0.6))),
                                                        const SizedBox(
                                                            height: 4),
                                                        Text(notes,
                                                            style: TextStyle(
                                                                fontSize: 12,
                                                                color: Theme.of(
                                                                        context)
                                                                    .textTheme
                                                                    .bodyLarge
                                                                    ?.color)),
                                                      ],
                                                      if (warning
                                                          .isNotEmpty) ...[
                                                        if (notes.isNotEmpty)
                                                          const SizedBox(
                                                              height: 10),
                                                        Row(children: [
                                                          Icon(
                                                              Icons
                                                                  .warning_amber_rounded,
                                                              size: 14,
                                                              color: Colors
                                                                  .orange
                                                                  .shade700),
                                                          const SizedBox(
                                                              width: 4),
                                                          Flexible(
                                                              child: Text(
                                                                  warning,
                                                                  style: TextStyle(
                                                                      fontSize:
                                                                          12,
                                                                      fontWeight:
                                                                          FontWeight
                                                                              .w600,
                                                                      color: Colors
                                                                          .orange
                                                                          .shade700))),
                                                        ])
                                                      ]
                                                    ]))
                                        ])
                                  ]
                                ],
                              ),
                            );
                          },
                        );
                      }),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// CATEGORIES TAB
// ═══════════════════════════════════════════════════════════════════════════
class _CategoriesManagementTab extends StatefulWidget {
  final String searchQuery;
  const _CategoriesManagementTab({required this.searchQuery});

  @override
  State<_CategoriesManagementTab> createState() =>
      _CategoriesManagementTabState();
}

class _CategoriesManagementTabState extends State<_CategoriesManagementTab> {
  Stream<QuerySnapshot<Map<String, dynamic>>>? _categoriesStream;
  String _categoriesStreamKey = '';

  Stream<QuerySnapshot<Map<String, dynamic>>> _getCategoriesStream(
    List<String> filterBranchIds,
    bool isSuperAdmin,
  ) {
    final sorted = List<String>.from(filterBranchIds)..sort();
    final key = '${sorted.join('|')}::$isSuperAdmin';
    if (_categoriesStream == null || _categoriesStreamKey != key) {
      _categoriesStreamKey = key;
      final query = FirebaseFirestore.instance
          .collection('menu_categories')
          .orderBy('sortOrder');
      _categoriesStream = BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: query,
        branchIds: filterBranchIds,
        isSuperAdmin: isSuperAdmin && filterBranchIds.isEmpty,
        operation: 'Inventory menu categories tab',
      );
    }
    return _categoriesStream!;
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();

    final branchFilter = context.watch<BranchFilterService>();
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'add_category_fab',
        onPressed: () => showDialog(
          context: context,
          builder: (_) => const CategoryDialog(),
        ),
        backgroundColor: Theme.of(context).colorScheme.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Add Category',
            style: TextStyle(fontWeight: FontWeight.bold)),
        elevation: 4,
      ),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _getCategoriesStream(filterBranchIds, userScope.isSuperAdmin),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const SingleChildScrollView(
              padding: EdgeInsets.all(24),
              child: QoreTableSkeleton(rows: 6, columns: 5),
            );
          }
          if (snapshot.hasError) {
            return LargeScreenErrorState(
              title: 'Categories could not load',
              message:
                  'Refresh Inventory. If categories still do not load, contact an admin.',
              source: 'InventoryDashboardScreen.menuCategories',
              error: snapshot.error,
              compact: true,
            );
          }
          final docs = snapshot.data?.docs ?? [];
          final catMap = <String, String>{};
          for (final doc in docs) {
            catMap[doc.id] = (doc.data())['name']?.toString() ?? 'Unnamed';
          }
          final filtered = docs.where((doc) {
            final data = doc.data();
            if (data['isActive'] == false) {
              return false;
            }
            if (filterBranchIds.length > 10 &&
                !InventoryBranchQueryHelper.branchMatches(
                  data['branchIds'] is Iterable
                      ? data['branchIds'] as Iterable
                      : const [],
                  filterBranchIds,
                )) {
              return false;
            }
            final name = (data['name'] ?? '').toString().toLowerCase();
            final nameAr = (data['name_ar'] ?? '').toString().toLowerCase();
            return name.contains(widget.searchQuery) ||
                nameAr.contains(widget.searchQuery);
          }).toList();

              if (filtered.isEmpty) {
                return Center(
                  child: Text(
                    widget.searchQuery.isNotEmpty
                        ? 'No categories match your search.'
                        : 'No categories found.',
                    style: TextStyle(
                        color: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.color
                            ?.withOpacity(0.6)),
                  ),
                );
              }

              // ─── Table layout ─────────────────────────────────────────
              final isDarkCat = Theme.of(context).brightness == Brightness.dark;
              final catCardBg =
                  isDarkCat ? const Color(0xFF303134) : Colors.white;
              final catGlassBorder = isDarkCat
                  ? const Color(0xFF3C4043).withOpacity(0.15)
                  : Colors.black.withOpacity(0.06);
                return SingleChildScrollView(
                padding: EdgeInsets.all(
                  ResponsiveHelper.isCompactWithinLarge(context) ? 16 : 24,
                ),
                child: Container(
                  decoration: BoxDecoration(
                    color: catCardBg,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: catGlassBorder, width: 1),
                    boxShadow: [
                      BoxShadow(
                        color: isDarkCat
                            ? Colors.black.withOpacity(0.25)
                            : Colors.black.withOpacity(0.06),
                        blurRadius: 32,
                        spreadRadius: -4,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: LayoutBuilder(
                    builder: (context, catConstraints) {
                      final tableWidth = catConstraints.maxWidth > 800
                          ? catConstraints.maxWidth
                          : 800.0;
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: tableWidth,
                          child: Column(
                    children: [
                      // Header row
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 14),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withOpacity(0.05),
                          borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(24)),
                        ),
                        child: Row(children: [
                          SizedBox(width: 52), // image col
                          Expanded(
                              flex: 3,
                              child: Text('CATEGORY NAME',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                          Expanded(
                              flex: 1,
                              child: Text('SORT',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                          Expanded(
                              flex: 1,
                              child: Text('BRANCHES',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                          Expanded(
                              flex: 1,
                              child: Text('STATUS',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                          SizedBox(
                              width: 100,
                              child: Text('ACTIONS',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                        ]),
                      ),
                      // Data rows
                      ...filtered.map((category) {
                        final data = category.data();
                        final isActive = data['isActive'] ?? false;
                        final imageUrl = data['imageUrl'] as String? ?? '';
                        final name = data['name'] ?? 'Unnamed';
                        final nameAr = data['name_ar'] as String? ?? '';
                        final sortOrder = data['sortOrder'] ?? 0;
                        final branchIds =
                            List<String>.from(data['branchIds'] ?? []);

                        return Container(
                          decoration: BoxDecoration(
                            border: Border(
                                top: BorderSide(
                                    color: Theme.of(context).dividerColor,
                                    width: 0.5)),
                          ),
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              onTap: () => showDialog(
                                  context: context,
                                  builder: (_) =>
                                      CategoryDialog(doc: category)),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 20, vertical: 14),
                                child: Row(children: [
                                  // Image
                                  Container(
                                    width: 40,
                                    height: 40,
                                    margin: const EdgeInsets.only(right: 12),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(8),
                                      color: const Color(0xFF8AB4F8)
                                          .withOpacity(0.08),
                                    ),
                                    child: imageUrl.isNotEmpty
                                        ? AppCachedImage(
                                            imageUrl: imageUrl,
                                            width: 40,
                                            height: 40,
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            fallbackIcon:
                                                Icons.category_rounded,
                                            fallbackColor:
                                                const Color(0xFF8AB4F8),
                                            backgroundColor:
                                                const Color(0xFF8AB4F8)
                                                    .withOpacity(0.08),
                                          )
                                        : const Icon(Icons.category_rounded,
                                            color: Color(0xFF8AB4F8), size: 20),
                                  ),
                                  // Name
                                  Expanded(
                                      flex: 3,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(name,
                                              style: TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                  fontSize: 14,
                                                  color: Theme.of(context)
                                                      .textTheme
                                                      .bodyLarge
                                                      ?.color),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis),
                                          if (nameAr.isNotEmpty)
                                            Text(nameAr,
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: Theme.of(context)
                                                        .textTheme
                                                        .bodyMedium
                                                        ?.color
                                                        ?.withOpacity(0.6)),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                textDirection:
                                                    TextDirection.rtl),
                                        ],
                                      )),
                                  // Sort Order
                                  Expanded(
                                      flex: 1,
                                      child: Text('$sortOrder',
                                          style: TextStyle(
                                              fontSize: 13,
                                              color: Theme.of(context)
                                                  .textTheme
                                                  .bodyMedium
                                                  ?.color
                                                  ?.withOpacity(0.6)))),
                                  // Branches
                                  Expanded(
                                      flex: 1,
                                      child: Text('${branchIds.length}',
                                          style: TextStyle(
                                              fontSize: 13,
                                              color: Theme.of(context)
                                                  .textTheme
                                                  .bodyMedium
                                                  ?.color
                                                  ?.withOpacity(0.6)))),
                                  // Status
                                  Expanded(
                                      flex: 1,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: isActive
                                              ? Colors.green.withOpacity(0.08)
                                              : Colors.red.withOpacity(0.08),
                                          borderRadius:
                                              BorderRadius.circular(20),
                                        ),
                                        child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Container(
                                                  width: 6,
                                                  height: 6,
                                                  decoration: BoxDecoration(
                                                      shape: BoxShape.circle,
                                                      color: isActive
                                                          ? Colors.green
                                                          : Colors.red)),
                                              const SizedBox(width: 6),
                                              Text(
                                                  isActive
                                                      ? 'Active'
                                                      : 'Inactive',
                                                  style: TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w500,
                                                      color: isActive
                                                          ? Colors
                                                              .green.shade700
                                                          : Colors
                                                              .red.shade700)),
                                            ]),
                                      )),
                                  // Actions
                                  SizedBox(
                                      width: 100,
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.end,
                                        children: [
                                          IconButton(
                                            icon: const Icon(
                                                Icons.edit_outlined,
                                                size: 18),
                                            color: const Color(0xFF8AB4F8),
                                            onPressed: () => showDialog(
                                                context: context,
                                                builder: (_) => CategoryDialog(
                                                    doc: category)),
                                            tooltip: 'Edit',
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                                minWidth: 36, minHeight: 36),
                                          ),
                                          IconButton(
                                            icon: const Icon(
                                                Icons.delete_outline_rounded,
                                                size: 18),
                                            color: Colors.red.shade400,
                                            onPressed: () => _deleteDoc(
                                                context, category, 'Category'),
                                            tooltip: 'Delete',
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                                minWidth: 36, minHeight: 36),
                                          ),
                                        ],
                                      )),
                                ]),
                              ),
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
        },
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// MENU ITEMS TAB
// ═══════════════════════════════════════════════════════════════════════════
class _MenuItemsManagementTab extends StatefulWidget {
  final String searchQuery;
  const _MenuItemsManagementTab({required this.searchQuery});

  @override
  State<_MenuItemsManagementTab> createState() =>
      _MenuItemsManagementTabState();
}

class _MenuItemsManagementTabState extends State<_MenuItemsManagementTab> {
  Stream<QuerySnapshot<Map<String, dynamic>>>? _categoriesStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _menuItemsStream;
  String _menuStreamKey = '';

  void _ensureMenuStreams(List<String> filterBranchIds, bool isSuperAdmin) {
    final sorted = List<String>.from(filterBranchIds)..sort();
    final key = '${sorted.join('|')}::$isSuperAdmin';
    if (_categoriesStream != null &&
        _menuItemsStream != null &&
        _menuStreamKey == key) {
      return;
    }
    _menuStreamKey = key;
    final db = FirebaseFirestore.instance;
    _categoriesStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: db.collection('menu_categories'),
      branchIds: filterBranchIds,
      isSuperAdmin: isSuperAdmin && filterBranchIds.isEmpty,
      operation: 'Inventory menu items categories',
    );
    _menuItemsStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: db.collection('menu_items'),
      branchIds: filterBranchIds,
      isSuperAdmin: isSuperAdmin && filterBranchIds.isEmpty,
      operation: 'Inventory menu items tab',
    );
  }
  int? _menuSortOrder(Map<String, dynamic> data) {
    final raw = data['sortOrder'];
    if (raw is num && raw.isFinite) return raw.round();
    if (raw is String) {
      final parsed = num.tryParse(raw.trim());
      if (parsed != null && parsed.isFinite) return parsed.round();
    }
    return null;
  }

  int _compareMenuItems(QueryDocumentSnapshot a, QueryDocumentSnapshot b) {
    final dataA = a.data() as Map<String, dynamic>;
    final dataB = b.data() as Map<String, dynamic>;
    final sortA = _menuSortOrder(dataA);
    final sortB = _menuSortOrder(dataB);

    if (sortA != null && sortB != null && sortA != sortB) {
      return sortA.compareTo(sortB);
    }
    if (sortA != null && sortB == null) return -1;
    if (sortA == null && sortB != null) return 1;

    final nameA = (dataA['name'] ?? '').toString().toLowerCase();
    final nameB = (dataB['name'] ?? '').toString().toLowerCase();
    final nameCompare = nameA.compareTo(nameB);
    if (nameCompare != 0) return nameCompare;
    return a.id.compareTo(b.id);
  }

  bool _matchesMenuSearch(
    QueryDocumentSnapshot doc,
    Map<String, dynamic> data,
    Map<String, String> catMap,
  ) {
    final query = widget.searchQuery.trim().toLowerCase();
    if (query.isEmpty) return true;
    final categoryId = data['categoryId']?.toString();
    final categoryName =
        (catMap[categoryId] ?? data['categoryName'] ?? '').toString();
    final values = <String>[
      doc.id,
      data['name']?.toString() ?? '',
      data['name_ar']?.toString() ?? '',
      data['nameAr']?.toString() ?? '',
      categoryName,
      data['sku']?.toString() ?? '',
      data['barcode']?.toString() ?? '',
      data['itemCode']?.toString() ?? '',
      data['productCode']?.toString() ?? '',
    ];
    return values.any((value) => value.toLowerCase().contains(query));
  }

  Future<void> _handleBulkUpload(BuildContext context) async {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final branchNames = <String, String>{};
    for (final id in userScope.branchIds) {
      branchNames[id] = branchFilter.getBranchName(id);
    }
    final result = await showBulkUploadStudio(
      context,
      service: BulkImportService(),
      availableBranchIds: userScope.branchIds,
      branchNames: branchNames,
    );
    if (result != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
              'Bulk import complete: ${result.menuItemsCreated + result.menuItemsUpdated} items, ${result.ingredientsCreated + result.ingredientsUpdated} ingredients imported!'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();

    final branchFilter = context.watch<BranchFilterService>();
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    _ensureMenuStreams(filterBranchIds, userScope.isSuperAdmin);

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'add_menu_item_fab',
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const DishEditScreenLarge()),
        ),
        backgroundColor: Theme.of(context).colorScheme.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Add Menu Item',
            style: TextStyle(fontWeight: FontWeight.bold)),
        elevation: 4,
      ),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _categoriesStream,
        builder: (context, catSnap) {
          if (catSnap.hasError) {
            return LargeScreenErrorState(
              title: 'Menu categories could not load',
              message:
                  'Refresh Inventory. If categories still do not load, contact an admin.',
              source: 'InventoryDashboardScreen.menuItemsCategories',
              error: catSnap.error,
              compact: true,
            );
          }
          final catMap = <String, String>{};
          if (catSnap.hasData) {
            for (var doc in catSnap.data!.docs) {
              catMap[doc.id] = (doc.data())['name']?.toString() ?? 'Unnamed';
            }
          }
          return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _menuItemsStream,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const SingleChildScrollView(
                  padding: EdgeInsets.all(24),
                  child: QoreTableSkeleton(rows: 7, columns: 6),
                );
              }
              if (snapshot.hasError) {
                return LargeScreenErrorState(
                  title: 'Menu items could not load',
                  message:
                      'Refresh Inventory. If menu items still do not load, contact an admin.',
                  source: 'InventoryDashboardScreen.menuItems',
                  error: snapshot.error,
                  compact: true,
                );
              }
              final docs = snapshot.data?.docs ?? [];
              final filtered = docs.where((doc) {
                final data = doc.data();
                if (data['isActive'] == false) {
                  return false;
                }
                if (filterBranchIds.length > 10 &&
                    !InventoryBranchQueryHelper.branchMatches(
                      data['branchIds'] is Iterable
                          ? data['branchIds'] as Iterable
                          : const [],
                      filterBranchIds,
                    )) {
                  return false;
                }
                return _matchesMenuSearch(doc, data, catMap);
              }).toList()
                ..sort(_compareMenuItems);

              if (filtered.isEmpty) {
                final compactEmpty =
                    ResponsiveHelper.isCompactWithinLarge(context);
                return Center(
                  child: Padding(
                    padding: EdgeInsets.all(compactEmpty ? 20 : 32),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.restaurant_menu_rounded,
                            size: compactEmpty ? 52 : 64,
                            color: Theme.of(context).disabledColor),
                        SizedBox(height: compactEmpty ? 12 : 16),
                        Text(
                          widget.searchQuery.isNotEmpty
                              ? 'No menu items match your search.'
                              : 'No menu items found.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: compactEmpty ? 16 : 18,
                              fontWeight: FontWeight.w600,
                              color: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.color
                                  ?.withOpacity(0.7)),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Import your spreadsheet (Excel/CSV) or add items manually.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Theme.of(context).disabledColor),
                        ),
                        SizedBox(height: compactEmpty ? 16 : 24),
                        Wrap(
                          spacing: 12,
                          runSpacing: 10,
                          alignment: WrapAlignment.center,
                          children: [
                            ElevatedButton.icon(
                              icon: const Icon(Icons.cloud_upload_rounded),
                              label: const Text('Bulk Upload Studio'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor:
                                    Theme.of(context).colorScheme.primary,
                                foregroundColor: Colors.white,
                                padding: EdgeInsets.symmetric(
                                    horizontal: compactEmpty ? 16 : 20,
                                    vertical: compactEmpty ? 12 : 16),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                              ),
                              onPressed: () => _handleBulkUpload(context),
                            ),
                            OutlinedButton.icon(
                              icon: const Icon(Icons.add_rounded),
                              label: const Text('Add Menu Item'),
                              style: OutlinedButton.styleFrom(
                                padding: EdgeInsets.symmetric(
                                    horizontal: compactEmpty ? 16 : 20,
                                    vertical: compactEmpty ? 12 : 16),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                              ),
                              onPressed: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                    builder: (_) => const DishEditScreenLarge()),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }

              // ─── Table layout ─────────────────────────────────────────
              final isDarkMenu =
                  Theme.of(context).brightness == Brightness.dark;
              final menuCardBg =
                  isDarkMenu ? const Color(0xFF303134) : Colors.white;
              final menuGlassBorder = isDarkMenu
                  ? const Color(0xFF3C4043).withOpacity(0.15)
                  : Colors.black.withOpacity(0.06);
                return SingleChildScrollView(
                padding: EdgeInsets.all(
                  ResponsiveHelper.isCompactWithinLarge(context) ? 16 : 24,
                ),
                child: Container(
                  decoration: BoxDecoration(
                    color: menuCardBg,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: menuGlassBorder, width: 1),
                    boxShadow: [
                      BoxShadow(
                        color: isDarkMenu
                            ? Colors.black.withOpacity(0.25)
                            : Colors.black.withOpacity(0.06),
                        blurRadius: 32,
                        spreadRadius: -4,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: LayoutBuilder(
                    builder: (context, menuConstraints) {
                      final tableWidth = menuConstraints.maxWidth > 900
                          ? menuConstraints.maxWidth
                          : 900.0;
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: tableWidth,
                          child: Column(
                    children: [
                      // Header row
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 14),
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withOpacity(0.05),
                          borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(24)),
                        ),
                        child: Row(children: [
                          SizedBox(width: 52), // image col
                          SizedBox(
                              width: 58,
                              child: Text('SORT',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                          Expanded(
                              flex: 3,
                              child: Text('ITEM NAME',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                          Expanded(
                              flex: 2,
                              child: Text('CATEGORY',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                          Expanded(
                              flex: 1,
                              child: Text('PRICE',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                          Expanded(
                              flex: 1,
                              child: Text('STATUS',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                          SizedBox(
                              width: 100,
                              child: Text('ACTIONS',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6),
                                      letterSpacing: 0.8))),
                        ]),
                      ),
                      // Data rows
                      ...filtered.map((item) {
                        final data = item.data();
                        final isActive = data['isAvailable'] ?? false;
                        final imageUrl = data['imageUrl'] as String? ?? '';
                        final name = data['name'] ?? 'Unnamed';
                        final nameAr = data['name_ar'] as String? ?? '';
                        final sortOrder = _menuSortOrder(data);
                        final categoryName =
                            catMap[data['categoryId']] ?? 'Uncategorized';
                        final price = (data['price'] ?? 0).toDouble();
                        final discountedPrice =
                            (data['discountedPrice'] ?? 0).toDouble();
                        final hasDiscount =
                            discountedPrice > 0 && discountedPrice < price;
                        final isPopular = data['isPopular'] ?? false;
                        final visibleBranchIds = filterBranchIds.isNotEmpty
                            ? filterBranchIds
                            : userScope.branchIds;

                        // Only use ingredient-computed OOS if the menu inventory
                        // integration feature is enabled for this tier. On basic tiers
                        // (stock_management disabled), stale computed fields should be
                        // ignored so only manual OOS overrides are respected.
                        final menuInvEnabled = FeatureAccessMatrix
                            .menuInventoryIntegration
                            .allowsOperational(
                                context.read<AppFeatureService>());

                        // Use OutOfStockResolver as the single source of truth for branch OOS states
                        final oosReason = OutOfStockResolver.resolve(
                          data,
                          fallbackBranchIds: visibleBranchIds,
                          ingredientTrackingEnabled: menuInvEnabled,
                        );

                        final isOutOfStock =
                            isActive && (oosReason != OutOfStockReason.none);
                        final isManuallyOut =
                            oosReason == OutOfStockReason.manual;

                        final statusLabel = !isActive
                            ? 'Inactive'
                            : isOutOfStock
                                ? 'Out of Stock'
                                : 'Active';
                        final statusColor = !isActive
                            ? Colors.red
                            : isOutOfStock
                                ? Colors.orange
                                : Colors.green;

                        return Container(
                          decoration: BoxDecoration(
                            border: Border(
                                top: BorderSide(
                                    color: Theme.of(context).dividerColor,
                                    width: 0.5)),
                          ),
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              onTap: () => Future.microtask(
                                () {
                                  if (context.mounted) {
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) =>
                                            DishEditScreenLarge(doc: item),
                                      ),
                                    );
                                  }
                                },
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 20, vertical: 14),
                                child: Row(children: [
                                  // Image
                                  Container(
                                    width: 40,
                                    height: 40,
                                    margin: const EdgeInsets.only(right: 12),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(8),
                                      color: Colors.amber.withOpacity(0.08),
                                    ),
                                    child: imageUrl.isNotEmpty
                                        ? AppCachedImage(
                                            imageUrl: imageUrl,
                                            width: 40,
                                            height: 40,
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            fallbackIcon:
                                                Icons.fastfood_rounded,
                                            fallbackColor:
                                                Colors.amber.shade600,
                                            backgroundColor:
                                                Colors.amber.withOpacity(0.08),
                                          )
                                        : Icon(Icons.fastfood_rounded,
                                            color: Colors.amber.shade600,
                                            size: 20),
                                  ),
                                  SizedBox(
                                    width: 58,
                                    child: _MenuSortOrderBadge(
                                      sortOrder: sortOrder,
                                    ),
                                  ),
                                  // Name
                                  Expanded(
                                      flex: 3,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(children: [
                                            Flexible(
                                                child: Text(name,
                                                    style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        fontSize: 14,
                                                        color: Theme.of(context)
                                                            .textTheme
                                                            .bodyLarge
                                                            ?.color),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis)),
                                            if (isPopular) ...[
                                              const SizedBox(width: 6),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 6,
                                                        vertical: 2),
                                                decoration: BoxDecoration(
                                                    color: Colors.amber
                                                        .withOpacity(0.12),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            8)),
                                                child: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Icon(Icons.star_rounded,
                                                          size: 12,
                                                          color: Colors
                                                              .amber.shade700),
                                                      const SizedBox(width: 2),
                                                      Text('Popular',
                                                          style: TextStyle(
                                                              fontSize: 12,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600,
                                                              color: Colors
                                                                  .amber
                                                                  .shade700)),
                                                    ]),
                                              ),
                                            ],
                                            if (isOutOfStock) ...[
                                              const SizedBox(width: 6),
                                              Flexible(
                                                child: Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 6,
                                                      vertical: 2),
                                                  decoration: BoxDecoration(
                                                    color: Colors.orange
                                                        .withOpacity(0.12),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            8),
                                                  ),
                                                  child: Text(
                                                    isManuallyOut
                                                        ? 'Manual OOS'
                                                        : 'Out of Stock',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: Colors
                                                          .orange.shade800,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ]),
                                          if (nameAr.isNotEmpty)
                                            Text(nameAr,
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: Theme.of(context)
                                                        .textTheme
                                                        .bodyMedium
                                                        ?.color
                                                        ?.withOpacity(0.6)),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                textDirection:
                                                    TextDirection.rtl),
                                        ],
                                      )),
                                  // Category
                                  Expanded(
                                    flex: 2,
                                    child: LayoutBuilder(
                                      builder: (context, constraints) {
                                        if (categoryName.isEmpty) {
                                          return Text('—',
                                              style: TextStyle(
                                                  color: Theme.of(context)
                                                      .textTheme
                                                      .bodyMedium
                                                      ?.color
                                                      ?.withOpacity(0.6)));
                                        }
                                        return Align(
                                          alignment: Alignment.centerLeft,
                                          child: ConstrainedBox(
                                            constraints: BoxConstraints(
                                              maxWidth: constraints.maxWidth,
                                            ),
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 4),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF8AB4F8)
                                                    .withOpacity(0.08),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Text(categoryName,
                                                  style: const TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w500,
                                                      color: Color(0xFF8AB4F8)),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                  // Price
                                  Expanded(
                                      flex: 1,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            CurrencyFormatter.format(
                                                (hasDiscount
                                                    ? discountedPrice
                                                    : price)),
                                            style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                                color: hasDiscount
                                                    ? Colors.green.shade700
                                                    : Theme.of(context)
                                                        .textTheme
                                                        .bodyLarge
                                                        ?.color),
                                          ),
                                          if (hasDiscount)
                                            Text(
                                                CurrencyFormatter.format(price),
                                                style: TextStyle(
                                                    fontSize: 12,
                                                    color: Theme.of(context)
                                                        .textTheme
                                                        .bodyMedium
                                                        ?.color
                                                        ?.withOpacity(0.6),
                                                    decoration: TextDecoration
                                                        .lineThrough)),
                                        ],
                                      )),
                                  // Status
                                  Expanded(
                                      flex: 1,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: statusColor.withOpacity(0.08),
                                          borderRadius:
                                              BorderRadius.circular(20),
                                        ),
                                        child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Container(
                                                  width: 6,
                                                  height: 6,
                                                  decoration: BoxDecoration(
                                                      shape: BoxShape.circle,
                                                      color: statusColor)),
                                              const SizedBox(width: 6),
                                              Flexible(
                                                child: Text(
                                                  statusLabel,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w500,
                                                      color:
                                                          statusColor.shade700),
                                                ),
                                              ),
                                            ]),
                                      )),
                                  // Actions
                                  SizedBox(
                                      width: 100,
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.end,
                                        children: [
                                          IconButton(
                                            icon: const Icon(
                                                Icons.edit_outlined,
                                                size: 18),
                                            color: const Color(0xFF8AB4F8),
                                            onPressed: () => Navigator.push(
                                              context,
                                              MaterialPageRoute(
                                                builder: (_) =>
                                                    DishEditScreenLarge(
                                                        doc: item),
                                              ),
                                            ),
                                            tooltip: 'Edit',
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                                minWidth: 36, minHeight: 36),
                                          ),
                                          IconButton(
                                            icon: const Icon(
                                                Icons.delete_outline_rounded,
                                                size: 18),
                                            color: Colors.red.shade400,
                                            onPressed: () => _deleteDoc(
                                                context, item, 'Menu item'),
                                            tooltip: 'Delete',
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                                minWidth: 36, minHeight: 36),
                                          ),
                                        ],
                                      )),
                                ]),
                              ),
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
            },
          );
        },
      ),
    );
  }
}

class _MenuSortOrderBadge extends StatelessWidget {
  final int? sortOrder;

  const _MenuSortOrderBadge({required this.sortOrder});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final mutedColor =
        Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.55);
    final hasOrder = sortOrder != null;

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 46),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          color: hasOrder
              ? colorScheme.primary.withOpacity(0.1)
              : Theme.of(context).dividerColor.withOpacity(0.18),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: hasOrder
                ? colorScheme.primary.withOpacity(0.18)
                : Theme.of(context).dividerColor.withOpacity(0.35),
          ),
        ),
        child: Text(
          hasOrder ? '$sortOrder' : '—',
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: hasOrder ? colorScheme.primary : mutedColor,
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SHARED HELPERS
// ═══════════════════════════════════════════════════════════════════════════
Future<void> _deleteDoc(
  BuildContext context,
  QueryDocumentSnapshot doc,
  String itemType,
) async {
  final confirm = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text('Deactivate $itemType?'),
          content: Text(
            'This keeps existing orders, recipes, and reports safe while hiding this $itemType from active lists.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              child: const Text('Deactivate'),
            ),
          ],
        ),
      ) ??
      false;

  if (!confirm) return;
  try {
    final normalizedType = itemType.toLowerCase();
    await doc.reference.set({
      'isActive': false,
      if (normalizedType.contains('menu')) 'isAvailable': false,
      'deactivatedAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$itemType deactivated successfully.'),
          backgroundColor: Colors.green,
        ),
      );
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Could not delete this item. Please try again.'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }
}
