import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import '../../Widgets/AppCachedImage.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../services/ingredients/recipe_service.dart';
import '../../services/ingredients/recipe_validation_service.dart';
import '../../services/inventory/bulk_import_service.dart';
import '../../services/inventory/inventory_branch_query_helper.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/responsive_helper.dart';
import '../inventory/bulk_upload_studio.dart';

class _MenuItemPriceInfo {
  final String id;
  final String name;
  final String category;
  final double price;

  const _MenuItemPriceInfo({
    required this.id,
    required this.name,
    required this.category,
    required this.price,
  });
}

enum _RecipeSort {
  nameAsc,
  costDesc,
  costAsc,
  foodCostDesc,
  prepAsc,
}

class RecipesScreen extends StatefulWidget {
  const RecipesScreen({super.key});

  @override
  State<RecipesScreen> createState() => _RecipesScreenState();
}

class _RecipesScreenState extends State<RecipesScreen> {
  late final RecipeService _recipeService;
  bool _serviceInitialized = false;

  final _searchCtrl = TextEditingController();
  String _searchQuery = '';
  String _categoryFilter = 'all';
  String _difficultyFilter = 'all';
  String _linkFilter = 'all'; // all | linked | unlinked
  String _scopeFilter = 'all'; // all | global | branch
  _RecipeSort _sort = _RecipeSort.nameAsc;
  bool _isRecalculating = false;

  Stream<List<RecipeModel>>? _recipesStream;
  String? _streamKey;

  Map<String, _MenuItemPriceInfo> _menuItemsById = {};
  String? _menuLookupKey;

  Stream<List<RecipeModel>> _getRecipesStream(
    List<String> branchIds,
    bool isSuperAdmin,
  ) {
    final sorted = List<String>.from(branchIds)..sort();
    final key = '${sorted.join('|')}::$isSuperAdmin';
    if (_recipesStream == null || _streamKey != key) {
      _streamKey = key;
      _recipesStream = _recipeService.streamRecipes(
        branchIds,
        isSuperAdmin: isSuperAdmin,
      );
    }
    if (_menuLookupKey != key) {
      _menuLookupKey = key;
      _loadMenuPriceMap(branchIds, isSuperAdmin);
    }
    return _recipesStream!;
  }

