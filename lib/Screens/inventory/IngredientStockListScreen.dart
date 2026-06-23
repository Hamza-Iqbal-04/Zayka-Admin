import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/AppCachedImage.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/IngredientFormSheet.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../main.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../services/inventory/inventory_service.dart';
import '../../Widgets/Permissions.dart';
import '../purchases/CreatePurchaseOrderScreen.dart';
import 'components/expired_stock_review_panel.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/safe_firestore_value.dart';
import '../../utils/unit_utils.dart';
import '../../Widgets/SafeDropdown.dart';

class IngredientStockListScreen extends StatefulWidget {
  const IngredientStockListScreen({super.key});

  @override
  State<IngredientStockListScreen> createState() =>
      _IngredientStockListScreenState();
}

class _IngredientStockListScreenState extends State<IngredientStockListScreen> {
  late final InventoryService _service;
  bool _serviceInitialized = false;
  final TextEditingController _searchController = TextEditingController();
  String _search = '';
  String _filter = 'all';
  String _selectedCategory = 'all';
  bool _isGridView = false;

  // ✅ Cache the combined stream so it is NOT recreated on every setState/build.
  // Recreate only when branch IDs actually change.
  Stream<Map<String, dynamic>>? _dataStream;
  List<String> _lastBranchIds = [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _service = Provider.of<InventoryService>(context, listen: false);
    }
    // ✅ Rebuild stream only if branch IDs changed, not on every setState
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    if (_dataStream == null || !_listsEqual(branchIds, _lastBranchIds)) {
      _lastBranchIds = List.from(branchIds);
      _dataStream = Rx.combineLatest2<List<IngredientModel>, List<RecipeModel>,
          Map<String, dynamic>>(
        _service.streamIngredients(branchIds,
            isSuperAdmin: userScope.isSuperAdmin),
        _service.streamRecipes(branchIds, isSuperAdmin: userScope.isSuperAdmin),
        (ingredients, recipes) =>
            {'ingredients': ingredients, 'recipes': recipes},
      );
    }
  }

  bool _listsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final canRestock = context.select<AppFeatureService, bool>(
      (features) =>
          FeatureAccessMatrix.forTab(AppTab.purchases).allowsOperational(
        features,
      ),
    );
    final canManageIngredients = context.select<AppFeatureService, bool>(
      (features) => FeatureAccessMatrix.requirementForRouteKey(
        'add_ingredient',
      ).allowsOperational(features),
    );
    final canWriteOffExpired = context.select<AppFeatureService, bool>(
      (features) => FeatureAccessMatrix.requirementForRouteKey(
        'expired_stock_writeoff',
      ).allowsOperational(features),
    );

    if (branchIds.isEmpty && !userScope.isSuperAdmin) {
      return _buildNoBranchState(
          'Select at least one branch to view inventory.');
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isLargeScreen = ResponsiveHelper.isLargeWorkspace(context);

        return StreamBuilder<Map<String, dynamic>>(
          stream: _dataStream,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return Center(
                child: CircularProgressIndicator(
                    color: Theme.of(context).colorScheme.primary),
              );
            }
            if (snapshot.hasError) {
              return LargeScreenErrorState(
                title: 'Stock list could not load',
                message:
                    'Refresh Inventory. If the stock list still does not load, contact an admin.',
                source: 'IngredientStockListScreen.dataStream',
                error: snapshot.error,
              );
            }

            final data = snapshot.data ?? {};
            final allItems =
                (data['ingredients'] as List<IngredientModel>?) ?? [];
            final recipes = (data['recipes'] as List<RecipeModel>?) ?? [];

            final items = _filterItems(allItems, branchIds);

            if (isLargeScreen) {
              return _buildLargeScreenLayout(
                context,
                items,
                allItems,
                recipes,
                userScope,
                branchIds,
                canRestock,
                canManageIngredients,
                canWriteOffExpired,
              );
            }

            // Mobile view below
            return Container(
              color:
                  Theme.of(context).scaffoldBackgroundColor, // Match global bg
              child: Column(
                children: [
                  _buildTopControls(),
                  Expanded(
                    child: items.isEmpty
                        ? Center(
                            child: Text(
                              _search.isNotEmpty
                                  ? 'No ingredients match this search.'
                                  : 'No ingredients available.',
                              style: TextStyle(color: Colors.grey[600]),
                            ),
                          )
                        : Column(
                            children: [
                              // FIX M6: also show banner for expiring-soon items
                              if (allItems.any((i) =>
                                      i.isLowStockInAnyBranch(branchIds) ||
                                      i.isOutOfStockInAnyBranch(branchIds) ||
                                      i.isExpiringSoonForBranches(branchIds)) &&
                                  _filter == 'all' &&
                                  _search.isEmpty)
                                _buildAlertBanner(allItems, branchIds),
                              if (canWriteOffExpired)
                                ExpiredStockReviewPanel(
                                  branchIds: branchIds,
                                  userScope: userScope,
                                  maxRows: 3,
                                  margin:
                                      const EdgeInsets.fromLTRB(16, 8, 16, 10),
                                ),
                              Expanded(
                                child: ListView.separated(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 8, 16, 16),
                                  itemCount: items.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 10),
                                  itemBuilder: (_, i) => _buildIngredientCard(
                                    context,
                                    items[i],
                                    recipes,
                                    userScope,
                                    branchIds,
                                    canRestock,
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  // ─── PC LAYOUT (LARGE SCREEN) ────────────────────────────────────────────────

  Widget _buildLargeScreenLayout(
    BuildContext context,
    List<IngredientModel> filtered,
    List<IngredientModel> all,
    List<RecipeModel> recipes,
    UserScopeService userScope,
    List<String> branchIds,
    bool canRestock,
    bool canManageIngredients,
    bool canWriteOffExpired,
  ) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: canManageIngredients
          ? FloatingActionButton.extended(
              heroTag: 'add_ingredient_fab',
              onPressed: () => _openAddIngredientForm(context, userScope,
                  branchIds.isNotEmpty ? branchIds : userScope.branchIds),
              backgroundColor: Theme.of(context).colorScheme.primary,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text('Add Ingredient',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              elevation: 4,
            )
          : null,
      body: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildSummaryStatsRow(all, branchIds),
                  if (canWriteOffExpired)
                    ExpiredStockReviewPanel(
                      branchIds: branchIds,
                      userScope: userScope,
                      maxRows: 5,
                      margin: const EdgeInsets.only(top: 22),
                    ),
                  const SizedBox(height: 28),
                  _buildFiltersBarPC(),
                  const SizedBox(height: 28),
                  if (filtered.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 64.0),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.inventory_2_outlined,
                                size: 56, color: Colors.grey[300]),
                            const SizedBox(height: 16),
                            Text(
                              _search.isNotEmpty
                                  ? 'No ingredients match "$_search"'
                                  : _filter != 'all'
                                      ? 'No ingredients in this category.'
                                      : 'No ingredients available in inventory.',
                              style: TextStyle(
                                  color: Colors.grey[500], fontSize: 16),
                            ),
                            if (_search.isNotEmpty || _filter != 'all') ...[
                              const SizedBox(height: 12),
                              TextButton.icon(
                                onPressed: () => setState(() {
                                  _search = '';
                                  _searchController.clear();
                                  _filter = 'all';
                                  _selectedCategory = 'all';
                                }),
                                icon: const Icon(Icons.clear),
                                label: const Text('Clear Filters'),
                              ),
                            ],
                          ],
                        ),
                      ),
                    )
                  else
                    _isGridView
                        ? _buildInventoryGridPC(
                            filtered, recipes, userScope, branchIds)
                        : _buildInventoryTable(filtered, recipes, userScope,
                            branchIds, canRestock),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _openAddIngredientForm(
    BuildContext context,
    UserScopeService userScope,
    List<String> effectiveBranchIds,
  ) {
    final requirement = FeatureAccessMatrix.requirementForRouteKey(
      'add_ingredient',
    );
    if (!requirement.allowsOperational(context.read<AppFeatureService>())) {
      _showSnackBar(FeatureAccessMatrix.unavailableMessage(requirement));
      return;
    }
    if (!userScope.can(Permissions.canManageIngredients)) {
      _showSnackBar('You do not have permission to manage ingredients.');
      return;
    }

    final branchIds = effectiveBranchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toList(growable: false);
    if (branchIds.isEmpty) {
      _showSnackBar('Select a branch before adding an ingredient.');
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => IngredientFormSheet(
        existing: null,
        branchIds: branchIds,
        service: IngredientService(),
      ),
    );
  }

  void _openEditIngredientForm(
      BuildContext context, IngredientModel ingredient) {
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
    final branchIds = Provider.of<BranchFilterService>(context, listen: false)
        .getFilterBranchIds(userScope.branchIds);
    final effectiveBranchIds = branchIds.isNotEmpty
        ? branchIds
        : (ingredient.branchIds.isNotEmpty
            ? ingredient.branchIds
            : userScope.branchIds);

    if (effectiveBranchIds.isEmpty) {
      _showSnackBar('Select a branch before editing this ingredient.');
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => IngredientFormSheet(
        existing: ingredient,
        branchIds: effectiveBranchIds,
        service: IngredientService(),
      ),
    );
  }

  Widget _buildSummaryStatsRow(
      List<IngredientModel> all, List<String> branchIds) {
    final totalValue = all.fold<double>(
      0,
      (total, i) => total + (i.costPerUnit * i.getStockForBranches(branchIds)),
    );
    final lowStockCount =
        all.where((i) => i.isLowStockInAnyBranch(branchIds)).length;
    final outOfStockCount =
        all.where((i) => i.isOutOfStockInAnyBranch(branchIds)).length;

    return Row(
      children: [
        _buildStatCard(
          title: 'Total Ingredients',
          value: all.length.toString(),
          icon: Icons.inventory_2_outlined,
          iconColor: Theme.of(context).colorScheme.primary,
          bgColor: Theme.of(context).colorScheme.primary.withOpacity(0.1),
          subtitle: 'Active inventory',
        ),
        const SizedBox(width: 16),
        _buildStatCard(
          title: 'Low Stock Items',
          value: lowStockCount.toString(),
          icon: Icons.warning_amber_rounded,
          iconColor: Colors.orange.shade700,
          bgColor: Colors.orange.withOpacity(0.1),
          subtitle: lowStockCount > 0 ? 'Needs attention' : 'All good!',
          subtitleColor: lowStockCount > 0
              ? Colors.orange.shade800
              : Colors.green.shade600,
        ),
        const SizedBox(width: 16),
        _buildStatCard(
          title: 'Out of Stock',
          value: outOfStockCount.toString().padLeft(2, '0'),
          icon: Icons.block,
          iconColor: Colors.red.shade600,
          bgColor: Colors.red.withOpacity(0.1),
          subtitle: outOfStockCount > 0
              ? 'Critical restock required'
              : 'Fully stocked',
          subtitleColor:
              outOfStockCount > 0 ? Colors.red.shade800 : Colors.green.shade600,
        ),
        const SizedBox(width: 16),
        _buildStatCard(
          title: 'Inventory Value',
          value: CurrencyFormatter.format(totalValue),
          icon: Icons.payments_outlined,
          iconColor: Colors.teal.shade600,
          bgColor: Colors.teal.withOpacity(0.1),
          subtitle: 'Estimated cost basis',
        ),
      ],
    );
  }

  Widget _buildStatCard({
    required String title,
    required String value,
    required IconData icon,
    required Color iconColor,
    required Color bgColor,
    required String subtitle,
    Color? subtitleColor,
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
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: cardBg,
          border: Border.all(
              color: isDark
                  ? const Color(0xFF3C4043).withOpacity(0.15)
                  : iconColor.withOpacity(0.15),
              width: 1),
          borderRadius: BorderRadius.circular(24),
          boxShadow: premiumShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(title,
                      style: TextStyle(
                          color: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.color
                              ?.withOpacity(0.6),
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5),
                      overflow: TextOverflow.ellipsis),
                ),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                      color: bgColor, borderRadius: BorderRadius.circular(12)),
                  child: Icon(icon, color: iconColor, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(value,
                style: TextStyle(
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                    fontSize: 30,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -1.0),
                overflow: TextOverflow.ellipsis),
            const SizedBox(height: 8),
            Text(subtitle,
                style: TextStyle(
                    color: subtitleColor ?? Colors.grey.shade500,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  Widget _buildFiltersBarPC() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: cardBg,
        border: Border.all(color: glassBorder, width: 1),
        borderRadius: BorderRadius.circular(24),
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
      child: Row(
        children: [
          // ── Inline Search ──────────────────────────────────────
          SizedBox(
            width: 260,
            height: 38,
            child: TextField(
              controller: _searchController,
              onChanged: (v) => setState(() => _search = v.toLowerCase()),
              style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 13),
              decoration: InputDecoration(
                hintText: 'Search ingredients…',
                hintStyle:
                    TextStyle(color: Theme.of(context).hintColor, fontSize: 13),
                prefixIcon: Icon(Icons.search,
                    color: Theme.of(context).hintColor, size: 18),
                suffixIcon: _search.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.close,
                            color: Theme.of(context).hintColor, size: 16),
                        onPressed: () => setState(() {
                          _search = '';
                          _searchController.clear();
                        }),
                      )
                    : null,
                filled: true,
                fillColor:
                    isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
                contentPadding:
                    const EdgeInsets.symmetric(vertical: 0, horizontal: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(
                      color: Theme.of(context).colorScheme.primary, width: 2),
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          Container(
              height: 28, width: 1, color: Theme.of(context).dividerColor),
          const SizedBox(width: 16),
          Text('FILTERS:',
              style: TextStyle(
                  color: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.color
                      ?.withOpacity(0.5),
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.0)),
          const SizedBox(width: 12),
          _buildFilterDropdown(
            label: 'Category',
            value: _selectedCategory,
            items: ['all', ...IngredientModel.categories],
            labelFn: (v) => v == 'all'
                ? 'All Categories'
                : IngredientModel.categoryLabel(v),
            onChanged: (v) => setState(() => _selectedCategory = v ?? 'all'),
          ),
          const SizedBox(width: 12),
          _buildFilterDropdown(
            label: 'Status',
            value: _filter,
            items: ['all', 'low', 'out', 'expiring'],
            labelFn: (v) {
              if (v == 'all') return 'All Status';
              if (v == 'low') return 'Low Stock';
              if (v == 'out') return 'Out of Stock';
              if (v == 'expiring') return 'Expiring Soon';
              return v;
            },
            onChanged: (v) => setState(() => _filter = v ?? 'all'),
          ),
          const Spacer(),
          // ── Active filter chip ─────────────────────────────────
          if (_search.isNotEmpty ||
              _filter != 'all' ||
              _selectedCategory != 'all')
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: ActionChip(
                avatar: const Icon(Icons.clear, size: 14, color: Colors.white),
                label: const Text('Clear All',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600)),
                backgroundColor: Theme.of(context).colorScheme.primary,
                side: BorderSide.none,
                onPressed: () => setState(() {
                  _search = '';
                  _searchController.clear();
                  _filter = 'all';
                  _selectedCategory = 'all';
                }),
              ),
            ),
          GestureDetector(
            onTap: () => setState(() => _isGridView = false),
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: !_isGridView
                    ? Theme.of(context).colorScheme.primary.withOpacity(0.2)
                    : (Theme.of(context).brightness == Brightness.dark
                        ? Colors.white.withOpacity(0.02)
                        : Colors.white),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                    color: !_isGridView
                        ? Colors.transparent
                        : Theme.of(context).dividerColor),
              ),
              child: Icon(Icons.view_list,
                  color: !_isGridView
                      ? Theme.of(context).colorScheme.primary
                      : (Theme.of(context).brightness == Brightness.dark
                          ? Colors.white.withOpacity(0.4)
                          : Colors.grey.shade400),
                  size: 18),
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () => setState(() => _isGridView = true),
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: _isGridView
                    ? Theme.of(context).colorScheme.primary.withOpacity(0.2)
                    : (Theme.of(context).brightness == Brightness.dark
                        ? Colors.white.withOpacity(0.02)
                        : Colors.white),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                    color: _isGridView
                        ? Colors.transparent
                        : Theme.of(context).dividerColor),
              ),
              child: Icon(Icons.grid_view,
                  color: _isGridView
                      ? Theme.of(context).colorScheme.primary
                      : (Theme.of(context).brightness == Brightness.dark
                          ? Colors.white.withOpacity(0.4)
                          : Colors.grey.shade400),
                  size: 18),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterDropdown({
    required String label,
    required String value,
    required List<String> items,
    required String Function(String) labelFn,
    required void Function(String?) onChanged,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final safeItems = SafeDropdown.uniqueItems<String>(
      items.map((String item) {
        return DropdownMenuItem<String>(
            value: item, child: Text(labelFn(item)));
      }),
    );
    final safeValue = SafeDropdown.value<String>(value, safeItems) ??
        SafeDropdown.fallbackValue(safeItems);
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
        border: Border.all(
            color: isDark
                ? const Color(0xFF3C4043).withOpacity(0.15)
                : Colors.black.withOpacity(0.06)),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$label: ',
              style: TextStyle(
                  color: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.color
                      ?.withOpacity(0.5),
                  fontSize: 12)),
          DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: safeValue,
              icon: Icon(Icons.expand_more,
                  color: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.color
                      ?.withOpacity(0.6),
                  size: 16),
              style: TextStyle(
                  color: Theme.of(context)
                      .textTheme
                      .bodyLarge
                      ?.color
                      ?.withOpacity(0.87),
                  fontSize: 13,
                  fontWeight: FontWeight.w600),
              onChanged: safeItems.isEmpty ? null : onChanged,
              items: safeItems,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInventoryTable(
    List<IngredientModel> ingredients,
    List<RecipeModel> recipes,
    UserScopeService userScope,
    List<String> branchIds,
    bool canRestock,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        border: Border.all(color: glassBorder, width: 1),
        borderRadius: BorderRadius.circular(24),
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
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: 1400,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    color:
                        Theme.of(context).colorScheme.primary.withOpacity(0.05),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 16),
                    child: Row(
                      children: [
                        _buildTableHeaderCell('Ingredient / SKU', 280),
                        _buildTableHeaderCell('Category', 110),
                        _buildTableHeaderCell('On-Hand', 130),
                        _buildTableHeaderCell('Reserved', 120),
                        _buildTableHeaderCell('Available', 130),
                        _buildTableHeaderCell('Min Threshold', 120),
                        _buildTableHeaderCell('Unit Cost', 110),
                        _buildTableHeaderCell('Allergens', 100),
                        _buildTableHeaderCell('Expiry / Status', 130),
                        _buildTableHeaderCell('Actions', 160,
                            alignment: Alignment.centerRight),
                      ],
                    ),
                  ),
                  ...ingredients.map((i) => _buildTableRowPC(
                      context: context,
                      ingredient: i,
                      recipes: recipes,
                      userScope: userScope,
                      branchIds: branchIds,
                      canRestock: canRestock)),
                ],
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            decoration: BoxDecoration(
                border: Border(
                    top: BorderSide(color: Theme.of(context).dividerColor))),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                RichText(
                  text: TextSpan(
                      style: TextStyle(
                          color: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.color
                              ?.withOpacity(0.6),
                          fontSize: 13,
                          fontWeight: FontWeight.w500),
                      children: [
                        const TextSpan(text: 'Showing total '),
                        TextSpan(
                            text: '${ingredients.length}',
                            style: TextStyle(
                                color: Theme.of(context)
                                    .textTheme
                                    .bodyLarge
                                    ?.color
                                    ?.withOpacity(0.87),
                                fontWeight: FontWeight.bold)),
                        const TextSpan(text: ' entries'),
                      ]),
                ),
                // Legend for reservation indicator
                Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: Colors.orange.shade400,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Reserved = locked for bulk/event orders',
                      style: TextStyle(
                          color: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.color
                              ?.withOpacity(0.5),
                          fontSize: 12),
                    ),
                  ],
                ),
              ],
            ),
          )
        ],
      ),
    );
  }

  Widget _buildTableHeaderCell(String text, double width,
      {Alignment alignment = Alignment.centerLeft}) {
    return SizedBox(
      width: width,
      child: Align(
        alignment: alignment,
        child: Text(
          text.toUpperCase(),
          style: TextStyle(
              color: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.color
                  ?.withOpacity(0.5),
              fontSize: 12,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.5),
        ),
      ),
    );
  }

  Widget _buildTableRowPC({
    required BuildContext context,
    required IngredientModel ingredient,
    required List<RecipeModel> recipes,
    required UserScopeService userScope,
    required List<String> branchIds,
    required bool canRestock,
  }) {
    final i = ingredient;
    final catIcon = _getCategoryIcon(i.category);
    final catColor = _getCategoryColor(i.category);
    final stock = i.getStockForBranches(branchIds);
    final minThreshold = i.getMinThresholdForBranches(branchIds);

    final stockPercent =
        minThreshold > 0 ? (stock / (minThreshold * 2)).clamp(0.0, 1.0) : 1.0;

    Color stockColor = Colors.green;
    if (i.isOutOfStockForBranches(branchIds)) {
      stockColor = Colors.red;
    } else if (i.isLowStockForBranches(branchIds)) stockColor = Colors.orange;

    IconData expiryIcon = Icons.event_available;
    Color expiryColor = Colors.grey.shade500;
    String expiryText = '-';
    String statusStr = 'Good';

    if (i.isPerishable) {
      final currentExpiryDate = i.getEarliestExpiryDateForBranches(branchIds);

      if (i.isExpiredForBranches(branchIds)) {
        expiryIcon = Icons.error_outline;
        expiryColor = Colors.red;
        expiryText = 'Expired';
        statusStr = 'Discard needed';
      } else if (i.isExpiringSoonForBranches(branchIds)) {
        expiryIcon = Icons.alarm;
        expiryColor = Colors.orange.shade700;
        expiryText = 'Expiring Soon';
        statusStr = 'Urgent update';
      } else if (currentExpiryDate != null) {
        expiryColor = Colors.green.shade600;
        expiryText =
            '${currentExpiryDate.day}/${currentExpiryDate.month}/${currentExpiryDate.year}';
        statusStr = 'Fresh';
      } else if (i.shelfLifeDays != null) {
        expiryIcon = Icons.timer_outlined;
        expiryText = '${i.shelfLifeDays} days';
        statusStr = 'Active';
      }
    }

    // Determine left-border accent colour for stock indicators
    Color? rowAccentColor;
    if (i.isOutOfStockForBranches(branchIds)) {
      rowAccentColor = Colors.red.shade400;
    } else if (i.isLowStockForBranches(branchIds))
      rowAccentColor = Colors.orange.shade400;

    return Material(
      // FIX C4: The previous ternary had a dead second branch (Brightness.dark
      // was checked twice, so the Color(0xFF303134) path was unreachable).
      color: Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF303134)
          : Colors.white,
      child: InkWell(
        onTap: () => _openEditIngredientForm(context, i),
        child: Container(
          decoration: BoxDecoration(
              border: Border(
            bottom: BorderSide(color: Theme.of(context).dividerColor),
            left: rowAccentColor != null
                ? BorderSide(color: rowAccentColor, width: 4)
                : BorderSide.none,
          )),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Row(
            children: [
              SizedBox(
                width: 280,
                child: Row(
                  children: [
                    _buildAvatarPC(i, catColor, catIcon),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(i.name,
                              style: TextStyle(
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyLarge
                                      ?.color
                                      ?.withOpacity(0.87),
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              if (i.sku?.isNotEmpty == true) ...[
                                Text('SKU: ${i.sku}',
                                    style: TextStyle(
                                        color: Theme.of(context)
                                            .textTheme
                                            .bodyMedium
                                            ?.color
                                            ?.withOpacity(0.5),
                                        fontSize: 12)),
                                Container(
                                    width: 4,
                                    height: 4,
                                    margin: const EdgeInsets.symmetric(
                                        horizontal: 6),
                                    decoration: BoxDecoration(
                                        color: Colors.grey.shade300,
                                        shape: BoxShape.circle)),
                              ],
                              if (i.barcode?.isNotEmpty == true)
                                Text('BC: ${i.barcode}',
                                    style: TextStyle(
                                        color: Theme.of(context)
                                            .textTheme
                                            .bodyMedium
                                            ?.color
                                            ?.withOpacity(0.5),
                                        fontSize: 12)),
                            ],
                          ),
                          // Per-branch chips when "All Branches" is selected
                          if (branchIds.length > 1) ...[
                            const SizedBox(height: 4),
                            ..._buildPerBranchStockChips(i, branchIds),
                          ],
                        ],
                      ),
                    )
                  ],
                ),
              ),
              // Category
              SizedBox(
                width: 110,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                        color: catColor.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: catColor.withOpacity(0.2))),
                    child: Text(
                        IngredientModel.categoryLabel(i.category).toUpperCase(),
                        style: TextStyle(
                            color: catColor,
                            fontSize: 12,
                            fontWeight: FontWeight.bold)),
                  ),
                ),
              ),
              // ── On-Hand ──
              SizedBox(
                width: 130,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${stock.toStringAsFixed(2)} ${i.unit}',
                      style: TextStyle(
                          color: Theme.of(context)
                              .textTheme
                              .bodyLarge
                              ?.color
                              ?.withOpacity(0.87),
                          fontSize: 13,
                          fontWeight: FontWeight.bold),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Container(
                      height: 4,
                      decoration: BoxDecoration(
                          color: Theme.of(context).dividerColor,
                          borderRadius: BorderRadius.circular(2)),
                      child: Row(
                        children: [
                          Expanded(
                              flex: (stockPercent * 100).toInt(),
                              child: Container(
                                  decoration: BoxDecoration(
                                      color: stockColor,
                                      borderRadius: BorderRadius.circular(2)))),
                          Expanded(
                              flex: ((1 - stockPercent) * 100)
                                  .toInt()
                                  .clamp(0, 100),
                              child: Container())
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              // ── Reserved ──
              SizedBox(
                width: 120,
                child: () {
                  final reserved = i.getReservedForBranches(branchIds);
                  if (reserved <= 0) {
                    return Text('-',
                        style: TextStyle(
                            color: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.color
                                ?.withOpacity(0.3),
                            fontSize: 13));
                  }
                  return Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.orange.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                              color: Colors.orange.withOpacity(0.35)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.lock_outline,
                                size: 11, color: Colors.orange.shade700),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                '${reserved.toStringAsFixed(2)} ${i.unit}',
                                style: TextStyle(
                                    color: Colors.orange.shade800,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                }(),
              ),
              // ── Available ──
              SizedBox(
                width: 130,
                child: () {
                  final available = i.getAvailableForBranches(branchIds);
                  final expired = i.getExpiredStockForBranches(branchIds);
                  final unknown = i.getUnknownExpiryStockForBranches(branchIds);
                  final isOos = i.isOutOfStockForBranches(branchIds);
                  final isLow = i.isLowStockForBranches(branchIds);
                  final avColor = isOos
                      ? Colors.red
                      : isLow
                          ? Colors.orange
                          : Colors.green.shade600;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        UnitUtils.formatQuantity(available, i.unit),
                        style: TextStyle(
                            color: avColor,
                            fontSize: 13,
                            fontWeight: FontWeight.w700),
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (isOos)
                        Text('OUT OF STOCK',
                            style: TextStyle(
                                color: Colors.red.shade700,
                                fontSize: 12,
                                fontWeight: FontWeight.bold))
                      else if (isLow)
                        Text('LOW STOCK',
                            style: TextStyle(
                                color: Colors.orange.shade700,
                                fontSize: 12,
                                fontWeight: FontWeight.bold)),
                      if (i.isPerishable && expired > 0)
                        Text(
                          'Expired ${UnitUtils.formatQuantity(expired, i.unit)}',
                          style: TextStyle(
                              color: Colors.red.shade600,
                              fontSize: 11,
                              fontWeight: FontWeight.w600),
                          overflow: TextOverflow.ellipsis,
                        ),
                      if (i.isPerishable && unknown > 0)
                        Text(
                          'Missing expiry ${UnitUtils.formatQuantity(unknown, i.unit)}',
                          style: TextStyle(
                              color: Colors.amber.shade800,
                              fontSize: 11,
                              fontWeight: FontWeight.w600),
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  );
                }(),
              ),
              // ── Min Threshold ──
              SizedBox(
                width: 120,
                child: Text(
                  UnitUtils.formatQuantity(minThreshold, i.unit),
                  style: TextStyle(
                      color: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.color
                          ?.withOpacity(0.55),
                      fontSize: 12),
                ),
              ),

              SizedBox(
                width: 110,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(CurrencyFormatter.format(i.costPerUnit),
                        style: TextStyle(
                            color: Theme.of(context)
                                .textTheme
                                .bodyLarge
                                ?.color
                                ?.withOpacity(0.87),
                            fontSize: 13,
                            fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text('Per ${i.unit}',
                        style: TextStyle(
                            color: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.color
                                ?.withOpacity(0.5),
                            fontSize: 12)),
                  ],
                ),
              ),
              SizedBox(
                width: 100,
                child: i.allergenTags.isEmpty
                    ? Container(
                        width: 20,
                        height: 20,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.grey.shade300)),
                        child: Text('-',
                            style: TextStyle(
                                color: Colors.grey.shade400,
                                fontSize: 12,
                                fontWeight: FontWeight.bold)))
                    : Tooltip(
                        message: i.allergenTags
                            .map((a) => IngredientModel.allergenLabel(a))
                            .join(', '),
                        // FIX M5: show all allergen tags (not just the first one)
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: i.allergenTags
                              .map((a) => Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                        color: Colors.blue.shade50,
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                            color: Colors.blue.shade200)),
                                    child: Text(
                                        IngredientModel.allergenLabel(a)
                                            .toUpperCase(),
                                        style: TextStyle(
                                            color: Colors.blue.shade800,
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold)),
                                  ))
                              .toList(),
                        ),
                      ),
              ),
              SizedBox(
                width: 130,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(expiryIcon, size: 14, color: expiryColor),
                        const SizedBox(width: 6),
                        Text(expiryText,
                            style: TextStyle(
                                color: expiryColor,
                                fontSize: 12,
                                fontWeight: FontWeight.w700)),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(statusStr.toUpperCase(),
                        style: TextStyle(
                            color: expiryColor.withOpacity(0.8),
                            fontSize: 12,
                            fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
              SizedBox(
                width: 160,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      // Restock button – shown prominently for out-of-stock/low-stock
                      if (canRestock &&
                          (i.isOutOfStockForBranches(branchIds) ||
                              i.isLowStockForBranches(branchIds)))
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: ElevatedButton.icon(
                            onPressed: () =>
                                _openRestockOrder(context, i, branchIds),
                            icon: const Icon(Icons.add_shopping_cart, size: 12),
                            label: const Text('Restock',
                                style: TextStyle(
                                    fontSize: 12, fontWeight: FontWeight.bold)),
                            style: ElevatedButton.styleFrom(
                              backgroundColor:
                                  i.isOutOfStockForBranches(branchIds)
                                      ? Colors.red.shade600
                                      : Colors.orange.shade600,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 6),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8)),
                              elevation: 0,
                            ),
                          ),
                        ),
                      IconButton(
                        icon: Icon(Icons.edit,
                            size: 18, color: Colors.blue.shade400),
                        onPressed: () => _openEditIngredientForm(context, i),
                        tooltip: 'Edit Details',
                        splashRadius: 20,
                      ),
                      IconButton(
                        icon: Icon(Icons.iso,
                            size: 18, color: Colors.deepPurple.shade300),
                        onPressed: () => _openAdjustmentSheet(
                            context, i, userScope, branchIds),
                        tooltip: 'Adjust Stock',
                        splashRadius: 20,
                      ),
                      IconButton(
                        icon: Icon(Icons.history,
                            size: 18, color: Colors.grey.shade400),
                        onPressed: () => _showMovementHistory(
                            context, i.name, i.id, i.unit, branchIds),
                        tooltip: 'History Logs',
                        splashRadius: 20,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAvatarPC(IngredientModel i, Color catColor, IconData catIcon) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: catColor.withOpacity(0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: catColor.withOpacity(0.2)),
      ),
      clipBehavior: Clip.antiAlias,
      child: AppCachedImage(
        imageUrl: i.imageUrl,
        fit: BoxFit.cover,
        fallbackIcon: catIcon,
        fallbackColor: catColor,
        backgroundColor: catColor.withOpacity(0.08),
      ),
    );
  }

  IconData _getCategoryIcon(String cat) {
    switch (cat) {
      case 'produce':
        return Icons.eco_outlined;
      case 'dairy':
        return Icons.egg_outlined;
      case 'meat':
        return Icons.kebab_dining_outlined;
      case 'spices':
        return Icons.grain_outlined;
      case 'dry_goods':
        return Icons.inventory_2_outlined;
      case 'beverages':
        return Icons.local_drink_outlined;
      default:
        return Icons.category_outlined;
    }
  }

  Color _getCategoryColor(String cat) {
    switch (cat) {
      case 'produce':
        return Colors.green.shade600;
      case 'dairy':
        return Colors.blue.shade600;
      case 'meat':
        return Colors.red.shade600;
      case 'spices':
        return Colors.orange.shade600;
      case 'dry_goods':
        return Colors.brown.shade500;
      case 'beverages':
        return Colors.cyan.shade600;
      default:
        return Colors.deepPurple.shade500;
    }
  }

  Widget _buildInventoryGridPC(
    List<IngredientModel> ingredients,
    List<RecipeModel> recipes,
    UserScopeService userScope,
    List<String> branchIds,
  ) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: ingredients.length,
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 350,
        mainAxisSpacing: 24,
        crossAxisSpacing: 24,
        childAspectRatio: 0.95,
      ),
      itemBuilder: (context, index) {
        return _buildGridCardPC(
          context: context,
          ingredient: ingredients[index],
          recipes: recipes,
          userScope: userScope,
          branchIds: branchIds,
        );
      },
    );
  }

  Widget _buildGridCardPC({
    required BuildContext context,
    required IngredientModel ingredient,
    required List<RecipeModel> recipes,
    required UserScopeService userScope,
    required List<String> branchIds,
  }) {
    final i = ingredient;
    final catIcon = _getCategoryIcon(i.category);
    final catColor = _getCategoryColor(i.category);
    final stock = i.getStockForBranches(branchIds);
    final minThreshold = i.getMinThresholdForBranches(branchIds);

    final stockPercent =
        minThreshold > 0 ? (stock / (minThreshold * 2)).clamp(0.0, 1.0) : 1.0;

    Color stockColor = Colors.green;
    if (i.isOutOfStockForBranches(branchIds)) {
      stockColor = Colors.red;
    } else if (i.isLowStockForBranches(branchIds)) stockColor = Colors.orange;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _openEditIngredientForm(context, i),
        borderRadius: BorderRadius.circular(16),
        child: Container(
          decoration: BoxDecoration(
            // FIX C4: second occurrence of dead-code dark mode color
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF303134)
                : Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Theme.of(context).dividerColor),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.02),
                blurRadius: 10,
                offset: const Offset(0, 4),
              )
            ],
          ),
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildAvatarPC(i, catColor, catIcon),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          i.name,
                          style: TextStyle(
                              color: Theme.of(context)
                                  .textTheme
                                  .bodyLarge
                                  ?.color
                                  ?.withOpacity(0.87),
                              fontSize: 16,
                              fontWeight: FontWeight.bold),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${stock.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')} ${i.unit} in stock',
                          style: TextStyle(
                              color: stockColor,
                              fontSize: 13,
                              fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon:
                        Icon(Icons.edit, size: 20, color: Colors.blue.shade400),
                    onPressed: () => _openEditIngredientForm(context, i),
                    constraints: const BoxConstraints(),
                    padding: EdgeInsets.zero,
                    splashRadius: 20,
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Text('SKU:',
                      style: TextStyle(
                          color: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.color
                              ?.withOpacity(0.5),
                          fontSize: 12)),
                  const Spacer(),
                  Flexible(
                    child: Text(i.sku?.isNotEmpty == true ? i.sku! : '-',
                        style: TextStyle(
                            color: Theme.of(context)
                                .textTheme
                                .bodyLarge
                                ?.color
                                ?.withOpacity(0.87),
                            fontSize: 12,
                            fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text('Cost:',
                      style: TextStyle(
                          color: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.color
                              ?.withOpacity(0.5),
                          fontSize: 12)),
                  const Spacer(),
                  Flexible(
                    child: Text(
                        'QAR ${i.costPerUnit.toStringAsFixed(2)} / ${i.unit}',
                        style: TextStyle(
                            color: Theme.of(context)
                                .textTheme
                                .bodyLarge
                                ?.color
                                ?.withOpacity(0.87),
                            fontSize: 12,
                            fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text('Category:',
                      style: TextStyle(
                          color: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.color
                              ?.withOpacity(0.5),
                          fontSize: 12)),
                  const Spacer(),
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: catColor.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        IngredientModel.categoryLabel(i.category).toUpperCase(),
                        style: TextStyle(
                            color: catColor,
                            fontSize: 12,
                            fontWeight: FontWeight.bold),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
              const Spacer(),
              Container(
                height: 6,
                decoration: BoxDecoration(
                    color: Theme.of(context).dividerColor,
                    borderRadius: BorderRadius.circular(3)),
                child: Row(
                  children: [
                    Expanded(
                        flex: (stockPercent * 100).toInt(),
                        child: Container(
                            decoration: BoxDecoration(
                                color: stockColor,
                                borderRadius: BorderRadius.circular(3)))),
                    Expanded(
                        flex: ((1 - stockPercent) * 100).toInt().clamp(0, 100),
                        child: Container())
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _openAdjustmentSheet(
                          context, i, userScope, branchIds),
                      icon: Icon(Icons.iso,
                          size: 16, color: Colors.deepPurple.shade300),
                      label: Text('Adjust',
                          style: TextStyle(
                              color: Colors.deepPurple.shade400, fontSize: 12)),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        side: BorderSide(color: Colors.deepPurple.shade100),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () => _showMovementHistory(
                        context, i.name, i.id, i.unit, branchIds),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.all(8),
                      side: BorderSide(color: Theme.of(context).dividerColor),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                    ),
                    child: Icon(Icons.history,
                        size: 16,
                        color: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.color
                            ?.withOpacity(0.5)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ─── END PC LAYOUT ───────────────────────────────────────────────────────────

  Widget _buildTopControls() {
    return Container(
      color: Theme.of(context).brightness == Brightness.dark
          ? Colors.white.withOpacity(0.02)
          : Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF303134)
              : Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        children: [
          TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'Search ingredients...',
              prefixIcon:
                  Icon(Icons.search_rounded, color: Colors.deepPurple.shade300),
              filled: true,
              fillColor: Colors.grey[100],
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
            ),
            onChanged: (v) => setState(() => _search = v.toLowerCase()),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                _filterChip('all', 'All'),
                _filterChip('low', 'Low Stock'),
                _filterChip('out', 'Out of Stock'),
                _filterChip('expiring', 'Expiring Soon'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAlertBanner(
      List<IngredientModel> allItems, List<String> branchIds) {
    final outOfStock =
        allItems.where((i) => i.isOutOfStockInAnyBranch(branchIds)).length;
    final lowStock =
        allItems.where((i) => i.isLowStockInAnyBranch(branchIds)).length;
    // FIX M6: include expiring-soon count in the banner so staff are aware
    // of expiry warnings without having to open individual cards.
    final expiringSoon =
        allItems.where((i) => i.isExpiringSoonForBranches(branchIds)).length;

    // Build summary message
    final parts = <String>[
      if (outOfStock > 0) '$outOfStock out of stock',
      if (lowStock > 0) '$lowStock low on stock',
      if (expiringSoon > 0) '$expiringSoon expiring soon',
    ];
    final summaryText = '${parts.join(', ')}. Tap to review.';

    // Choose colour: red for critical (out-of-stock), amber for warnings.
    final isCritical = outOfStock > 0;
    final borderColor =
        isCritical ? Colors.red.shade200 : Colors.amber.shade400;
    final bgColor = isCritical ? Colors.red.shade50 : Colors.amber.shade50;
    final iconColor = isCritical ? Colors.red.shade700 : Colors.amber.shade800;
    final titleColor = isCritical ? Colors.red.shade900 : Colors.amber.shade900;
    final textColor = isCritical ? Colors.red.shade800 : Colors.amber.shade800;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            setState(() {
              _filter = outOfStock > 0
                  ? 'out'
                  : expiringSoon > 0
                      ? 'expiring'
                      : 'low';
            });
          },
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: iconColor, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Stock Warning',
                        style: TextStyle(
                          color: titleColor,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        summaryText,
                        style: TextStyle(color: textColor, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: borderColor),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterChip(String value, String label) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final selected = _filter == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        selected: selected,
        showCheckmark: false,
        onSelected: (_) => setState(() => _filter = value),
        label: Text(label, style: const TextStyle(fontSize: 12)),
        color: WidgetStateProperty.resolveWith((states) {
          return states.contains(WidgetState.selected)
              ? primary
              : primary.withOpacity(0.2);
        }),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: selected ? primary : primary.withOpacity(0.4),
          ),
        ),
        labelStyle: TextStyle(
          color: selected ? Colors.white : primary,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }

  List<IngredientModel> _filterItems(
      List<IngredientModel> all, List<String> branchIds) {
    final filtered = all.where((i) {
      final matchSearch = _search.isEmpty ||
          i.name.toLowerCase().contains(_search) ||
          (i.sku != null && i.sku!.toLowerCase().contains(_search)) ||
          (i.barcode != null && i.barcode!.toLowerCase().contains(_search));
      if (!matchSearch) return false;
      if (_selectedCategory != 'all' && i.category != _selectedCategory) {
        return false;
      }

      switch (_filter) {
        case 'low':
          return i.isLowStockInAnyBranch(branchIds);
        case 'out':
          return i.isOutOfStockInAnyBranch(branchIds);
        case 'expiring':
          // FIX M7: Only show truly expiring-soon items under this filter;
          // already-expired items are a separate concern (use the 'out' filter
          // or the dedicated expiry view).
          return i.isExpiringSoonForBranches(branchIds);
        case 'expired':
          return i.isExpiredForBranches(branchIds);
        default:
          return true;
      }
    }).toList();

    // Sort: out-of-stock first → low-stock → the rest (alphabetical within groups)
    filtered.sort((a, b) {
      int priority(IngredientModel item) {
        if (item.isOutOfStockInAnyBranch(branchIds)) return 0;
        if (item.isLowStockInAnyBranch(branchIds)) return 1;
        return 2;
      }

      final pa = priority(a), pb = priority(b);
      if (pa != pb) return pa.compareTo(pb);
      return a.name.compareTo(b.name);
    });
    return filtered;
  }

  Future<void> _openRestockOrder(BuildContext context,
      IngredientModel ingredient, List<String> branchIds) async {
    final canRestock = FeatureAccessMatrix.forTab(
      AppTab.purchases,
    ).allowsOperational(context.read<AppFeatureService>());
    if (!canRestock) {
      showAppErrorDialog(
        context,
        Exception('Purchase Orders is not enabled for this tier.'),
        title: 'Notice',
      );
      return;
    }

    // FIX H9: if no selected branch intersects with the ingredient's branch list,
    // fall back to the ingredient's own branch list (handles global ingredients
    // or ingredients with an out-of-date branchIds field).
    final intersected = branchIds
        .where((id) => ingredient.branchIds.contains(id))
        .toSet()
        .toList();

    final candidates = intersected.isNotEmpty
        ? intersected
        : (ingredient.branchIds.isNotEmpty
            ? ingredient.branchIds
            : branchIds.toList());

    if (candidates.isEmpty) {
      _showSnackBar(
        'No branch is available for ${ingredient.name}.',
        backgroundColor: Colors.orange,
      );
      return;
    }

    final targetBranchId = candidates.length == 1
        ? candidates.first
        : await _selectRestockBranch(context, ingredient, candidates);

    if (targetBranchId == null || !context.mounted) return;

    final restockQty = _suggestRestockQty(ingredient, targetBranchId);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CreatePurchaseOrderScreen(
          prefilledIngredient: ingredient.id,
          prefilledIngredientName: ingredient.name,
          prefilledUnit: ingredient.unit,
          prefilledCost: ingredient.costPerUnit,
          prefilledQty: restockQty,
          prefilledSupplierId: ingredient.supplierIds.isNotEmpty
              ? ingredient.supplierIds.first
              : null,
          branchIdsOverride: [targetBranchId],
        ),
      ),
    );
  }

  Future<String?> _selectRestockBranch(BuildContext context,
      IngredientModel ingredient, List<String> branchIds) {
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);

    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Choose branch'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'All Branches is selected. Choose the branch for this purchase order.',
                style: TextStyle(color: Colors.grey.shade700),
              ),
              const SizedBox(height: 16),
              ...branchIds.map((branchId) {
                final stock = ingredient.getStock(branchId);
                final threshold = ingredient.getMinThreshold(branchId);
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.storefront_outlined,
                      color: Color(0xFF8AB4F8)),
                  title: Text(branchFilter.getBranchName(branchId)),
                  subtitle: Text(
                    'Stock ${stock.toStringAsFixed(1)} ${ingredient.unit} | Min ${threshold.toStringAsFixed(1)}',
                  ),
                  onTap: () => Navigator.pop(dialogContext, branchId),
                );
              }),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  double _suggestRestockQty(IngredientModel ingredient, String branchId) {
    final stock = ingredient.getStock(branchId);
    final threshold = ingredient.getMinThreshold(branchId);
    final target =
        threshold > 0 ? threshold * 2 : (stock <= 0 ? 1.0 : stock * 2);
    final needed = target - stock;
    return needed <= 0 ? 1.0 : needed;
  }

  /// Builds small per-branch stock chips for multi-branch display.
  List<Widget> _buildPerBranchStockChips(
      IngredientModel ingredient, List<String> branchIds) {
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final relevantBranches =
        branchIds.where((id) => ingredient.branchIds.contains(id)).toList();
    if (relevantBranches.isEmpty) return [];

    return [
      const SizedBox(height: 6),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: relevantBranches.map((bId) {
          final stock = ingredient.getStock(bId);
          final threshold = ingredient.getMinThreshold(bId);
          Color chipColor;
          if (stock <= 0) {
            chipColor = Colors.red;
          } else if (threshold > 0 && stock <= threshold) {
            chipColor = Colors.orange;
          } else {
            chipColor = Colors.green;
          }
          final branchName = branchFilter.getBranchName(bId);
          final shortName = branchName.length > 10
              ? '${branchName.substring(0, 9)}…'
              : branchName;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: chipColor.withOpacity(0.1),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: chipColor.withOpacity(0.4)),
            ),
            child: Text(
              '$shortName: ${stock.toStringAsFixed(1)}',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: chipColor.withOpacity(0.9)),
            ),
          );
        }).toList(),
      ),
    ];
  }

  Widget _buildIngredientCard(
    BuildContext context,
    IngredientModel i,
    List<RecipeModel> recipes,
    UserScopeService userScope,
    List<String> branchIds,
    bool canRestock,
  ) {
    return Material(
      color: Theme.of(context).brightness == Brightness.dark
          ? Colors.white.withOpacity(0.02)
          : Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF303134)
              : Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        // FIX H7: tapping the card should open the Edit form (same as the
        // PC table row), not the Adjustment sheet.  Adjustment is still
        // reachable via the Restock button / long-press contextual options.
        onTap: () => _openEditIngredientForm(context, i),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF8AB4F8).withOpacity(0.05),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Text(
                            i.name,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                              color: Theme.of(context)
                                  .textTheme
                                  .bodyLarge
                                  ?.color
                                  ?.withOpacity(0.87),
                            ),
                          ),
                        ),
                        // ✅ isGlobal badge
                        if (i.isGlobal)
                          Container(
                            margin: const EdgeInsets.only(left: 6),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.blue.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                  color: Colors.blue.withOpacity(0.3)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.public,
                                    size: 11, color: Colors.blue.shade600),
                                const SizedBox(width: 3),
                                Text(
                                  'Global',
                                  style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.blue.shade700),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        _stockBadge(i, branchIds),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'On-hand: ${i.getStockForBranches(branchIds).toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')} ${i.unit}',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey[700],
                                  fontWeight: FontWeight.bold),
                            ),
                            if (i.isPerishable ||
                                i.getReservedForBranches(branchIds) > 0)
                              Text(
                                'Usable: ${i.getAvailableForBranches(branchIds).toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')} ${i.unit}',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.orange.shade800,
                                    fontWeight: FontWeight.w600),
                              ),
                            if (i.isPerishable &&
                                i.getExpiredStockForBranches(branchIds) > 0)
                              Text(
                                'Expired: ${i.getExpiredStockForBranches(branchIds).toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')} ${i.unit}',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.red.shade700,
                                    fontWeight: FontWeight.w600),
                              ),
                            if (i.isPerishable &&
                                i.getUnknownExpiryStockForBranches(branchIds) >
                                    0)
                              Text(
                                'Missing expiry info: ${UnitUtils.formatQuantity(i.getUnknownExpiryStockForBranches(branchIds), i.unit)}',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.amber.shade800,
                                    fontWeight: FontWeight.w600),
                              ),
                          ],
                        ),
                      ],
                    ),
                    if (i.isExpiringSoonForBranches(branchIds) ||
                        i.isExpiredForBranches(branchIds)) ...[
                      const SizedBox(height: 6),
                      _expiryBadge(i, branchIds),
                      const SizedBox(height: 8),
                      // Extract affected dishes
                      Builder(builder: (context) {
                        final affected = recipes.where((r) {
                          return r.ingredients
                              .any((ri) => ri.ingredientId == i.id);
                        }).toList();

                        if (affected.isEmpty) return const SizedBox.shrink();

                        return Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.red.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.red.shade100),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.warning_amber_rounded,
                                      size: 14, color: Colors.red.shade600),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Affects ${affected.length} Dish${affected.length == 1 ? '' : 'es'}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.red.shade800,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                affected
                                    .map((r) =>
                                        r.linkedMenuItemName?.isNotEmpty == true
                                            ? r.linkedMenuItemName
                                            : r.name)
                                    .join(', '),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.red.shade700,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              ),
              if (canRestock &&
                  (i.isOutOfStockForBranches(branchIds) ||
                      i.isLowStockForBranches(branchIds)))
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: ElevatedButton.icon(
                    onPressed: () => _openRestockOrder(context, i, branchIds),
                    icon: const Icon(Icons.add_shopping_cart, size: 14),
                    label: const Text(
                      'Restock',
                      style:
                          TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: i.isOutOfStockForBranches(branchIds)
                          ? Colors.red.shade600
                          : Colors.orange.shade600,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      elevation: 0,
                    ),
                  ),
                ),
              IconButton(
                onPressed: () => _showMovementHistory(
                    context, i.name, i.id, i.unit, branchIds),
                icon: const Icon(Icons.history, color: Color(0xFF8AB4F8)),
                tooltip: 'View movement history',
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stockBadge(IngredientModel i, List<String> branchIds) {
    if (i.isOutOfStockForBranches(branchIds)) {
      return _badge('Out', Colors.red.shade50, Colors.red);
    }
    if (i.isLowStockForBranches(branchIds)) {
      return _badge('Low', Colors.orange.shade50, Colors.orange.shade700);
    }
    return _badge('OK', Colors.green.shade50, Colors.green.shade700);
  }

  Widget _expiryBadge(IngredientModel i, List<String> branchIds) {
    if (i.isExpiredForBranches(branchIds)) {
      return _badge('Expired', Colors.red.shade50, Colors.red);
    }
    return _badge('Expiring Soon', Colors.orange.shade50, Colors.orange);
  }

  Widget _badge(String text, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: fg.withOpacity(0.3)),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 12, color: fg, fontWeight: FontWeight.w700),
      ),
    );
  }

  Future<void> _openAdjustmentSheet(
    BuildContext context,
    IngredientModel ingredient,
    UserScopeService userScope,
    List<String> branchIds,
  ) async {
    if (!userScope.isSuperAdmin && !userScope.isDevAdmin && userScope.role != 'manager') {
      _showSnackBar('Manual stock adjustments are restricted to managers.');
      return;
    }
    final actionBranchIds = _resolveActionBranchIds(ingredient, branchIds);
    if (actionBranchIds.isEmpty) {
      _showSnackBar('Select a branch before adjusting stock.');
      return;
    }

    final deltaController = TextEditingController();
    final noteController = TextEditingController();
    String reason = 'correction';
    bool saving = false;

    // FIX H8: ensure controllers are always disposed even if showModalBottomSheet
    // throws or completes unexpectedly.
    try {
      await showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withOpacity(0.02)
            : const Color(0xFFF1F5F9),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (ctx) {
          return StatefulBuilder(
            builder: (ctx, setStateSheet) {
              return Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 16,
                  bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ingredient.name,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF8AB4F8),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Current stock: ${ingredient.getStockForBranches(actionBranchIds).toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')} ${ingredient.unit}',
                      style: TextStyle(color: Colors.grey[700]),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: deltaController,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true, signed: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.-]')),
                      ],
                      decoration: const InputDecoration(
                        labelText: 'Adjustment delta (+/-)',
                        hintText: 'e.g. -1.5 or 2',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Builder(builder: (context) {
                      final reasonItems = SafeDropdown.uniqueItems(
                        const <DropdownMenuItem<String>>[
                          DropdownMenuItem(
                              value: 'correction', child: Text('Correction')),
                          DropdownMenuItem(
                              value: 'transfer', child: Text('Transfer')),
                          DropdownMenuItem(
                              value: 'personal_use',
                              child: Text('Personal Use')),
                          DropdownMenuItem(
                              value: 'spoilage', child: Text('Spoilage')),
                          DropdownMenuItem(
                              value: 'other', child: Text('Other')),
                        ],
                      );
                      return DropdownButtonFormField<String>(
                        value: SafeDropdown.value(
                          reason,
                          reasonItems,
                          fallback: 'correction',
                        ),
                        items: reasonItems,
                        onChanged: (v) =>
                            setStateSheet(() => reason = v ?? reason),
                        decoration: const InputDecoration(labelText: 'Reason'),
                      );
                    }),
                    const SizedBox(height: 10),
                    TextField(
                      controller: noteController,
                      decoration: const InputDecoration(
                        labelText: 'Note (optional)',
                      ),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: saving
                            ? null
                            : () async {
                                final delta = double.tryParse(
                                    deltaController.text.trim());
                                if (delta == null || delta == 0) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content:
                                          Text('Enter a non-zero adjustment'),
                                      backgroundColor: Colors.orange,
                                    ),
                                  );
                                  return;
                                }
                                setStateSheet(() => saving = true);
                                try {
                                  await _service.manualAdjustStock(
                                    ingredientId: ingredient.id,
                                    branchIds: actionBranchIds,
                                    delta: delta,
                                    reason: reason,
                                    recordedBy:
                                        userScope.userIdentifier.isNotEmpty
                                            ? userScope.userIdentifier
                                            : (userScope.userEmail.isNotEmpty
                                                ? userScope.userEmail
                                                : 'system'),
                                    recordedByName:
                                        userScope.displayName.isNotEmpty
                                            ? userScope.displayName
                                            : (userScope.userEmail.isNotEmpty
                                                ? userScope.userEmail
                                                : userScope.userIdentifier),
                                    recordedByEmail: userScope.userEmail,
                                    recordedByUid: userScope.userIdentifier,
                                    note: noteController.text.trim(),
                                  );
                                  if (context.mounted) {
                                    Navigator.pop(ctx);
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content:
                                            Text('Stock adjusted successfully'),
                                        backgroundColor: Colors.green,
                                      ),
                                    );
                                  }
                                } catch (e) {
                                  if (context.mounted) {
                                    await showAppErrorDialog(
                                      context,
                                      Exception(
                                          InventoryService.displayError(e)),
                                      title: 'Notice',
                                    );
                                  }
                                } finally {
                                  if (ctx.mounted) {
                                    setStateSheet(() => saving = false);
                                  }
                                }
                              },
                        child: saving
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  color: Theme.of(context).brightness ==
                                          Brightness.dark
                                      ? Colors.white.withOpacity(0.02)
                                      : Theme.of(context).brightness ==
                                              Brightness.dark
                                          ? const Color(0xFF303134)
                                          : Colors.white,
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text('Confirm Adjustment'),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    } finally {
      deltaController.dispose();
      noteController.dispose();
    }
  }

  void _showMovementHistory(
    BuildContext context,
    String ingredientName,
    String ingredientId,
    String unit,
    List<String> branchIds,
  ) {
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? Colors.white.withOpacity(0.02)
          : const Color(0xFFF1F5F9),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '$ingredientName Movement History',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF8AB4F8),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: StreamBuilder<List<Map<String, dynamic>>>(
                stream: _service.streamIngredientMovements(
                  branchIds,
                  ingredientId,
                  isSuperAdmin: userScope.isSuperAdmin,
                ),
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Center(
                      child:
                          CircularProgressIndicator(color: Color(0xFF8AB4F8)),
                    );
                  }
                  if (snapshot.hasError) {
                    return LargeScreenErrorState(
                      title: 'Movement history could not load',
                      message:
                          'Refresh this ingredient. If history still does not load, contact an admin.',
                      source: 'IngredientStockListScreen.movementHistory',
                      error: snapshot.error,
                      compact: true,
                    );
                  }
                  final rows = snapshot.data ?? [];
                  if (rows.isEmpty) {
                    return const Center(
                      child: Text('No movements found.'),
                    );
                  }
                  return ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount: rows.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final m = rows[i];
                      final qty = (m['quantity'] as num?)?.toDouble() ?? 0;
                      final createdAt =
                          SafeFirestoreValue.timestamp(m['createdAt']);
                      return Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Theme.of(context).scaffoldBackgroundColor,
                          borderRadius: BorderRadius.circular(12),
                          border:
                              Border.all(color: Theme.of(context).dividerColor),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 9,
                              height: 9,
                              decoration: BoxDecoration(
                                color: qty >= 0 ? Colors.green : Colors.red,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    (m['movementType'] ?? '').toString(),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    createdAt?.toLocal().toString() ?? '-',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey[600],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Text(
                              UnitUtils.formatQuantity(qty, unit, signed: true),
                              style: TextStyle(
                                color: qty >= 0 ? Colors.green : Colors.red,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<String> _resolveActionBranchIds(
    IngredientModel ingredient,
    List<String> branchIds,
  ) {
    String? scopedBranchId;
    for (final id in branchIds) {
      final clean = id.trim();
      if (clean.isNotEmpty) {
        scopedBranchId = clean;
        break;
      }
    }
    if (scopedBranchId != null) {
      return [scopedBranchId];
    }
    String? ingredientBranchId;
    for (final id in ingredient.branchIds) {
      final clean = id.trim();
      if (clean.isNotEmpty) {
        ingredientBranchId = clean;
        break;
      }
    }
    if (ingredientBranchId != null) {
      return [ingredientBranchId];
    }
    if (ingredient.branchStocks.isNotEmpty) {
      return [ingredient.branchStocks.keys.first];
    }
    return const [];
  }

  void _showSnackBar(String message, {Color backgroundColor = Colors.red}) {
    if (!mounted) {
      return;
    }
    if (backgroundColor != Colors.green) {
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

  Widget _buildNoBranchState(String message) {
    return Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark
              ? Colors.white.withOpacity(0.02)
              : Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF303134)
                  : Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Theme.of(context).dividerColor),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.account_tree_outlined,
              size: 34,
              color: Colors.deepPurple.shade400,
            ),
            const SizedBox(height: 14),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Theme.of(context)
                    .textTheme
                    .bodyLarge
                    ?.color
                    ?.withOpacity(0.87),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// (Legacy classes removed – restock now navigates directly to PurchaseOrdersScreen)
// ─────────────────────────────────────────────────────────────────────────────
class _RestockOrderWrapper extends StatelessWidget {
  final IngredientModel ingredient;
  final double restockQty;
  final List<String> branchIds;

  const _RestockOrderWrapper({
    required this.ingredient,
    required this.restockQty,
    required this.branchIds,
  });

  @override
  Widget build(BuildContext context) {
    // Import at build time to avoid circular dependency at top-level
    return _RestockPurchaseOrderBridge(
      ingredient: ingredient,
      restockQty: restockQty,
      branchIds: branchIds,
    );
  }
}

class _RestockPurchaseOrderBridge extends StatelessWidget {
  final IngredientModel ingredient;
  final double restockQty;
  final List<String> branchIds;

  const _RestockPurchaseOrderBridge({
    required this.ingredient,
    required this.restockQty,
    required this.branchIds,
  });

  @override
  Widget build(BuildContext context) {
    // Dynamically build the purchase order form pre-filled with ingredient data
    return _RestockPurchaseOrderScreen(
      ingredient: ingredient,
      restockQty: restockQty,
      branchIds: branchIds,
    );
  }
}

class _RestockPurchaseOrderScreen extends StatelessWidget {
  final IngredientModel ingredient;
  final double restockQty;
  final List<String> branchIds;

  const _RestockPurchaseOrderScreen({
    required this.ingredient,
    required this.restockQty,
    required this.branchIds,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Restock: ${ingredient.name}'),
        backgroundColor: const Color(0xFF8AB4F8),
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: Container(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Card(
              margin: const EdgeInsets.all(24),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Alert banner
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: ingredient.isOutOfStockForBranches(branchIds)
                            ? Colors.red.shade50
                            : Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: ingredient.isOutOfStockForBranches(branchIds)
                              ? Colors.red.shade200
                              : Colors.orange.shade200,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            ingredient.isOutOfStockForBranches(branchIds)
                                ? Icons.block
                                : Icons.warning_amber_rounded,
                            color: ingredient.isOutOfStockForBranches(branchIds)
                                ? Colors.red.shade600
                                : Colors.orange.shade700,
                            size: 28,
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  ingredient.isOutOfStockForBranches(branchIds)
                                      ? '🚨 Out of Stock'
                                      : '⚠️ Low Stock',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    color: ingredient
                                            .isOutOfStockForBranches(branchIds)
                                        ? Colors.redAccent
                                        : Colors.orangeAccent,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${ingredient.name} — Current: '
                                  '${ingredient.getStockForBranches(branchIds).toStringAsFixed(1)} ${ingredient.unit} | '
                                  'Min threshold: ${ingredient.getMinThresholdForBranches(branchIds).toStringAsFixed(1)} ${ingredient.unit} | '
                                  'Suggested restock: ${restockQty.toStringAsFixed(1)} ${ingredient.unit}',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Theme.of(context).brightness ==
                                            Brightness.dark
                                        ? Colors.grey[400]
                                        : Colors.grey[600],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      'To create a purchase order for this ingredient, go to Procurement.',
                      style:
                          TextStyle(fontSize: 15, color: Colors.grey.shade700),
                    ),
                    const SizedBox(height: 24),
                    // Info table
                    Container(
                      decoration: BoxDecoration(
                        border:
                            Border.all(color: Theme.of(context).dividerColor),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        children: [
                          _infoRow(context, 'Ingredient', ingredient.name,
                              isFirst: true),
                          _infoRow(context, 'SKU', ingredient.sku ?? '—'),
                          _infoRow(context, 'Unit', ingredient.unit),
                          _infoRow(context, 'Cost per Unit',
                              CurrencyFormatter.format(ingredient.costPerUnit)),
                          _infoRow(
                            context,
                            'Suggested Qty',
                            '${restockQty.toStringAsFixed(1)} ${ingredient.unit}',
                            highlight: true,
                          ),
                          _infoRow(
                            context,
                            'Estimated Cost',
                            CurrencyFormatter.format(
                                (restockQty * ingredient.costPerUnit)),
                            highlight: true,
                            isLast: true,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 32),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        OutlinedButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Cancel'),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: () {
                            Navigator.pop(context);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                    'Go to Central Kitchen → New Transfer for ${ingredient.name}'),
                                backgroundColor: const Color(0xFF8AB4F8),
                                duration: const Duration(seconds: 4),
                              ),
                            );
                          },
                          icon: const Icon(Icons.factory),
                          label: const Text('Request from CK'),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton.icon(
                          onPressed: () {
                            Navigator.pop(context);
                            // Navigate to purchase order creation screen
                            // The user will create PO from the Purchases module
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                    'Go to Procurement → New Procurement to order ${ingredient.name}'),
                                backgroundColor: const Color(0xFF8AB4F8),
                                duration: const Duration(seconds: 4),
                              ),
                            );
                          },
                          icon: const Icon(Icons.shopping_cart_checkout),
                          label: const Text('New PO'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF8AB4F8),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 14),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _infoRow(BuildContext context, String label, String value,
      {bool highlight = false, bool isFirst = false, bool isLast = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        color: highlight ? Colors.deepPurple.shade50 : Colors.white,
        borderRadius: BorderRadius.vertical(
          top: isFirst ? const Radius.circular(12) : Radius.zero,
          bottom: isLast ? const Radius.circular(12) : Radius.zero,
        ),
        border: isLast
            ? null
            : Border(bottom: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Row(
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.color
                      ?.withOpacity(0.6),
                  fontWeight: FontWeight.w500)),
          const Spacer(),
          Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: highlight ? FontWeight.bold : FontWeight.w600,
              color: highlight ? Colors.deepPurple.shade700 : Colors.black87,
            ),
          ),
        ],
      ),
    );
  }
}