  Future<void> _loadMenuPriceMap(
    List<String> branchIds,
    bool isSuperAdmin,
  ) async {
    try {
      final docs = await InventoryBranchQueryHelper.getBranchDocs(
        baseQuery:
            FirebaseFirestore.instance.collection(AppConstants.collectionMenuItems),
        branchIds: branchIds,
        isSuperAdmin: isSuperAdmin,
      );
      final map = <String, _MenuItemPriceInfo>{};
      for (final d in docs) {
        final data = d.data();
        final rawPrice = data['price'] ?? data['sellingPrice'];
        final price = rawPrice is num
            ? rawPrice.toDouble()
            : double.tryParse(rawPrice?.toString() ?? '') ?? 0.0;
        map[d.id] = _MenuItemPriceInfo(
          id: d.id,
          name: (data['name'] ?? '').toString().trim(),
          category: (data['category'] ?? '').toString().trim(),
          price: (price.isFinite && price > 0) ? price : 0.0,
        );
      }
      if (mounted) setState(() => _menuItemsById = map);
    } catch (_) {
      // Selling prices are decorative enrichment for food-cost %; fail quietly.
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _recipeService = Provider.of<RecipeService>(context, listen: false);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool get _hasActiveFilters =>
      _searchQuery.isNotEmpty ||
      _categoryFilter != 'all' ||
      _difficultyFilter != 'all' ||
      _linkFilter != 'all' ||
      _scopeFilter != 'all';

  void _clearFilters() {
    _searchCtrl.clear();
    setState(() {
      _searchQuery = '';
      _categoryFilter = 'all';
      _difficultyFilter = 'all';
      _linkFilter = 'all';
      _scopeFilter = 'all';
    });
  }

  double? _foodCostPctFor(RecipeModel r) {
    final id = r.linkedMenuItemId?.trim();
    if (id == null || id.isEmpty) return null;
    final dish = _menuItemsById[id];
    if (dish == null || dish.price <= 0) return null;
    final cost = r.costPerPortion;
    if (cost <= 0) return null;
    final pct = (cost / dish.price) * 100.0;
    return pct.isFinite ? pct : null;
  }

  List<RecipeModel> _applyFiltersAndSort(List<RecipeModel> all) {
    final q = _searchQuery.trim().toLowerCase();
    final filtered = all.where((r) {
      if (_categoryFilter != 'all' && !r.categoryTags.contains(_categoryFilter)) {
        return false;
      }
      if (_difficultyFilter != 'all' && r.difficultyLevel != _difficultyFilter) {
        return false;
      }
      if (_linkFilter == 'linked' && !r.isLinkedToMenuItem) return false;
      if (_linkFilter == 'unlinked' && r.isLinkedToMenuItem) return false;
      if (_scopeFilter == 'global' && !r.isGlobal) return false;
      if (_scopeFilter == 'branch' && r.isGlobal) return false;

      if (q.isNotEmpty) {
        final dishName = (r.linkedMenuItemName ??
                _menuItemsById[r.linkedMenuItemId ?? '']?.name ??
                '')
            .toLowerCase();
        final matches = r.name.toLowerCase().contains(q) ||
            (r.nameAr?.toLowerCase().contains(q) ?? false) ||
            dishName.contains(q) ||
            r.categoryTags.any((t) => t.toLowerCase().contains(q)) ||
            r.ingredients.any((l) => l.ingredientName.toLowerCase().contains(q));
        if (!matches) return false;
      }
      return true;
    }).toList();

    filtered.sort((a, b) {
      switch (_sort) {
        case _RecipeSort.nameAsc:
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        case _RecipeSort.costDesc:
          return b.safeTotalCost.compareTo(a.safeTotalCost);
        case _RecipeSort.costAsc:
          return a.safeTotalCost.compareTo(b.safeTotalCost);
        case _RecipeSort.foodCostDesc:
          final fa = _foodCostPctFor(a) ?? -1;
          final fb = _foodCostPctFor(b) ?? -1;
          return fb.compareTo(fa);
        case _RecipeSort.prepAsc:
          return a.prepTimeMinutes.compareTo(b.prepTimeMinutes);
      }
    });
    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final colors = context.appColors;
    final isLarge = ResponsiveHelper.isLargeWorkspace(context);

    return Scaffold(
      backgroundColor: isLarge ? colors.pageBackground : Colors.transparent,
      body: StreamBuilder<List<RecipeModel>>(
        stream: _getRecipesStream(branchIds, userScope.isSuperAdmin),
        builder: (context, snapshot) {
          if (isLarge) {
            return _buildLargeScreenLayout(
              context,
              snapshot,
              userScope,
              branchIds,
            );
          }

          return Column(
            children: [
              _buildMobileHeader(context, userScope, branchIds),
              Expanded(
                child: Builder(
                  builder: (_) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const SingleChildScrollView(
                        padding: EdgeInsets.all(16),
                        child: QoreListCardSkeleton(
                          count: 6,
                          padding: EdgeInsets.zero,
                        ),
                      );
                    }
                    if (snapshot.hasError) {
                      LargeScreenErrorState.logTechnical(
                        'RecipesScreen.recipesStream',
                        snapshot.error,
                      );
                      return _buildError(
                        'Refresh Recipes. If the list still does not load, contact an admin.',
                      );
                    }
                    final filtered = _applyFiltersAndSort(snapshot.data ?? []);
                    if (filtered.isEmpty) return _buildEmpty();
                    return _buildMobileList(filtered, userScope, branchIds);
                  },
                ),
              ),
            ],
          );
        },
      ),
      floatingActionButton: isLarge
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _openForm(context, userScope, branchIds),
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              icon: const Icon(Icons.add),
              label: const Text('Add Recipe'),
              elevation: 2,
            ),
    );
  }

  // ─── LARGE SCREEN ERP LAYOUT ───────────────────────────────────────────────

  Widget _buildLargeScreenLayout(
    BuildContext context,
    AsyncSnapshot<List<RecipeModel>> snapshot,
    UserScopeService userScope,
    List<String> branchIds,
  ) {
    final colors = context.appColors;
    final all = snapshot.data ?? const <RecipeModel>[];
    final filtered = _applyFiltersAndSort(all);
    final isCompact = MediaQuery.sizeOf(context).width < 1180;
    final hPad = isCompact ? 16.0 : 28.0;

    return Column(
      children: [
        _buildLargeTopHeader(
          context,
          userScope,
          branchIds,
          totalCount: all.length,
          filteredCount: filtered.length,
          isCompact: isCompact,
        ),
        Expanded(
          child: snapshot.connectionState == ConnectionState.waiting
              ? const QoreAnalyticsSkeleton(showChart: false, tableRows: 7)
              : snapshot.hasError
                  ? _buildErrorWithLog(snapshot.error)
                  : SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(hPad, 24, hPad, 32),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildKpiRow(all, isCompact),
                          const SizedBox(height: 20),
                          _buildLargeFilterToolbar(colors, all.length, filtered.length),
                          const SizedBox(height: 16),
                          if (filtered.isEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(vertical: 64),
                              decoration: BoxDecoration(
                                color: colors.surface,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: colors.border),
                              ),
                              child: _buildEmpty(),
                            )
                          else
                            _buildLargeRecipesTable(
                              context,
                              filtered,
                              userScope,
                              branchIds,
                            ),
                        ],
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _buildErrorWithLog(Object? error) {
    LargeScreenErrorState.logTechnical('RecipesScreen.recipesStream', error);
    return _buildError(
      'Refresh Recipes. If the list still does not load, contact an admin.',
    );
  }

  Widget _buildLargeTopHeader(
    BuildContext context,
    UserScopeService userScope,
    List<String> branchIds, {
    required int totalCount,
    required int filteredCount,
    required bool isCompact,
  }) {
    final colors = context.appColors;
    final canManage = userScope.can(Permissions.canManageInventory);
    final countLabel = _hasActiveFilters
        ? '$filteredCount of $totalCount recipes'
        : '$totalCount active ${totalCount == 1 ? 'recipe' : 'recipes'}';

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isCompact ? 16 : 28,
        vertical: 14,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Recipes',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: isCompact ? 18 : 20,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                countLabel,
                style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          SizedBox(width: isCompact ? 16 : 32),
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: SizedBox(
                height: 40,
                child: TextField(
                  controller: _searchCtrl,
                  style: TextStyle(color: colors.textPrimary, fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: 'Search recipe, dish, ingredient, or tag…',
                    hintStyle: TextStyle(color: colors.textMuted, fontSize: 13),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      color: colors.textMuted,
                      size: 18,
                    ),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: colors.textMuted,
                            ),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _searchQuery = '');
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: colors.surfaceSubtle,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: colors.primary, width: 1.4),
                    ),
                  ),
                  onChanged: (v) => setState(() => _searchQuery = v),
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          if (canManage) ...[
            OutlinedButton.icon(
              onPressed: _isRecalculating
                  ? null
                  : () => _recalculateAll(context, branchIds),
              icon: _isRecalculating
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.textSecondary,
                      ),
                    )
                  : Icon(
                      Icons.calculate_outlined,
                      size: 17,
                      color: colors.textSecondary,
                    ),
              label: Text(
                isCompact
                    ? (_isRecalculating ? 'Updating…' : 'Recalculate')
                    : (_isRecalculating ? 'Recalculating…' : 'Recalculate Costs'),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: colors.borderStrong),
                padding: EdgeInsets.symmetric(
                  horizontal: isCompact ? 12 : 14,
                  vertical: 11,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: () => _openBulkUpload(context, userScope),
              icon: Icon(
                Icons.upload_file_outlined,
                size: 17,
                color: colors.textSecondary,
              ),
              label: Text(
                isCompact ? 'Import' : 'Bulk Upload',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: colors.borderStrong),
                padding: EdgeInsets.symmetric(
                  horizontal: isCompact ? 12 : 14,
                  vertical: 11,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          ElevatedButton.icon(
            onPressed: () => _openForm(context, userScope, branchIds),
            icon: const Icon(Icons.add, size: 17),
            label: const Text(
              'New Recipe',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              elevation: 0,
              padding: EdgeInsets.symmetric(
                horizontal: isCompact ? 14 : 16,
                vertical: 11,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKpiRow(List<RecipeModel> all, bool isCompact) {
    final colors = context.appColors;
    final linkedCount = all.where((r) => r.isLinkedToMenuItem).length;
    final unlinkedCount = all.length - linkedCount;

    final pricedCosts = all.map((r) => r.safeTotalCost).where((c) => c > 0).toList();
    final avgCost = pricedCosts.isEmpty
        ? 0.0
        : pricedCosts.fold<double>(0.0, (s, c) => s + c) / pricedCosts.length;
    final maxCost = pricedCosts.isEmpty
        ? 0.0
        : pricedCosts.reduce((a, b) => a > b ? a : b);

    final fcValues = all.map(_foodCostPctFor).whereType<double>().toList();
    final avgFc = fcValues.isEmpty
        ? null
        : fcValues.fold<double>(0.0, (s, v) => s + v) / fcValues.length;

    final needsAttention = all
        .where((r) => r.ingredients.isEmpty || r.safeTotalCost <= 0)
        .length;

    final cards = [
      _kpiCard(
        colors: colors,
        label: 'Active Recipes',
        value: all.length.toString(),
        caption: '$linkedCount linked · $unlinkedCount unlinked',
        icon: Icons.menu_book_outlined,
        accent: colors.textSecondary,
      ),
      _kpiCard(
        colors: colors,
        label: 'Avg. Batch Cost',
        value: pricedCosts.isEmpty ? '—' : CurrencyFormatter.format(avgCost),
        caption: pricedCosts.isEmpty
            ? 'No costed recipes yet'
            : 'Highest: ${CurrencyFormatter.format(maxCost)}',
        icon: Icons.payments_outlined,
        accent: colors.textSecondary,
      ),
      _kpiCard(
        colors: colors,
        label: 'Avg. Food Cost',
        value: avgFc == null ? '—' : '${avgFc.toStringAsFixed(1)}%',
        caption: avgFc == null
            ? 'Link dishes with prices to track'
            : 'Across ${fcValues.length} priced ${fcValues.length == 1 ? 'dish' : 'dishes'}',
        icon: Icons.pie_chart_outline_rounded,
        accent: avgFc == null
            ? colors.textSecondary
            : avgFc <= 28
                ? colors.success
                : avgFc <= 35
                    ? colors.warning
                    : colors.danger,
      ),
      _kpiCard(
        colors: colors,
        label: 'Needs Attention',
        value: needsAttention.toString(),
        caption: needsAttention == 0
            ? 'All recipes costed'
            : 'Missing ingredients or zero cost',
        icon: Icons.error_outline_rounded,
        accent: needsAttention > 0 ? colors.warning : colors.textSecondary,
      ),
    ];

    if (isCompact) {
      return Column(
        children: [
          Row(children: [Expanded(child: cards[0]), const SizedBox(width: 12), Expanded(child: cards[1])]),
          const SizedBox(height: 12),
          Row(children: [Expanded(child: cards[2]), const SizedBox(width: 12), Expanded(child: cards[3])]),
        ],
      );
    }

    return Row(
      children: [
        Expanded(child: cards[0]),
        const SizedBox(width: 14),
        Expanded(child: cards[1]),
        const SizedBox(width: 14),
        Expanded(child: cards[2]),
        const SizedBox(width: 14),
        Expanded(child: cards[3]),
      ],
    );
  }

  Widget _kpiCard({
    required AppThemeColors colors,
    required String label,
    required String value,
    required String caption,
    required IconData icon,
    required Color accent,
  }) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(icon, size: 17, color: accent),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            value,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Text(
            caption,
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 12,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildLargeFilterToolbar(
    AppThemeColors colors,
    int totalCount,
    int filteredCount,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _filterDropdown(
            colors: colors,
            label: 'Category',
            value: _categoryFilter,
            items: ['all', ...RecipeModel.categoryTagOptions],
            labelFn: (v) => v == 'all' ? 'All' : _titleCase(v),
            onChanged: (v) => setState(() => _categoryFilter = v ?? 'all'),
          ),
          _filterDropdown(
            colors: colors,
            label: 'Difficulty',
            value: _difficultyFilter,
            items: ['all', ...RecipeModel.difficultyLevels],
            labelFn: (v) => v == 'all' ? 'All' : RecipeModel.difficultyLabel(v),
            onChanged: (v) => setState(() => _difficultyFilter = v ?? 'all'),
          ),
          _filterDropdown(
            colors: colors,
            label: 'Menu Link',
            value: _linkFilter,
            items: const ['all', 'linked', 'unlinked'],
            labelFn: (v) => v == 'all'
                ? 'All'
                : v == 'linked'
                    ? 'Linked'
                    : 'Unlinked',
            onChanged: (v) => setState(() => _linkFilter = v ?? 'all'),
          ),
          _filterDropdown(
            colors: colors,
            label: 'Scope',
            value: _scopeFilter,
            items: const ['all', 'global', 'branch'],
            labelFn: (v) => v == 'all'
                ? 'All'
                : v == 'global'
                    ? 'Global'
                    : 'Branch',
            onChanged: (v) => setState(() => _scopeFilter = v ?? 'all'),
          ),
          _filterDropdown(
            colors: colors,
            label: 'Sort',
            value: _sort.name,
            items: _RecipeSort.values.map((s) => s.name).toList(),
            labelFn: (v) {
              switch (v) {
                case 'costDesc':
                  return 'Highest Cost';
                case 'costAsc':
                  return 'Lowest Cost';
                case 'foodCostDesc':
                  return 'Highest Food Cost %';
                case 'prepAsc':
                  return 'Shortest Prep';
                default:
                  return 'Name (A–Z)';
              }
            },
            onChanged: (v) {
              if (v == null) return;
              final next = _RecipeSort.values
                  .firstWhere((s) => s.name == v, orElse: () => _RecipeSort.nameAsc);
              setState(() => _sort = next);
            },
          ),
          if (_hasActiveFilters)
            TextButton.icon(
              onPressed: _clearFilters,
              icon: const Icon(Icons.close_rounded, size: 15),
              label: const Text('Clear'),
              style: TextButton.styleFrom(
                foregroundColor: colors.primary,
                textStyle: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
            ),
        ],
      ),
    );
  }

  Widget _filterDropdown({
    required AppThemeColors colors,
    required String label,
    required String value,
    required List<String> items,
    required String Function(String) labelFn,
    required ValueChanged<String?> onChanged,
  }) {
    final safeItems = SafeDropdown.uniqueItems<String>(
      items.map(
        (item) => DropdownMenuItem<String>(
          value: item,
          child: Text(
            labelFn(item),
            style: TextStyle(fontSize: 12.5, color: colors.textPrimary),
          ),
        ),
      ),
    );
    final safeValue = SafeDropdown.value<String>(value, safeItems) ??
        SafeDropdown.fallbackValue(safeItems);

    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label:',
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(width: 6),
          DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: safeValue,
              isDense: true,
              dropdownColor: colors.surface,
              icon: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 16,
                color: colors.textMuted,
              ),
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
              items: safeItems,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLargeRecipesTable(
    BuildContext context,
    List<RecipeModel> recipes,
    UserScopeService userScope,
    List<String> branchIds,
  ) {
    final colors = context.appColors;

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          const minTableWidth = 980.0;
          final tableWidth = constraints.maxWidth > minTableWidth
              ? constraints.maxWidth
              : minTableWidth;

          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: tableWidth,
              child: Column(
                children: [
                  // Header row
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surfaceSubtle,
                      border: Border(bottom: BorderSide(color: colors.border)),
                    ),
                    child: Row(
                      children: [
                        _th('RECIPE', flex: 32, colors: colors),
                        _th('LINKED DISH', flex: 18, colors: colors),
                        _th('INGREDIENTS', flex: 10, colors: colors),
                        _th('YIELD / PREP', flex: 12, colors: colors),
                        _th('LEVEL', flex: 9, colors: colors),
                        _th('BATCH COST', flex: 12, colors: colors, right: true),
                        _th('FOOD COST', flex: 9, colors: colors, right: true),
                        const SizedBox(width: 104),
                      ],
                    ),
                  ),
                  // Data rows
                  for (int i = 0; i < recipes.length; i++)
                    _RecipeTableRow(
                      recipe: recipes[i],
                      dish: _menuItemsById[recipes[i].linkedMenuItemId ?? ''],
                      foodCostPct: _foodCostPctFor(recipes[i]),
                      isLast: i == recipes.length - 1,
                      onEdit: () => _openForm(
                        context,
                        userScope,
                        branchIds,
                        existing: recipes[i],
                      ),
                      onDuplicate: () => _openForm(
                        context,
                        userScope,
                        branchIds,
                        duplicateFrom: recipes[i],
                      ),
                      onDelete: () => _confirmDelete(context, recipes[i]),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _th(
    String text, {
    required int flex,
    required AppThemeColors colors,
    bool right = false,
  }) {
    return Expanded(
      flex: flex,
      child: Align(
        alignment: right ? Alignment.centerRight : Alignment.centerLeft,
        child: Text(
          text,
          style: TextStyle(
            color: colors.textMuted,
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
        ),
      ),
    );
  }

  // ─── MOBILE HEADER & LIST ──────────────────────────────────────────────────

  Widget _buildMobileHeader(
    BuildContext context,
    UserScopeService userScope,
    List<String> branchIds,
  ) {
    final colors = context.appColors;
    final canManage = userScope.can(Permissions.canManageInventory);

    return Container(
      color: colors.surface,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        children: [
          TextField(
            controller: _searchCtrl,
            style: TextStyle(color: colors.textPrimary, fontSize: 14),
            decoration: InputDecoration(
              hintText: 'Search recipes, tags, ingredients…',
              hintStyle: TextStyle(color: colors.textMuted),
              prefixIcon: Icon(Icons.search_rounded, color: colors.textMuted),
              filled: true,
              fillColor: colors.surfaceSubtle,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: colors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: colors.border),
              ),
              contentPadding: const EdgeInsets.symmetric(vertical: 12),
            ),
            onChanged: (v) => setState(() => _searchQuery = v),
          ),
          if (canManage) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _openBulkUpload(context, userScope),
                    icon: Icon(
                      Icons.upload_file_outlined,
                      size: 17,
                      color: colors.textSecondary,
                    ),
                    label: Text(
                      'Bulk Upload',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: colors.borderStrong),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isRecalculating
                        ? null
                        : () => _recalculateAll(context, branchIds),
                    icon: _isRecalculating
                        ? SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.textSecondary,
                            ),
                          )
                        : Icon(
                            Icons.calculate_outlined,
                            size: 17,
                            color: colors.textSecondary,
                          ),
                    label: Text(
                      _isRecalculating ? 'Updating…' : 'Recalculate',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: colors.borderStrong),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMobileList(
    List<RecipeModel> recipes,
    UserScopeService userScope,
    List<String> branchIds,
  ) {
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
      itemCount: recipes.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (ctx, i) => _RecipeCard(
        recipe: recipes[i],
        foodCostPct: _foodCostPctFor(recipes[i]),
        onEdit: () => _openForm(ctx, userScope, branchIds, existing: recipes[i]),
        onDelete: () => _confirmDelete(ctx, recipes[i]),
      ),
    );
  }

  // ─── ACTIONS ───────────────────────────────────────────────────────────────

  Future<void> _openBulkUpload(
    BuildContext context,
    UserScopeService userScope,
  ) async {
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
    if (result != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Import complete: ${result.recipesCreated + result.recipesUpdated} recipes updated.',
          ),
          backgroundColor: context.appColors.success,
        ),
      );
    }
  }

  Future<void> _recalculateAll(
    BuildContext context,
    List<String> branchIds,
  ) async {
    setState(() => _isRecalculating = true);
    try {
      final count = await _recipeService.recalculateAllCosts(branchIds);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Updated costs for $count recipe(s).'),
            backgroundColor: context.appColors.success,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        showAppErrorDialog(context, e);
      }
    } finally {
      if (context.mounted) setState(() => _isRecalculating = false);
    }
  }

  void _openForm(
    BuildContext context,
    UserScopeService userScope,
    List<String> branchIds, {
    RecipeModel? existing,
    RecipeModel? duplicateFrom,
  }) {
    final isLarge = ResponsiveHelper.isLargeWorkspace(context);
    if (isLarge) {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120, maxHeight: 820),
            child: _RecipeFormSheet(
              existing: existing,
              duplicateFrom: duplicateFrom,
              branchIds: branchIds,
              isSuperAdmin: userScope.isSuperAdmin,
              service: _recipeService,
              isDialog: true,
            ),
          ),
        ),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _RecipeFormSheet(
        existing: existing,
        duplicateFrom: duplicateFrom,
        branchIds: branchIds,
        isSuperAdmin: userScope.isSuperAdmin,
        service: _recipeService,
        isDialog: false,
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext ctx, RecipeModel recipe) async {
    final colors = ctx.appColors;
    final confirm = await showDialog<bool>(
      context: ctx,
      builder: (_) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.border),
        ),
        title: Text(
          'Delete Recipe?',
          style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.w700),
        ),
        content: Text(
          '"${recipe.name}" will be deactivated and unlinked from its menu item.',
          style: TextStyle(color: colors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: colors.textMuted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.danger,
              foregroundColor: Colors.white,
              elevation: 0,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true && ctx.mounted) {
      try {
        await _recipeService.deleteRecipe(recipe.id);
        if (ctx.mounted) {
          ScaffoldMessenger.of(ctx).showSnackBar(
            SnackBar(
              content: Text('"${recipe.name}" deleted.'),
              backgroundColor: colors.success,
            ),
          );
        }
      } catch (e) {
        if (ctx.mounted) {
          showAppErrorDialog(ctx, e);
        }
      }
    }
  }

  Widget _buildEmpty() {
    final colors = context.appColors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.menu_book_outlined, size: 48, color: colors.textMuted),
            const SizedBox(height: 12),
            Text(
              _hasActiveFilters ? 'No matching recipes' : 'No recipes yet',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _hasActiveFilters
                  ? 'Try adjusting your search or clearing active filters.'
                  : 'Create a recipe to track dish costs and auto-deduct ingredients.',
              style: TextStyle(color: colors.textMuted, fontSize: 13),
              textAlign: TextAlign.center,
            ),
            if (_hasActiveFilters) ...[
              const SizedBox(height: 14),
              OutlinedButton(
                onPressed: _clearFilters,
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.textPrimary,
                  side: BorderSide(color: colors.borderStrong),
                ),
                child: const Text('Clear Filters'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildError(String msg) {
    final colors = context.appColors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.error_outline, size: 44, color: colors.danger),
            const SizedBox(height: 12),
            Text(
              'Failed to load recipes',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              msg,
              style: TextStyle(color: colors.textMuted, fontSize: 13),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// LARGE-SCREEN TABLE ROW
// ─────────────────────────────────────────────────────────────────────────────

class _RecipeTableRow extends StatelessWidget {
  final RecipeModel recipe;
  final _MenuItemPriceInfo? dish;
  final double? foodCostPct;
  final bool isLast;
  final VoidCallback onEdit;
  final VoidCallback onDuplicate;
  final VoidCallback onDelete;

  const _RecipeTableRow({
    required this.recipe,
    required this.dish,
    required this.foodCostPct,
    required this.isLast,
    required this.onEdit,
    required this.onDuplicate,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final r = recipe;
    final portionCount = r.parsedYieldCount;
    final showPortionCost = portionCount != null && portionCount > 1;
    final dishLabel = (r.linkedMenuItemName?.trim().isNotEmpty == true)
        ? r.linkedMenuItemName!.trim()
        : (dish?.name ?? '');
    final missingCost = r.ingredients.isEmpty || r.safeTotalCost <= 0;

    return Material(
      color: colors.surface,
      child: InkWell(
        onTap: onEdit,
        hoverColor: colors.surfaceSubtle,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          decoration: BoxDecoration(
            border: isLast
                ? null
                : Border(bottom: BorderSide(color: colors.border)),
          ),
          child: Row(
            children: [
              // 1. Recipe identity
              Expanded(
                flex: 32,
                child: Row(
                  children: [
                    AppCachedImage(
                      imageUrl: r.photoUrls.firstOrNull,
                      width: 42,
                      height: 42,
                      borderRadius: BorderRadius.circular(8),
                      fallbackIcon: Icons.menu_book_outlined,
                      fallbackColor: colors.textMuted,
                      backgroundColor: colors.surfaceSubtle,
                      fallbackIconSize: 20,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  r.name,
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (r.isGlobal) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.surfaceSubtle,
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(color: colors.border),
                                  ),
                                  child: Text(
                                    'Global',
                                    style: TextStyle(
                                      color: colors.textMuted,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _subtitleFor(r),
                            style: TextStyle(
                              color: colors.textMuted,
                              fontSize: 12,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              // 2. Linked dish
              Expanded(
                flex: 18,
                child: Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: dishLabel.isNotEmpty
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              dishLabel,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (dish != null && dish!.price > 0)
                              Text(
                                'Sells at ${CurrencyFormatter.format(dish!.price)}',
                                style: TextStyle(
                                  color: colors.textMuted,
                                  fontSize: 11.5,
                                ),
                              ),
                          ],
                        )
                      : Text(
                          'Unlinked',
                          style: TextStyle(
                            color: colors.textMuted,
                            fontSize: 12.5,
                          ),
                        ),
                ),
              ),
              // 3. Ingredients count
              Expanded(
                flex: 10,
                child: Row(
                  children: [
                    if (r.ingredients.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(
                          Icons.warning_amber_rounded,
                          size: 14,
                          color: colors.warning,
                        ),
                      ),
                    Text(
                      '${r.ingredients.length}',
                      style: TextStyle(
                        color: r.ingredients.isEmpty
                            ? colors.warning
                            : colors.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              // 4. Yield / Prep
              Expanded(
                flex: 12,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r.yield_.trim().isNotEmpty ? r.yield_.trim() : '—',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 12.5,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (r.prepTimeMinutes > 0)
                      Text(
                        '${r.prepTimeMinutes} min prep',
                        style: TextStyle(
                          color: colors.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ),
              // 5. Difficulty
              Expanded(
                flex: 9,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _difficultyPill(colors, r.difficultyLevel),
                ),
              ),
              // 6. Batch Cost
              Expanded(
                flex: 12,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      missingCost
                          ? '—'
                          : CurrencyFormatter.format(r.safeTotalCost),
                      style: TextStyle(
                        color: missingCost ? colors.textMuted : colors.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (showPortionCost && !missingCost)
                      Text(
                        '${CurrencyFormatter.format(r.costPerPortion)} / portion',
                        style: TextStyle(
                          color: colors.textMuted,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ),
              // 7. Food Cost %
              Expanded(
                flex: 9,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: _foodCostBadge(colors, foodCostPct),
                ),
              ),
              // 8. Row actions
              SizedBox(
                width: 104,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    IconButton(
                      tooltip: 'Edit',
                      icon: Icon(
                        Icons.edit_outlined,
                        size: 18,
                        color: colors.textSecondary,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: onEdit,
                    ),
                    IconButton(
                      tooltip: 'Duplicate',
                      icon: Icon(
                        Icons.copy_outlined,
                        size: 17,
                        color: colors.textSecondary,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: onDuplicate,
                    ),
                    IconButton(
                      tooltip: 'Delete',
                      icon: Icon(
                        Icons.delete_outline,
                        size: 18,
                        color: colors.danger,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: onDelete,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _subtitleFor(RecipeModel r) {
    final parts = <String>[];
    if (r.nameAr != null && r.nameAr!.trim().isNotEmpty) {
      parts.add(r.nameAr!.trim());
    }
    if (r.categoryTags.isNotEmpty) {
      parts.add(r.categoryTags.take(2).map(_titleCase).join(', '));
    }
    if (r.allergenTags.isNotEmpty) {
      parts.add('${r.allergenTags.length} allergen${r.allergenTags.length == 1 ? '' : 's'}');
    }
    return parts.isEmpty ? 'No tags' : parts.join(' · ');
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// MOBILE RECIPE CARD
// ─────────────────────────────────────────────────────────────────────────────

class _RecipeCard extends StatelessWidget {
  final RecipeModel recipe;
  final double? foodCostPct;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _RecipeCard({
    required this.recipe,
    required this.foodCostPct,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final r = recipe;
    final colors = context.appColors;

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onEdit,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                AppCachedImage(
                  imageUrl: r.photoUrls.firstOrNull,
                  width: 56,
                  height: 56,
                  borderRadius: BorderRadius.circular(10),
                  fallbackIcon: Icons.menu_book_outlined,
                  fallbackColor: colors.textMuted,
                  backgroundColor: colors.surfaceSubtle,
                  fallbackIconSize: 24,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              r.name,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: colors.textPrimary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (r.isGlobal)
                            Container(
                              margin: const EdgeInsets.only(left: 6),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: colors.surfaceSubtle,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(color: colors.border),
                              ),
                              child: Text(
                                'Global',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: colors.textMuted,
                                ),
                              ),
                            ),
                        ],
                      ),
                      if (r.nameAr != null && r.nameAr!.trim().isNotEmpty) ...[
                        const SizedBox(height: 1),
                        Text(
                          r.nameAr!.trim(),
                          textDirection: TextDirection.rtl,
                          style: TextStyle(fontSize: 12, color: colors.textMuted),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _difficultyPill(colors, r.difficultyLevel),
                          Text(
                            '${r.ingredients.length} ing',
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.textMuted,
                            ),
                          ),
                          if (r.prepTimeMinutes > 0)
                            Text(
                              '${r.prepTimeMinutes}m',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Text(
                            CurrencyFormatter.format(r.safeTotalCost),
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (foodCostPct != null) ...[
                            const SizedBox(width: 8),
                            _foodCostBadge(colors, foodCostPct),
                          ],
                          const Spacer(),
                          if (r.linkedMenuItemName != null &&
                              r.linkedMenuItemName!.trim().isNotEmpty)
                            Flexible(
                              child: Text(
                                r.linkedMenuItemName!.trim(),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: colors.textMuted,
                                  fontWeight: FontWeight.w500,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(
                        Icons.edit_outlined,
                        size: 19,
                        color: colors.textSecondary,
                      ),
                      onPressed: onEdit,
                      visualDensity: VisualDensity.compact,
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.delete_outline,
                        size: 19,
                        color: colors.danger,
                      ),
                      onPressed: onDelete,
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ADD / EDIT FORM (2-COLUMN DIALOG ON LARGE SCREENS, BOTTOM SHEET ON MOBILE)
// ─────────────────────────────────────────────────────────────────────────────

class _RecipeFormSheet extends StatefulWidget {
  final RecipeModel? existing;
  final RecipeModel? duplicateFrom;
  final List<String> branchIds;
  final bool isSuperAdmin;
  final RecipeService service;
  final bool isDialog;

  const _RecipeFormSheet({
    required this.existing,
    this.duplicateFrom,
    required this.branchIds,
    required this.isSuperAdmin,
    required this.service,
    required this.isDialog,
  });

  @override
  State<_RecipeFormSheet> createState() => _RecipeFormSheetState();
}

class _RecipeFormSheetState extends State<_RecipeFormSheet> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtr = TextEditingController();
  final _nameArCtr = TextEditingController();
  final _descCtr = TextEditingController();
  final _prepTimeCtr = TextEditingController();
  final _yieldCtr = TextEditingController();
  final _servingSizeCtr = TextEditingController();

  late String _difficultyLevel;
  late List<String> _categoryTags;
  late List<String> _allergenTags;
  late List<RecipeIngredientLine> _ingredientLines;
  late List<String> _instructions;
  late bool _isActive;
  late bool _isGlobal;

  final List<Uint8List> _newPhotoBytes = [];
  List<String> _existingPhotoUrls = [];
  bool _isLoading = false;
  double _liveCost = 0.0;
  int _unconvertibleUnitCount = 0;

  String? _linkedMenuItemId;
  String? _linkedMenuItemName;

  List<Map<String, dynamic>> _allMenuItems = [];
  bool _loadingMenuItems = true;
  bool _menuItemLoadError = false;

  List<IngredientModel> _allIngredients = [];
  Map<String, IngredientModel> _ingredientsById = {};
  bool _loadingIngredients = true;
  late final IngredientService _ingredientService;
  bool _serviceInitialized = false;

  final _imagePicker = ImagePicker();
  // Parallel stable controllers indexed cleanly with _ingredientLines & _instructions
  final List<TextEditingController> _qtyControllers = [];
  final List<TextEditingController> _yieldOverrideControllers = [];
  final List<TextEditingController> _instructionControllers = [];

  static const List<String> _standardUnits = [
    'kg',
    'g',
    'L',
    'mL',
    'pieces',
    'dozen',
    'bunch',
    'tbsp',
    'tsp',
    'cup',
    'pinch',
    'box',
    'pkt',
    'oz',
    'lb',
    'gal',
    'quart',
    'pint',
  ];

  @override
  void initState() {
    super.initState();
    final source = widget.existing ?? widget.duplicateFrom;
    final isDuplicate = widget.existing == null && widget.duplicateFrom != null;
    _nameCtr.text = isDuplicate && source != null
        ? '${source.name} (Copy)'
        : (source?.name ?? '');
    _nameArCtr.text = source?.nameAr ?? '';
    _descCtr.text = source?.description ?? '';
    _prepTimeCtr.text = (source != null && source.prepTimeMinutes > 0)
        ? source.prepTimeMinutes.toString()
        : '';
    _yieldCtr.text = source?.yield_ ?? '';
    _servingSizeCtr.text = source?.servingSize ?? '';
    _difficultyLevel = source?.difficultyLevel ?? 'easy';
    _categoryTags = List.from(source?.categoryTags ?? []);
    _allergenTags = List.from(source?.allergenTags ?? []);
    _ingredientLines = List.from(source?.ingredients ?? []);
    _instructions = List.from(
      source?.instructions.isNotEmpty == true ? source!.instructions : [''],
    );
    _isActive = isDuplicate ? true : (source?.isActive ?? true);
    _isGlobal = source?.isGlobal ?? false;
    _existingPhotoUrls = isDuplicate ? [] : List.from(source?.photoUrls ?? []);
    _liveCost = source?.safeTotalCost ?? 0.0;
    _linkedMenuItemId = isDuplicate ? null : source?.linkedMenuItemId;
    _linkedMenuItemName = isDuplicate ? null : source?.linkedMenuItemName;

    for (final line in _ingredientLines) {
      _qtyControllers.add(
        TextEditingController(text: _formatRecipeQuantity(line.quantity)),
      );
      _yieldOverrideControllers.add(
        TextEditingController(
          text: line.yieldPercent != null
              ? _formatRecipeQuantity(line.yieldPercent!)
              : '',
        ),
      );
    }
    for (final step in _instructions) {
      _instructionControllers.add(TextEditingController(text: step));
    }

    _yieldCtr.addListener(() {
      if (mounted) setState(() {});
    });
    _loadMenuItems();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _ingredientService =
          Provider.of<IngredientService>(context, listen: false);
      _loadIngredients();
    }
  }

  Future<void> _loadIngredients() async {
    try {
      final snap = await _ingredientService
          .streamAllIngredients(
            widget.branchIds,
            isSuperAdmin: widget.isSuperAdmin,
          )
          .first;
      if (mounted) {
        setState(() {
          _allIngredients = snap;
          _ingredientsById = {for (final i in snap) i.id: i};
          _loadingIngredients = false;
        });
        _recalcLiveCost();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingIngredients = false);
      }
    }
  }

  Future<void> _loadMenuItems() async {
    try {
      if (widget.branchIds.isEmpty && !widget.isSuperAdmin) {
        if (mounted) {
          setState(() {
            _allMenuItems = [];
            _loadingMenuItems = false;
            _menuItemLoadError = false;
          });
        }
        return;
      }
      final docs = await InventoryBranchQueryHelper.getBranchDocs(
        baseQuery:
            FirebaseFirestore.instance.collection(AppConstants.collectionMenuItems),
        branchIds: widget.branchIds,
        isSuperAdmin: widget.isSuperAdmin,
      );
      docs.sort(
        (a, b) => (a.data()['name'] ?? '')
            .toString()
            .toLowerCase()
            .compareTo((b.data()['name'] ?? '').toString().toLowerCase()),
      );
      if (mounted) {
        setState(() {
          _allMenuItems = docs.map((d) => {'id': d.id, ...d.data()}).toList();
          _loadingMenuItems = false;
          _menuItemLoadError = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingMenuItems = false;
          _menuItemLoadError = true;
        });
      }
    }
  }

  void _recalcLiveCost() {
    final breakdown = RecipeService.computeCostBreakdown(
      lines: _ingredientLines,
      ingredientsById: _ingredientsById,
    );
    if (!mounted) return;
    setState(() {
      _liveCost = breakdown.totalCost;
      _unconvertibleUnitCount = breakdown.unconvertibleCount;
    });
  }

  double? get _linkedDishPrice {
    if (_linkedMenuItemId == null || _linkedMenuItemId!.isEmpty) return null;
    final match =
        _allMenuItems.where((m) => m['id'] == _linkedMenuItemId).firstOrNull;
    if (match == null) return null;
    final raw = match['price'] ?? match['sellingPrice'];
    final val = raw is num
        ? raw.toDouble()
        : double.tryParse(raw?.toString() ?? '') ?? 0.0;
    return (val.isFinite && val > 0) ? val : null;
  }

  double? get _parsedYieldCount {
    final trimmed = _yieldCtr.text.trim();
    if (trimmed.isEmpty) return null;
    final match = RegExp(r'^(\d+(?:\.\d+)?)').firstMatch(trimmed);
    if (match == null) return null;
    final value = double.tryParse(match.group(1)!);
    return (value != null && value.isFinite && value > 0) ? value : null;
  }

  double get _costPerPortion {
    final count = _parsedYieldCount;
    if (count == null || count <= 0) return _liveCost;
    return _liveCost / count;
  }

  double? get _liveFoodCostPct {
    final price = _linkedDishPrice;
    if (price == null || price <= 0 || _costPerPortion <= 0) return null;
    return (_costPerPortion / price) * 100.0;
  }

  IngredientModel? _ingredientForLine(RecipeIngredientLine line) =>
      _ingredientsById[line.ingredientId];

  String _preferredRecipeUnitForIngredient(
    IngredientModel ingredient,
    String currentUnit,
  ) {
    final cleanCurrent = currentUnit.trim();
    if (cleanCurrent.isNotEmpty &&
        IngredientService.canConvertUnit(cleanCurrent, ingredient.unit)) {
      return cleanCurrent;
    }
    return ingredient.unit;
  }

  double _quantityForUnitChange(
    RecipeIngredientLine line,
    String nextUnit,
    IngredientModel? ingredient,
  ) {
    if (line.quantity <= 0) return line.quantity;
    final previousUnit = line.unit.trim().isNotEmpty
        ? line.unit.trim()
        : (ingredient?.unit.trim() ?? '');
    if (previousUnit.isEmpty || nextUnit.trim().isEmpty) return line.quantity;
    return IngredientService.convertUnit(line.quantity, previousUnit, nextUnit) ??
        line.quantity;
  }

  String _formatRecipeQuantity(double value) {
    if (!value.isFinite || value <= 0) return '';
    final fixed =
        value.abs() >= 100 ? value.toStringAsFixed(2) : value.toStringAsFixed(4);
    return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  void _addIngredientRow() {
    setState(() {
      _ingredientLines.add(
        const RecipeIngredientLine(
          ingredientId: '',
          ingredientName: '',
          quantity: 1,
          unit: '',
        ),
      );
      _qtyControllers.add(TextEditingController(text: '1'));
      _yieldOverrideControllers.add(TextEditingController());
    });
  }

  void _removeIngredientRow(int idx) {
    setState(() {
      _ingredientLines.removeAt(idx);
      _qtyControllers.removeAt(idx).dispose();
      _yieldOverrideControllers.removeAt(idx).dispose();
      _recalcLiveCost();
    });
  }

  void _addInstructionRow() {
    setState(() {
      _instructions.add('');
      _instructionControllers.add(TextEditingController());
    });
  }

  void _removeInstructionRow(int idx) {
    setState(() {
      _instructions.removeAt(idx);
      _instructionControllers.removeAt(idx).dispose();
    });
  }

  String? _validateRecipeLinesForSave() {
    return RecipeValidationService.validateForStockControl(
      lines: _ingredientLines,
      availableIngredients: _allIngredients,
    );
  }

  List<RecipeIngredientLine> _normalizedRecipeLinesForSave() {
    return _ingredientLines
        .where((line) => line.ingredientId.trim().isNotEmpty)
        .map((line) {
      final ingredient = _ingredientForLine(line);
      return line.copyWith(
        ingredientName: ingredient?.name ?? line.ingredientName,
        unit: line.unit.trim().isNotEmpty
            ? line.unit.trim()
            : (ingredient?.unit ?? ''),
      );
    }).toList();
  }

  @override
  void dispose() {
    _nameCtr.dispose();
    _nameArCtr.dispose();
    _descCtr.dispose();
    _prepTimeCtr.dispose();
    _yieldCtr.dispose();
    _servingSizeCtr.dispose();
    for (final c in _qtyControllers) {
      c.dispose();
    }
    for (final c in _yieldOverrideControllers) {
      c.dispose();
    }
    for (final c in _instructionControllers) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final isEdit = widget.existing != null;
    final isDuplicate = widget.existing == null && widget.duplicateFrom != null;
    final title = isEdit
        ? 'Edit Recipe'
        : isDuplicate
            ? 'Duplicate Recipe'
            : 'New Recipe';

    if (widget.isDialog) {
      return Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Form(
          key: _formKey,
          child: Column(
            children: [
              _buildDialogHeader(colors, title),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Left: Costing & Prep (Ingredients + Instructions)
                    Expanded(
                      flex: 62,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildIngredientsHeader(colors),
                            const SizedBox(height: 10),
                            if (_loadingIngredients)
                              Padding(
                                padding: const EdgeInsets.all(24),
                                child: Center(
                                  child: CircularProgressIndicator(
                                    color: colors.primary,
                                    strokeWidth: 2,
                                  ),
                                ),
                              )
                            else
                              _buildIngredientTable(colors, compact: false),
                            const SizedBox(height: 24),
                            _buildInstructionsHeader(colors),
                            const SizedBox(height: 10),
                            _buildInstructionsList(colors),
                          ],
                        ),
                      ),
                    ),
                    VerticalDivider(width: 1, thickness: 1, color: colors.border),
                    // Right: Metadata, Linking & Scope
                    Expanded(
                      flex: 38,
                      child: ColoredBox(
                        color: colors.pageBackground,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(22),
                          child: _buildMetadataColumn(colors),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _buildStickyFooter(colors, isEdit),
            ],
          ),
        ),
      );
    }

    // Mobile bottom sheet
    return DraggableScrollableSheet(
      initialChildSize: 0.94,
      maxChildSize: 0.97,
      minChildSize: 0.5,
      builder: (ctx, scrollCtrl) => Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          border: Border.all(color: colors.border),
        ),
        child: Form(
          key: _formKey,
          child: Column(
            children: [
              Container(
                margin: const EdgeInsets.only(top: 10),
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.borderStrong,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              _buildDialogHeader(colors, title),
              Expanded(
                child: ListView(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.all(18),
                  children: [
                    _buildMetadataColumn(colors),
                    const SizedBox(height: 22),
                    _buildIngredientsHeader(colors),
                    const SizedBox(height: 8),
                    _loadingIngredients
                        ? Center(
                            child: CircularProgressIndicator(
                              color: colors.primary,
                              strokeWidth: 2,
                            ),
                          )
                        : _buildIngredientTable(colors, compact: true),
                    const SizedBox(height: 22),
                    _buildInstructionsHeader(colors),
                    const SizedBox(height: 8),
                    _buildInstructionsList(colors),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
              _buildStickyFooter(colors, isEdit),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDialogHeader(AppThemeColors colors, String title) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          Icon(Icons.menu_book_outlined, color: colors.textSecondary, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
                Text(
                  _linkedMenuItemName != null && _linkedMenuItemName!.isNotEmpty
                      ? 'Linked to $_linkedMenuItemName'
                      : 'Unit- and yield-adjusted costing synced with cloud triggers',
                  style: TextStyle(fontSize: 12, color: colors.textMuted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            icon: Icon(Icons.close, color: colors.textMuted, size: 20),
            onPressed: _isLoading ? null : () => Navigator.pop(context),
          ),
        ],
      ),
    );
  }

  Widget _buildStickyFooter(AppThemeColors colors, bool isEdit) {
    final portionCount = _parsedYieldCount;
    final fcPct = _liveFoodCostPct;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Wrap(
        spacing: 16,
        runSpacing: 10,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            spacing: 20,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _footerMetric(
                colors,
                'Batch Cost',
                CurrencyFormatter.format(_liveCost),
              ),
              if (portionCount != null && portionCount > 1)
                _footerMetric(
                  colors,
                  'Per Portion (÷${_formatRecipeQuantity(portionCount)})',
                  CurrencyFormatter.format(_costPerPortion),
                ),
              if (fcPct != null)
                _footerMetric(
                  colors,
                  'Food Cost',
                  '${fcPct.toStringAsFixed(1)}%',
                  valueColor: fcPct <= 28
                      ? colors.success
                      : fcPct <= 35
                          ? colors.warning
                          : colors.danger,
                ),
              if (_unconvertibleUnitCount > 0)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 15,
                      color: colors.warning,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '$_unconvertibleUnitCount incompatible unit${_unconvertibleUnitCount == 1 ? '' : 's'}',
                      style: TextStyle(
                        color: colors.warning,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: _isLoading ? null : () => Navigator.pop(context),
                child: Text(
                  'Cancel',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              ElevatedButton(
                onPressed: _isLoading ? null : _save,
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: _isLoading
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          color: colors.onPrimary,
                          strokeWidth: 2,
                        ),
                      )
                    : Text(
                        isEdit ? 'Save Changes' : 'Create Recipe',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _footerMetric(
    AppThemeColors colors,
    String label,
    String value, {
    Color? valueColor,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: colors.textMuted,
            fontWeight: FontWeight.w500,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: valueColor ?? colors.textPrimary,
          ),
        ),
      ],
    );
  }

  Widget _buildMetadataColumn(AppThemeColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeading(colors, 'Basic Details'),
        const SizedBox(height: 12),
        _buildPhotoRow(colors),
        const SizedBox(height: 14),
        _buildTextInput(colors, _nameCtr, 'Recipe Name *', required: true),
        const SizedBox(height: 10),
        _buildTextInput(
          colors,
          _nameArCtr,
          'Arabic Name',
          hint: 'اسم الوصفة بالعربية',
          textDirection: TextDirection.rtl,
        ),
        const SizedBox(height: 10),
        _buildTextInput(colors, _descCtr, 'Description', maxLines: 2),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _buildTextInput(
                colors,
                _prepTimeCtr,
                'Prep (min)',
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildDifficultyDropdown(colors),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _buildTextInput(
                colors,
                _yieldCtr,
                'Yield',
                hint: 'e.g. 4 portions',
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildTextInput(
                colors,
                _servingSizeCtr,
                'Serving Size',
                hint: 'e.g. 250g',
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        _sectionHeading(colors, 'Linked Menu Item'),
        const SizedBox(height: 8),
        _buildMenuItemPicker(colors),
        const SizedBox(height: 20),
        _sectionHeading(colors, 'Category Tags'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: RecipeModel.categoryTagOptions.map((tag) {
            final selected = _categoryTags.contains(tag);
            return FilterChip(
              label: Text(
                _titleCase(tag),
                style: TextStyle(
                  fontSize: 11.5,
                  color: selected ? colors.onPrimary : colors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              selected: selected,
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              onSelected: (v) => setState(
                () => v ? _categoryTags.add(tag) : _categoryTags.remove(tag),
              ),
              selectedColor: colors.primary,
              backgroundColor: colors.surface,
              side: BorderSide(color: selected ? colors.primary : colors.border),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 20),
        _sectionHeading(colors, 'Allergen Tags'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: RecipeModel.allergenTagOptions.map((tag) {
            final selected = _allergenTags.contains(tag);
            return FilterChip(
              label: Text(
                _titleCase(tag),
                style: TextStyle(
                  fontSize: 11.5,
                  color: selected ? colors.danger : colors.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              selected: selected,
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              onSelected: (v) => setState(
                () => v ? _allergenTags.add(tag) : _allergenTags.remove(tag),
              ),
              selectedColor: colors.danger.withValues(alpha: 0.12),
              backgroundColor: colors.surface,
              side: BorderSide(
                color: selected
                    ? colors.danger.withValues(alpha: 0.5)
                    : colors.border,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 20),
        _sectionHeading(colors, 'Visibility & Scope'),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            children: [
              SwitchListTile(
                dense: true,
                title: Text(
                  'Share Across All Branches',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
                subtitle: Text(
                  _isGlobal
                      ? 'Visible to all existing and future branches.'
                      : 'Restricted to the selected branch scope.',
                  style: TextStyle(fontSize: 11.5, color: colors.textMuted),
                ),
                value: _isGlobal,
                activeColor: colors.primary,
                onChanged: (v) => setState(() => _isGlobal = v),
              ),
              if (widget.existing != null) ...[
                Divider(height: 1, color: colors.border),
                SwitchListTile(
                  dense: true,
                  title: Text(
                    'Active',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    'Inactive recipes are hidden from lists.',
                    style: TextStyle(fontSize: 11.5, color: colors.textMuted),
                  ),
                  value: _isActive,
                  activeColor: colors.primary,
                  onChanged: (v) => setState(() => _isActive = v),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildIngredientsHeader(AppThemeColors colors) {
    return Row(
      children: [
        _sectionHeading(colors, 'Ingredients (${_ingredientLines.length})'),
        const Spacer(),
        OutlinedButton.icon(
          onPressed: _addIngredientRow,
          icon: const Icon(Icons.add, size: 16),
          label: const Text('Add Row'),
          style: OutlinedButton.styleFrom(
            foregroundColor: colors.textPrimary,
            side: BorderSide(color: colors.borderStrong),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            textStyle: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildIngredientTable(
    AppThemeColors colors, {
    required bool compact,
  }) {
    if (_ingredientLines.isEmpty) {
      return InkWell(
        onTap: _addIngredientRow,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
          decoration: BoxDecoration(
            color: colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            children: [
              Icon(Icons.add_circle_outline, color: colors.textMuted, size: 22),
              const SizedBox(height: 6),
              Text(
                'Add ingredients to compute batch cost automatically',
                style: TextStyle(color: colors.textMuted, fontSize: 13),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          if (!compact)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                border: Border(bottom: BorderSide(color: colors.border)),
              ),
              child: Row(
                children: [
                  Expanded(flex: 38, child: _miniHeader(colors, 'INGREDIENT')),
                  const SizedBox(width: 8),
                  SizedBox(width: 72, child: _miniHeader(colors, 'QTY')),
                  const SizedBox(width: 8),
                  SizedBox(width: 82, child: _miniHeader(colors, 'UNIT')),
                  const SizedBox(width: 8),
                  SizedBox(width: 64, child: _miniHeader(colors, 'YIELD %')),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 82,
                    child: _miniHeader(colors, 'LINE COST', right: true),
                  ),
                  const SizedBox(width: 34),
                ],
              ),
            ),
          for (int i = 0; i < _ingredientLines.length; i++)
            _buildIngredientRow(
              colors,
              i,
              _ingredientLines[i],
              compact: compact,
              isLast: i == _ingredientLines.length - 1,
            ),
        ],
      ),
    );
  }

  Widget _miniHeader(AppThemeColors colors, String label, {bool right = false}) {
    return Align(
      alignment: right ? Alignment.centerRight : Alignment.centerLeft,
      child: Text(
        label,
        style: TextStyle(
          color: colors.textMuted,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
        ),
      ),
    );
  }

  Widget _buildIngredientRow(
    AppThemeColors colors,
    int idx,
    RecipeIngredientLine line, {
    required bool compact,
    required bool isLast,
  }) {
    final qtyCtrl = _qtyControllers[idx];
    final yieldCtrl = _yieldOverrideControllers[idx];
    final selectedIngredient = _ingredientsById[line.ingredientId];
    final lineCost = selectedIngredient == null
        ? null
        : RecipeService.computeLineCost(
            line: line,
            ingredient: selectedIngredient,
          );
    final isIncompatible =
        selectedIngredient != null && line.quantity > 0 && lineCost == null;

    final ingredientItems = SafeDropdown.uniqueItems(
      _allIngredients.map(
        (i) => DropdownMenuItem<String>(
          value: i.id,
          child: Text(
            i.isActive ? i.name : '${i.name} (Inactive)',
            style: TextStyle(
              fontSize: 13,
              color: i.isActive ? colors.textPrimary : colors.textMuted,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
    final safeIngredientId = SafeDropdown.value(
      line.ingredientId.isNotEmpty ? line.ingredientId : null,
      ingredientItems,
    );

    final unitItems = SafeDropdown.uniqueItems(
      _standardUnits.map(
        (unit) => DropdownMenuItem<String>(
          value: unit,
          child: Text(
            unit,
            style: TextStyle(fontSize: 12.5, color: colors.textPrimary),
          ),
        ),
      ),
    );
    final unitToDisplay = line.unit.trim().isNotEmpty
        ? line.unit.trim()
        : (selectedIngredient?.unit.trim() ?? '');
    final requestedUnit = unitToDisplay.isEmpty
        ? null
        : _standardUnits
            .where((u) => IngredientService.unitsAreEquivalent(u, unitToDisplay))
            .firstOrNull;
    final safeUnit = SafeDropdown.value(
      requestedUnit,
      unitItems,
      fallback: SafeDropdown.fallbackValue(unitItems),
    );

    InputDecoration cellDecoration({String? hint}) => InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(fontSize: 12, color: colors.textMuted),
          isDense: true,
          filled: true,
          fillColor: colors.pageBackground,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 9,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(7),
            borderSide: BorderSide(color: colors.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(7),
            borderSide: BorderSide(
              color: isIncompatible ? colors.warning : colors.border,
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(7),
            borderSide: BorderSide(color: colors.primary, width: 1.3),
          ),
        );

    final ingredientDropdown = DropdownButtonFormField<String>(
      value: safeIngredientId,
      hint: Text(
        'Select ingredient',
        style: TextStyle(fontSize: 12.5, color: colors.textMuted),
      ),
      isExpanded: true,
      dropdownColor: colors.surface,
      style: TextStyle(fontSize: 13, color: colors.textPrimary),
      icon: Icon(
        Icons.keyboard_arrow_down_rounded,
        color: colors.textMuted,
        size: 16,
      ),
      decoration: cellDecoration(),
      items: ingredientItems,
      onChanged: (newId) {
        if (newId == null) return;
        final ing = _ingredientsById[newId];
        if (ing == null) return;
        final nextUnit = _preferredRecipeUnitForIngredient(ing, line.unit);
        final nextQty =
            _quantityForUnitChange(line, nextUnit, selectedIngredient);
        setState(() {
          _ingredientLines[idx] = line.copyWith(
            ingredientId: newId,
            ingredientName: ing.name,
            quantity: nextQty,
            unit: nextUnit,
          );
          qtyCtrl.text = _formatRecipeQuantity(nextQty);
          _recalcLiveCost();
        });
      },
    );

    final qtyField = TextFormField(
      controller: qtyCtrl,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
      style: TextStyle(fontSize: 13, color: colors.textPrimary),
      decoration: cellDecoration(hint: '0'),
      onChanged: (v) {
        final qty = double.tryParse(v) ?? 0.0;
        _ingredientLines[idx] = line.copyWith(quantity: qty < 0 ? 0.0 : qty);
        _recalcLiveCost();
      },
    );

    final unitDropdown = DropdownButtonFormField<String>(
      value: safeUnit,
      isExpanded: true,
      dropdownColor: colors.surface,
      style: TextStyle(fontSize: 12.5, color: colors.textPrimary),
      icon: Icon(
        Icons.keyboard_arrow_down_rounded,
        color: colors.textMuted,
        size: 15,
      ),
      decoration: cellDecoration(),
      items: unitItems,
      onChanged: (nextUnit) {
        if (nextUnit == null) return;
        if (selectedIngredient != null &&
            !IngredientService.canConvertUnit(nextUnit, selectedIngredient.unit)) {
          showAppErrorDialog(
            context,
            Exception(
              '${selectedIngredient.name} is stocked in ${selectedIngredient.unit}. $nextUnit cannot be converted to ${selectedIngredient.unit}.',
            ),
          );
          return;
        }
        final nextQty =
            _quantityForUnitChange(line, nextUnit, selectedIngredient);
        setState(() {
          _ingredientLines[idx] = line.copyWith(
            quantity: nextQty,
            unit: nextUnit,
          );
          qtyCtrl.text = _formatRecipeQuantity(nextQty);
          _recalcLiveCost();
        });
      },
    );

    final yieldField = TextFormField(
      controller: yieldCtrl,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
      style: TextStyle(fontSize: 12.5, color: colors.textPrimary),
      decoration: cellDecoration(
        hint: selectedIngredient != null
            ? _formatRecipeQuantity(selectedIngredient.effectiveYieldPercent)
            : '100',
      ),
      onChanged: (v) {
        final trimmed = v.trim();
        final parsed = trimmed.isEmpty ? null : double.tryParse(trimmed);
        final valid = (parsed != null &&
                parsed.isFinite &&
                parsed > 0 &&
                parsed <= 100)
            ? parsed
            : null;
        _ingredientLines[idx] = line.copyWith(yieldPercent: valid);
        _recalcLiveCost();
      },
    );

    final costLabel = isIncompatible
        ? Text(
            'Unit error',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: colors.warning,
            ),
          )
        : Text(
            lineCost == null ? '—' : CurrencyFormatter.format(lineCost),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          );

    if (compact) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          border: isLast ? null : Border(bottom: BorderSide(color: colors.border)),
        ),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(child: ingredientDropdown),
                IconButton(
                  icon: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: colors.textMuted,
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _removeIngredientRow(idx),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                SizedBox(width: 74, child: qtyField),
                const SizedBox(width: 8),
                SizedBox(width: 84, child: unitDropdown),
                const SizedBox(width: 8),
                SizedBox(width: 64, child: yieldField),
                const Spacer(),
                costLabel,
              ],
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        border: isLast ? null : Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            flex: 38,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ingredientDropdown,
                if (selectedIngredient != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3, left: 2),
                    child: Text(
                      '${CurrencyFormatter.format(selectedIngredient.safeCostPerUnit)} / ${selectedIngredient.unit}'
                      '${selectedIngredient.effectiveYieldPercent < 100 ? ' · ${_formatRecipeQuantity(selectedIngredient.effectiveYieldPercent)}% yield' : ''}',
                      style: TextStyle(fontSize: 11, color: colors.textMuted),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(width: 72, child: qtyField),
          const SizedBox(width: 8),
          SizedBox(width: 82, child: unitDropdown),
          const SizedBox(width: 8),
          SizedBox(width: 64, child: yieldField),
          const SizedBox(width: 8),
          SizedBox(
            width: 82,
            child: Align(
              alignment: Alignment.centerRight,
              child: costLabel,
            ),
          ),
          SizedBox(
            width: 34,
            child: IconButton(
              icon: Icon(
                Icons.remove_circle_outline,
                color: colors.textMuted,
                size: 18,
              ),
              visualDensity: VisualDensity.compact,
              onPressed: () => _removeIngredientRow(idx),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInstructionsHeader(AppThemeColors colors) {
    return Row(
      children: [
        _sectionHeading(colors, 'Preparation Steps'),
        const Spacer(),
        OutlinedButton.icon(
          onPressed: _addInstructionRow,
          icon: const Icon(Icons.add, size: 16),
          label: const Text('Add Step'),
          style: OutlinedButton.styleFrom(
            foregroundColor: colors.textPrimary,
            side: BorderSide(color: colors.borderStrong),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            textStyle: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildInstructionsList(AppThemeColors colors) {
    return ReorderableListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: _instructions.length,
      onReorder: (oldIdx, newIdx) {
        setState(() {
          if (newIdx > oldIdx) newIdx--;
          final item = _instructions.removeAt(oldIdx);
          _instructions.insert(newIdx, item);
          final ctrl = _instructionControllers.removeAt(oldIdx);
          _instructionControllers.insert(newIdx, ctrl);
        });
      },
      itemBuilder: (ctx, idx) {
        final ctr = _instructionControllers[idx];
        return Container(
          key: ObjectKey(ctr),
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${idx + 1}.',
                  style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextFormField(
                  controller: ctr,
                  maxLines: null,
                  style: TextStyle(fontSize: 13, color: colors.textPrimary),
                  decoration: InputDecoration(
                    hintText: 'Describe this step…',
                    hintStyle: TextStyle(color: colors.textMuted, fontSize: 13),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 4),
                  ),
                  onChanged: (v) => _instructions[idx] = v,
                ),
              ),
              IconButton(
                icon: Icon(
                  Icons.close_rounded,
                  color: colors.textMuted,
                  size: 16,
                ),
                visualDensity: VisualDensity.compact,
                onPressed: _instructions.length > 1
                    ? () => _removeInstructionRow(idx)
                    : () {
                        ctr.clear();
                        _instructions[idx] = '';
                      },
              ),
              ReorderableDragStartListener(
                index: idx,
                child: Padding(
                  padding: const EdgeInsets.only(top: 6, left: 2),
                  child: Icon(
                    Icons.drag_indicator,
                    color: colors.textMuted,
                    size: 18,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildMenuItemPicker(AppThemeColors colors) {
    return InkWell(
      onTap: _loadingMenuItems
          ? null
          : () {
              if (_menuItemLoadError) {
                setState(() => _loadingMenuItems = true);
                _loadMenuItems();
              } else {
                _showMenuItemPickerDialog();
              }
            },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: _linkedMenuItemId != null
                ? colors.primary.withValues(alpha: 0.45)
                : colors.border,
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.restaurant_menu_outlined,
              color: _linkedMenuItemId != null
                  ? colors.primary
                  : colors.textMuted,
              size: 17,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _loadingMenuItems
                  ? Text(
                      'Loading menu items…',
                      style: TextStyle(color: colors.textMuted, fontSize: 13),
                    )
                  : _menuItemLoadError
                      ? Text(
                          'Failed to load menu items. Tap to retry.',
                          style: TextStyle(color: colors.warning, fontSize: 12.5),
                        )
                      : Text(
                          _linkedMenuItemName ?? 'Link a menu item (optional)',
                          style: TextStyle(
                            color: _linkedMenuItemId != null
                                ? colors.textPrimary
                                : colors.textMuted,
                            fontSize: 13,
                            fontWeight: _linkedMenuItemId != null
                                ? FontWeight.w600
                                : FontWeight.normal,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
            ),
            if (_linkedMenuItemId != null)
              InkWell(
                onTap: () => setState(() {
                  _linkedMenuItemId = null;
                  _linkedMenuItemName = null;
                }),
                child: Icon(Icons.close, size: 16, color: colors.textMuted),
              )
            else
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: colors.textMuted,
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showMenuItemPickerDialog() async {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _MenuItemPickerSheet(
        items: _allMenuItems,
        currentId: _linkedMenuItemId,
        onSelect: (id, name) {
          setState(() {
            _linkedMenuItemId = id;
            _linkedMenuItemName = name;
          });
        },
      ),
    );
  }

  Widget _buildPhotoRow(AppThemeColors colors) {
    return SizedBox(
      height: 72,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          InkWell(
            onTap: _pickPhoto,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              width: 72,
              height: 72,
              margin: const EdgeInsets.only(right: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: colors.borderStrong),
                color: colors.surface,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.add_photo_alternate_outlined,
                    color: colors.textMuted,
                    size: 22,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Photo',
                    style: TextStyle(color: colors.textMuted, fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
          ..._existingPhotoUrls.asMap().entries.map(
                (entry) => Stack(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: AppCachedImage(
                        imageUrl: entry.value,
                        width: 72,
                        height: 72,
                        borderRadius: BorderRadius.circular(8),
                        fallbackIcon: Icons.broken_image_outlined,
                        fallbackColor: colors.textMuted,
                        backgroundColor: colors.surfaceSubtle,
                      ),
                    ),
                    Positioned(
                      top: 3,
                      right: 11,
                      child: InkWell(
                        onTap: () => setState(
                          () => _existingPhotoUrls.removeAt(entry.key),
                        ),
                        child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: colors.danger,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.close,
                            color: Colors.white,
                            size: 11,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ..._newPhotoBytes.asMap().entries.map(
                (entry) => Stack(
                  children: [
                    Container(
                      width: 72,
                      height: 72,
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        image: DecorationImage(
                          image: MemoryImage(entry.value),
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                    Positioned(
                      top: 3,
                      right: 11,
                      child: InkWell(
                        onTap: () => setState(
                          () => _newPhotoBytes.removeAt(entry.key),
                        ),
                        child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: colors.danger,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.close,
                            color: Colors.white,
                            size: 11,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  Future<void> _pickPhoto() async {
    final colors = context.appColors;
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.camera_alt_outlined, color: colors.textSecondary),
              title: Text('Camera', style: TextStyle(color: colors.textPrimary)),
              onTap: () => Navigator.pop(context, ImageSource.camera),
            ),
            ListTile(
              leading:
                  Icon(Icons.photo_library_outlined, color: colors.textSecondary),
              title: Text('Gallery', style: TextStyle(color: colors.textPrimary)),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;
    final picked =
        await _imagePicker.pickImage(source: source, imageQuality: 75);
    if (picked != null && mounted) {
      final bytes = await picked.readAsBytes();
      if (bytes.isNotEmpty) {
        setState(() => _newPhotoBytes.add(bytes));
      }
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final validationMessage = _validateRecipeLinesForSave();
    if (validationMessage != null) {
      await showAppErrorDialog(context, Exception(validationMessage));
      return;
    }
    setState(() => _isLoading = true);
    try {
      final isEdit = widget.existing != null;
      final id = widget.existing?.id ??
          FirebaseFirestore.instance
              .collection(AppConstants.collectionRecipes)
              .doc()
              .id;

      final uploadedUrls = <String>[];
      for (int i = 0; i < _newPhotoBytes.length; i++) {
        final timestamp = DateTime.now().millisecondsSinceEpoch;
        final ref = FirebaseStorage.instance
            .ref()
            .child('recipes/$id/photo_${timestamp}_$i.jpg');
        await ref.putData(
          _newPhotoBytes[i],
          SettableMetadata(contentType: 'image/jpeg'),
        );
        uploadedUrls.add(await ref.getDownloadURL());
      }

      final allPhotoUrls = [..._existingPhotoUrls, ...uploadedUrls];
      final cleanInstructions =
          _instructions.where((s) => s.trim().isNotEmpty).toList();
      final now = DateTime.now();
      final nameAr = _nameArCtr.text.trim();

      final recipe = RecipeModel(
        id: id,
        branchIds: widget.branchIds,
        name: _nameCtr.text.trim(),
        nameAr: nameAr.isNotEmpty ? nameAr : null,
        description: _descCtr.text.trim(),
        ingredients: _normalizedRecipeLinesForSave(),
        totalCost: _liveCost,
        instructions: cleanInstructions,
        prepTimeMinutes: int.tryParse(_prepTimeCtr.text) ?? 0,
        yield_: _yieldCtr.text.trim(),
        servingSize: _servingSizeCtr.text.trim(),
        difficultyLevel: _difficultyLevel,
        categoryTags: _categoryTags,
        allergenTags: _allergenTags,
        photoUrls: allPhotoUrls,
        linkedMenuItemId: _linkedMenuItemId,
        linkedMenuItemName: _linkedMenuItemName,
        isActive: _isActive,
        isGlobal: _isGlobal,
        createdAt: widget.existing?.createdAt ?? now,
        updatedAt: now,
      );

      if (isEdit) {
        await widget.service.updateRecipe(
          recipe,
          previousLinkedMenuItemId: widget.existing?.linkedMenuItemId,
        );
      } else {
        await widget.service.addRecipe(recipe);
      }

      if (mounted) {
        final colors = context.appColors;
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(isEdit ? 'Recipe updated.' : 'Recipe created.'),
            backgroundColor: colors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Widget _sectionHeading(AppThemeColors colors, String label) {
    return Text(
      label.toUpperCase(),
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
        color: colors.textMuted,
      ),
    );
  }

  Widget _buildTextInput(
    AppThemeColors colors,
    TextEditingController ctr,
    String label, {
    String? hint,
    bool required = false,
    int maxLines = 1,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    TextDirection? textDirection,
  }) {
    return TextFormField(
      controller: ctr,
      maxLines: maxLines,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      textDirection: textDirection,
      style: TextStyle(fontSize: 13.5, color: colors.textPrimary),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        labelStyle: TextStyle(color: colors.textMuted, fontSize: 13),
        hintStyle: TextStyle(color: colors.textMuted, fontSize: 13),
        filled: true,
        fillColor: colors.surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: colors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: colors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: colors.primary, width: 1.4),
        ),
      ),
      validator: required
          ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null
          : null,
    );
  }

  Widget _buildDifficultyDropdown(AppThemeColors colors) {
    final items = SafeDropdown.uniqueItems(
      RecipeModel.difficultyLevels.map(
        (level) => DropdownMenuItem<String>(
          value: level,
          child: Text(
            RecipeModel.difficultyLabel(level),
            style: TextStyle(fontSize: 13.5, color: colors.textPrimary),
          ),
        ),
      ),
    );
    return DropdownButtonFormField<String>(
      value: SafeDropdown.value(
        _difficultyLevel,
        items,
        fallback: 'easy',
      ),
      dropdownColor: colors.surface,
      style: TextStyle(fontSize: 13.5, color: colors.textPrimary),
      decoration: InputDecoration(
        labelText: 'Difficulty',
        labelStyle: TextStyle(color: colors.textMuted, fontSize: 13),
        filled: true,
        fillColor: colors.surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: colors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: colors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: colors.primary, width: 1.4),
        ),
      ),
      items: items,
      onChanged: (v) {
        if (v != null) setState(() => _difficultyLevel = v);
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// MENU ITEM PICKER SHEET
// ─────────────────────────────────────────────────────────────────────────────

class _MenuItemPickerSheet extends StatefulWidget {
  final List<Map<String, dynamic>> items;
  final String? currentId;
  final void Function(String, String) onSelect;

  const _MenuItemPickerSheet({
    required this.items,
    required this.currentId,
    required this.onSelect,
  });

  @override
  State<_MenuItemPickerSheet> createState() => _MenuItemPickerSheetState();
}

class _MenuItemPickerSheetState extends State<_MenuItemPickerSheet> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final filtered = widget.items.where((m) {
      final name = m['name']?.toString().toLowerCase() ?? '';
      return _search.isEmpty || name.contains(_search);
    }).toList();

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 18),
          height: MediaQuery.of(context).size.height * 0.68,
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            children: [
              Text(
                'Link Menu Item',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  style: TextStyle(color: colors.textPrimary, fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: 'Search menu items…',
                    hintStyle: TextStyle(color: colors.textMuted, fontSize: 13),
                    prefixIcon: Icon(
                      Icons.search,
                      color: colors.textMuted,
                      size: 18,
                    ),
                    filled: true,
                    fillColor: colors.surfaceSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  onChanged: (v) => setState(() => _search = v.toLowerCase()),
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Text(
                          'No items found',
                          style: TextStyle(color: colors.textMuted),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) =>
                            Divider(height: 1, color: colors.border),
                        itemBuilder: (ctx, i) {
                          final item = filtered[i];
                          final id = item['id'].toString();
                          final name = (item['name'] ?? '').toString();
                          final selected = id == widget.currentId;
                          final rawPrice = item['price'] ?? item['sellingPrice'];
                          final price = rawPrice is num
                              ? rawPrice.toDouble()
                              : double.tryParse(rawPrice?.toString() ?? '') ?? 0;

                          return ListTile(
                            dense: true,
                            onTap: () {
                              widget.onSelect(id, name);
                              Navigator.pop(context);
                            },
                            title: Text(
                              name,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: selected
                                    ? colors.primary
                                    : colors.textPrimary,
                              ),
                            ),
                            subtitle: item['category'] != null
                                ? Text(
                                    item['category'].toString(),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: colors.textMuted,
                                    ),
                                  )
                                : null,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (price > 0)
                                  Text(
                                    CurrencyFormatter.format(price),
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: colors.textMuted,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                if (selected) ...[
                                  const SizedBox(width: 8),
                                  Icon(
                                    Icons.check_circle,
                                    color: colors.primary,
                                    size: 18,
                                  ),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// SHARED SMALL UI HELPERS
// ─────────────────────────────────────────────────────────────────────────────

Widget _difficultyPill(AppThemeColors colors, String level) {
  final Color fg;
  switch (level) {
    case 'easy':
      fg = colors.success;
      break;
    case 'medium':
      fg = colors.warning;
      break;
    case 'hard':
      fg = colors.danger;
      break;
    default:
      fg = colors.textMuted;
  }
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
    decoration: BoxDecoration(
      color: fg.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(5),
      border: Border.all(color: fg.withValues(alpha: 0.25)),
    ),
    child: Text(
      RecipeModel.difficultyLabel(level),
      style: TextStyle(
        color: fg,
        fontSize: 11,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

Widget _foodCostBadge(AppThemeColors colors, double? pct) {
  if (pct == null || !pct.isFinite) {
    return Text('—', style: TextStyle(color: colors.textMuted, fontSize: 12.5));
  }
  final fg = pct <= 28
      ? colors.success
      : pct <= 35
          ? colors.warning
          : colors.danger;
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
    decoration: BoxDecoration(
      color: fg.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(5),
    ),
    child: Text(
      '${pct.toStringAsFixed(1)}%',
      style: TextStyle(
        color: fg,
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

String _titleCase(String raw) {
  if (raw.isEmpty) return raw;
  return raw
      .split('_')
      .where((p) => p.isNotEmpty)
      .map((p) => '${p[0].toUpperCase()}${p.substring(1)}')
      .join(' ');
}
