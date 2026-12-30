import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../main.dart';
import '../../services/inventory/purchase_order_service.dart';
import '../../services/inventory/supplier_import_service.dart';
import '../../Models/inventory/supplier.dart';
import '../../Models/IngredientModel.dart';
import '../../services/ingredients/ingredient_service.dart';
import 'components/supplier_card.dart';
import 'components/supplier_email_dialog.dart';
import 'components/supplier_form_sheet.dart';
import 'components/supplier_price_list_panel.dart';
import 'components/supplier_purchase_orders_list.dart';
import '../../services/core/global_search_service.dart';
import '../../services/core/screen_action_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../services/core/industry_context_service.dart';

class SuppliersScreen extends StatefulWidget {
  const SuppliersScreen({
    super.key,
    this.initialSearchQuery = '',
    this.initialExpandedSupplierId,
  });

  final String initialSearchQuery;
  final String? initialExpandedSupplierId;

  @override
  State<SuppliersScreen> createState() => _SuppliersScreenState();
}

enum _SupplierViewMode { grid, list }

class _SuppliersScreenState extends State<SuppliersScreen> {
  String _filter = 'all';
  String _categoryFilter = 'All';
  String _sortOrder = 'name';
  _SupplierViewMode _viewMode = _SupplierViewMode.grid;
  bool _isImportingSuppliers = false;
  String? _expandedSupplierId;

  Map<String, IngredientModel> _ingredientsById = {};
  Map<String, List<IngredientModel>> _ingredientsBySupplierId = {};
  StreamSubscription? _ingredientSub;
  String _ingredientScopeKey = '';
  Stream<List<Supplier>>? _supplierStream;
  String _supplierStreamKey = '';

  final List<String> availableCategories = [
    'Produce',
    'Dairy',
    'Meat',
    'Poultry',
    'Seafood',
    'Spices',
    'Dry Goods',
    'Beverages',
    'Packaging',
    'Other'
  ];

  bool _isTogglingStatus = false;
  bool _hasUpdatedGlobalSearch = false;
  List<IngredientModel> _ingredientListCache = const [];
  final Set<String> _togglingSupplierIds = <String>{};

  String _friendlyError(Object error, String fallback) {
    final raw = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
    if (raw.isEmpty ||
        raw.contains('cloud_firestore') ||
        raw.contains('package:') ||
        raw.contains('permission-denied')) {
      return fallback;
    }
    return raw;
  }

  @override
  void initState() {
    super.initState();
    _expandedSupplierId = widget.initialExpandedSupplierId;
    final initialQuery = widget.initialSearchQuery.trim();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (initialQuery.isNotEmpty && mounted) {
        _hasUpdatedGlobalSearch = true;
        context
            .read<GlobalSearchService>()
            .updateQuery(initialQuery.toLowerCase());
      }
      if (mounted) _loadIngredients();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter = Provider.of<BranchFilterService>(context, listen: false);
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    _loadIngredients(branchIds);
  }

  void _loadIngredients([List<String>? branchIds]) {
    final effectiveBranchIds = branchIds ??
        context
            .read<BranchFilterService>()
            .getFilterBranchIds(context.read<UserScopeService>().branchIds);
    final scopeKey = _branchScopeKey(effectiveBranchIds);
    if (_ingredientScopeKey == scopeKey) return;

    _ingredientScopeKey = scopeKey;
    _ingredientSub?.cancel();

    if (effectiveBranchIds.isEmpty) {
      if (mounted) {
        setState(() => _setIngredientIndexes(const []));
      }
      return;
    }

    final service = context.read<IngredientService>();
    _ingredientSub = service.streamAllIngredients(effectiveBranchIds).listen(
      (list) {
        if (mounted) {
          setState(() => _setIngredientIndexes(list));
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('Supplier ingredient stream failed: $error');
        if (mounted) {
          setState(() => _setIngredientIndexes(const []));
        }
      },
    );
  }

  void _setIngredientIndexes(List<IngredientModel> ingredients) {
    final byId = <String, IngredientModel>{};
    final bySupplierId = <String, List<IngredientModel>>{};

    for (final ingredient in ingredients) {
      byId[ingredient.id] = ingredient;
      for (final supplierId in ingredient.supplierIds) {
        final cleanSupplierId = supplierId.trim();
        if (cleanSupplierId.isEmpty) continue;
        bySupplierId.putIfAbsent(cleanSupplierId, () => []).add(ingredient);
      }
    }

    for (final list in bySupplierId.values) {
      list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }

    _ingredientsById = byId;
    _ingredientsBySupplierId = bySupplierId;
    _ingredientListCache = byId.values.toList(growable: false);
  }

  String _branchScopeKey(List<String> branchIds) {
    final sorted = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return sorted.join('|');
  }

  Stream<List<Supplier>> _getSupplierStream(
    PurchaseOrderService service,
    List<String> branchIds,
    bool? isActive,
  ) {
    final key =
        '${_branchScopeKey(branchIds)}|${isActive == null ? 'all' : isActive ? 'active' : 'inactive'}';
    if (_supplierStream == null || _supplierStreamKey != key) {
      _supplierStreamKey = key;
      _supplierStream = service.streamSuppliers(branchIds, isActive: isActive);
    }
    return _supplierStream!;
  }

  @override
  void dispose() {
    _ingredientSub?.cancel();
    if (_hasUpdatedGlobalSearch) {
      try {
        context.read<GlobalSearchService>().updateQuery('');
      } catch (_) {}
    }
    super.dispose();
  }

  void _showSnackBar(String message, {Color backgroundColor = Colors.red}) {
    if (!mounted) return;
    if (backgroundColor == Colors.red) {
      showAppErrorDialog(context, Exception(message));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: backgroundColor),
    );
  }

  Future<void> _handleSupplierImport(List<String> branchIds) async {
    if (_isImportingSuppliers) return;

    final progress = ValueNotifier<String>('Preparing supplier import');
    setState(() => _isImportingSuppliers = true);
    bool dialogShown = false;

    try {
      dialogShown = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          content: ValueListenableBuilder<String>(
            valueListenable: progress,
            builder: (_, val, __) => Row(
              children: [
                const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 16),
                Expanded(child: Text(val)),
              ],
            ),
          ),
        ),
      );

      final result = await SupplierImportService().pickAndImportSuppliers(
        branchIds: branchIds,
        onProgress: (msg) => progress.value = msg,
      );

      if (mounted && dialogShown) {
        dialogShown = false;
        Navigator.of(context, rootNavigator: true).maybePop();
      }

      if (result != null) {
        _showSnackBar(
          'Import complete: ${result.createdCount} added, ${result.updatedCount} updated, ${result.skippedCount} skipped',
          backgroundColor: Colors.green,
        );
      }
    } catch (e) {
      if (mounted && dialogShown) {
        dialogShown = false;
        Navigator.of(context, rootNavigator: true).maybePop();
      }
      _showSnackBar(_friendlyError(e, 'Could not import suppliers.'));
    } finally {
      progress.dispose();
      if (mounted) setState(() => _isImportingSuppliers = false);
    }
  }

  Future<void> _openSupplierForm(List<String> branchIds,
      {Supplier? existing}) async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SupplierFormSheet(
        existingSupplier: existing,
        branchIds: branchIds,
        availableCategories: availableCategories,
      ),
    );

    if (result == true) {
      _showSnackBar(existing == null ? 'Supplier added' : 'Supplier updated',
          backgroundColor: Colors.green);
    }
  }

  Future<void> _openSupplierEmailDialog(Supplier supplier) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SupplierEmailDialog(supplier: supplier),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final poService = context.watch<PurchaseOrderService>();

    bool? streamIsActive;
    if (_filter == 'active') streamIsActive = true;
    if (_filter == 'inactive') streamIsActive = false;

    final searchService = context.watch<GlobalSearchService>();
    final actionService = context.watch<ScreenActionService>();
    final currentSearchQuery = searchService.query.trim().toLowerCase();
    final supplierStream =
        _getSupplierStream(poService, branchIds, streamIsActive);
    final isPhone = MediaQuery.sizeOf(context).width < 600;

    if (actionService.pendingAction == ScreenAction.importSuppliers ||
        actionService.pendingAction == ScreenAction.addSupplier) {
      final pending = actionService.pendingAction;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (actionService.pendingAction != pending) return;
        actionService.clearAction();
        if (pending == ScreenAction.importSuppliers) {
          _handleSupplierImport(branchIds);
        } else {
          _openSupplierForm(branchIds);
        }
      });
    }

    final pendingFocus = actionService.consumePendingSupplierFocus();
    if (pendingFocus != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (pendingFocus.searchQuery.isNotEmpty) {
          _hasUpdatedGlobalSearch = true;
          context
              .read<GlobalSearchService>()
              .updateQuery(pendingFocus.searchQuery.toLowerCase());
        }
        if (pendingFocus.expandedSupplierId != null &&
            pendingFocus.expandedSupplierId!.isNotEmpty) {
          setState(() {
            _expandedSupplierId = pendingFocus.expandedSupplierId;
          });
        }
      });
    }

    final canPopStandalone = Navigator.canPop(context);
    final ingredientScopeKey = _branchScopeKey(branchIds);
    if (_ingredientScopeKey != ingredientScopeKey) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadIngredients(branchIds);
      });
    }


    return Scaffold(
      backgroundColor:
          canPopStandalone ? context.appColors.surface : Colors.transparent,
      body: Column(
        children: [
          Expanded(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                isPhone ? 16 : 32,
                isPhone ? 16 : 32,
                isPhone ? 16 : 32,
                isPhone ? 28 : 32,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildFilterRow(theme),
                  const SizedBox(height: 16),
                  Expanded(
                    child: StreamBuilder<List<Supplier>>(
                      stream: supplierStream,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState ==
                            ConnectionState.waiting) {
                          return const QoreShimmer(
                            child: Column(
                              children: [
                                QoreSkeletonBox(height: 84, radius: 14),
                                SizedBox(height: 12),
                                QoreSkeletonBox(height: 84, radius: 14),
                                SizedBox(height: 12),
                                QoreSkeletonBox(height: 84, radius: 14),
                              ],
                            ),
                          );
                        }
                        if (snapshot.hasError) {
                          debugPrint(
                              'Suppliers stream failed: ${snapshot.error}');
                          return _buildEmptyState(
                            theme: theme,
                            message:
                                'Suppliers could not load. Refresh this screen and try again.',
                          );
                        }

                        final allSuppliers = snapshot.data ?? const [];
                        final dynamicCategories = allSuppliers
                            .expand((s) => s.supplierCategories)
                            .map((c) => c.trim())
                            .where((c) => c.isNotEmpty)
                            .toSet();

                        final displayCategories = [
                          ...availableCategories,
                          ...dynamicCategories
                              .where((c) => !availableCategories.contains(c))
                        ];

                        var suppliers = allSuppliers
                            .where((s) =>
                                _matchesSupplierSearch(s, currentSearchQuery))
                            .where((s) =>
                                _categoryFilter == 'All' ||
                                s.supplierCategories.contains(_categoryFilter))
                            .toList();

                        if (_sortOrder == 'rating') {
                          suppliers.sort(
                              (a, b) => b.ratingAvg.compareTo(a.ratingAvg));
                        } else {
                          suppliers.sort((a, b) => a.companyName
                              .toLowerCase()
                              .compareTo(b.companyName.toLowerCase()));
                        }

                        final hasActiveFilters = _categoryFilter != 'All' ||
                            currentSearchQuery.isNotEmpty ||
                            _filter != 'all';

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildCategoryFilter(theme, displayCategories),
                            const SizedBox(height: 20),
                            Expanded(
                              child: suppliers.isEmpty
                                  ? _buildEmptyState(
                                      theme: theme,
                                      hasActiveFilters: hasActiveFilters,
                                      activeCategory: _categoryFilter,
                                      searchQuery: currentSearchQuery,
                                      onClearFilters: () {
                                        setState(() {
                                          _categoryFilter = 'All';
                                          _filter = 'all';
                                        });
                                        context
                                            .read<GlobalSearchService>()
                                            .clearQuery();
                                      },
                                    )
                                  : (_viewMode == _SupplierViewMode.list
                                      ? _buildSupplierList(
                                          suppliers, branchIds)
                                      : _buildSupplierGrid(
                                          suppliers, branchIds)),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  bool _matchesSupplierSearch(Supplier supplier, String query) {
    if (query.isEmpty) return true;
    final ingredientNames = _ingredientsForSupplier(supplier)
        .map((ingredient) => '${ingredient.name} ${ingredient.category}')
        .join(' ');
    final haystack = [
      supplier.companyName,
      supplier.contactPerson,
      supplier.email,
      supplier.phone,
      supplier.address,
      supplier.notes,
      supplier.paymentTerms,
      supplier.supplierCategories.join(' '),
      ingredientNames,
    ].join(' ').toLowerCase();
    return haystack.contains(query);
  }

  List<IngredientModel> _ingredientsForSupplier(Supplier supplier) {
    final explicitIngredientIds = supplier.ingredientIds.toSet();
    final result = <String, IngredientModel>{
      for (final ingredient
          in _ingredientsBySupplierId[supplier.id] ?? const <IngredientModel>[])
        ingredient.id: ingredient,
      for (final ingredientId in explicitIngredientIds)
        if (_ingredientsById[ingredientId] != null)
          ingredientId: _ingredientsById[ingredientId]!,
    };
    final ingredients = result.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return ingredients;
  }

  Widget _buildFilterRow(ThemeData theme) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final canPopStandalone = Navigator.canPop(context);
        final title = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canPopStandalone) ...[
              IconButton(
                tooltip: 'Back',
                icon: Icon(Icons.arrow_back_rounded,
                    color: context.appColors.textPrimary),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: 4),
            ],
            Text(
              '${context.watch<IndustryContextService>().strings.supplier} Directory',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: context.appColors.textPrimary,
              ),
            ),
          ],
        );
        final controls = Wrap(
          spacing: 10,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.end,
          children: [
            _buildSortFilterGroup(),
            _buildStatusFilterGroup(),
            _buildViewModeToggle(),
          ],
        );

        if (constraints.maxWidth < 720) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              title,
              const SizedBox(height: 12),
              controls,
            ],
          );
        }

        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            title,
            Flexible(child: controls),
          ],
        );
      },
    );
  }

  Widget _buildSortFilterGroup() {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _sortOrder,
          icon: Icon(Icons.sort, size: 18, color: colors.textSecondary),
          isDense: true,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
          onChanged: (String? newValue) {
            if (newValue != null) {
              setState(() => _sortOrder = newValue);
            }
          },
          items: const [
            DropdownMenuItem(
              value: 'name',
              child: Text('Sort by Name'),
            ),
            DropdownMenuItem(
              value: 'rating',
              child: Text('Sort by Rating'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusFilterGroup() {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _statusFilterButton('All', 'all'),
          _statusFilterButton('Active', 'active'),
          _statusFilterButton('Inactive', 'inactive'),
        ],
      ),
    );
  }

  Widget _buildViewModeToggle() {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _viewModeButton(
            mode: _SupplierViewMode.grid,
            icon: Icons.grid_view_rounded,
            label: 'Grid',
          ),
          _viewModeButton(
            mode: _SupplierViewMode.list,
            icon: Icons.view_list_rounded,
            label: 'List',
          ),
        ],
      ),
    );
  }

  Widget _statusFilterButton(String label, String value) {
    final isSelected = _filter == value;
    final colors = context.appColors;
    final primary = colors.primary;
    return InkWell(
      onTap: () => setState(() {
        _filter = value;
        _expandedSupplierId = null;
      }),
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? primary : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? Colors.white : colors.textSecondary,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            fontSize: 13,
          ),
        ),
      ),
    );
  }

  Widget _viewModeButton({
    required _SupplierViewMode mode,
    required IconData icon,
    required String label,
  }) {
    final selected = _viewMode == mode;
    final colors = context.appColors;
    return InkWell(
      onTap: () => setState(() {
        _viewMode = mode;
      }),
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? colors.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 16,
              color: selected ? Colors.white : colors.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : colors.textSecondary,
                fontWeight: selected ? FontWeight.bold : FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryFilter(ThemeData theme, List<String> displayCategories) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _categoryChip('All', theme),
          ...displayCategories.map((c) => Padding(
                padding: const EdgeInsets.only(left: 8),
                child: _categoryChip(c, theme),
              )),
        ],
      ),
    );
  }

  Widget _categoryChip(String label, ThemeData theme) {
    final selected = _categoryFilter == label;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _categoryFilter = label),
      selectedColor: theme.colorScheme.primary,
      backgroundColor: theme.brightness == Brightness.dark
          ? Colors.white.withValues(alpha: 0.05)
          : const Color(0xFFF1F5F9),
      labelStyle: TextStyle(
        color: selected
            ? Colors.white
            : theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.8),
        fontWeight: selected ? FontWeight.bold : FontWeight.normal,
      ),
    );
  }

  Widget _buildSupplierGrid(List<Supplier> suppliers, List<String> branchIds) {
    return LayoutBuilder(
      builder: (context, constraints) {
        int crossAxisCount = constraints.maxWidth >= 1200
            ? 3
            : (constraints.maxWidth >= 800 ? 2 : 1);
        final cardWidth = ((constraints.maxWidth - ((crossAxisCount - 1) * 24)) /
                    crossAxisCount -
                0.1)
            .clamp(220.0, constraints.maxWidth);

        return SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 32),
          child: Wrap(
            spacing: 24,
            runSpacing: 24,
            children: suppliers
                .map((s) => SizedBox(
                      width: cardWidth,
                      child: SupplierCard(
                        supplier: s,
                        branchIds: branchIds,
                        onEdit: () => _openSupplierForm(branchIds, existing: s),
                        onEmail: () => _openSupplierEmailDialog(s),
                        initiallyExpanded: _expandedSupplierId == s.id,
                      ),
                    ))
                .toList(),
          ),
        );
      },
    );
  }

  Widget _buildSupplierList(List<Supplier> suppliers, List<String> branchIds) {
    return ListView.separated(
      key: const PageStorageKey<String>('supplier_list_view'),
      padding: const EdgeInsets.only(bottom: 32),
      itemCount: suppliers.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final supplier = suppliers[index];
        return _buildSupplierListRow(supplier, branchIds);
      },
    );
  }

  Widget _buildSupplierListRow(Supplier supplier, List<String> branchIds) {
    final colors = context.appColors;
    final isExpanded = _expandedSupplierId == supplier.id;
    final ingredients = _ingredientsForSupplier(supplier);

    return AnimatedContainer(
      key: ValueKey<String>('supplier_row_${supplier.id}'),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isExpanded
              ? colors.primary.withValues(alpha: 0.55)
              : colors.border,
          width: isExpanded ? 1.4 : 1,
        ),
        boxShadow: colors.panelShadow(blur: isExpanded ? 24 : 14, y: 6),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => _toggleExpandedSupplier(supplier.id),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _supplierAvatar(supplier, size: 48),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                supplier.companyName.isEmpty
                                    ? 'Unnamed supplier'
                                    : supplier.companyName,
                                style: TextStyle(
                                  color: colors.textPrimary,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 16,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 10),
                            _supplierStatusBadge(supplier.isActive),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _supplierMetaChip(
                              Icons.person_outline,
                              supplier.contactPerson.isEmpty
                                  ? 'No contact'
                                  : supplier.contactPerson,
                            ),
                            _supplierMetaChip(
                              Icons.phone_outlined,
                              supplier.phone.isEmpty
                                  ? 'No phone'
                                  : supplier.phone,
                            ),
                            _supplierMetaChip(
                              Icons.restaurant_menu_outlined,
                              '${ingredients.length} ${context.watch<IndustryContextService>().strings.inventoryItems.toLowerCase()}',
                            ),
                            _supplierMetaChip(
                              Icons.payments_outlined,
                              supplier.paymentTerms.isEmpty
                                  ? 'No terms'
                                  : supplier.paymentTerms,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Tooltip(
                    message: 'Price list',
                    child: IconButton(
                      onPressed: () => _toggleExpandedSupplier(supplier.id),
                      icon: const Icon(Icons.price_check_rounded),
                      color: isExpanded ? colors.primary : colors.textSecondary,
                    ),
                  ),
                  Tooltip(
                    message: 'Edit supplier',
                    child: IconButton(
                      onPressed: () =>
                          _openSupplierForm(branchIds, existing: supplier),
                      icon: const Icon(Icons.edit_outlined),
                      color: colors.textSecondary,
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert, color: colors.textMuted),
                    onSelected: (value) {
                      if (value == 'edit') {
                        _openSupplierForm(branchIds, existing: supplier);
                      }
                      if (value == 'email') {
                        _openSupplierEmailDialog(supplier);
                      }
                      if (value == 'status') {
                        _toggleSupplierStatus(supplier);
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'edit',
                        child: Text('Edit Profile'),
                      ),
                      const PopupMenuItem(
                        value: 'email',
                        child: Text('Email Supplier'),
                      ),
                      PopupMenuItem(
                        value: 'status',
                        child: Text(
                          supplier.isActive ? 'Deactivate' : 'Activate',
                        ),
                      ),
                    ],
                  ),
                  IconButton(
                    tooltip: isExpanded ? 'Collapse' : 'Expand',
                    onPressed: () => _toggleExpandedSupplier(supplier.id),
                    icon: AnimatedRotation(
                      turns: isExpanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: const Icon(Icons.keyboard_arrow_down_rounded),
                    ),
                    color: colors.primary,
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            child: isExpanded
                ? _buildExpandedSupplierDetails(
                    supplier,
                    branchIds,
                    ingredients,
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  void _toggleExpandedSupplier(String supplierId) {
    setState(() {
      _expandedSupplierId =
          _expandedSupplierId == supplierId ? null : supplierId;
    });
  }

  Future<void> _toggleSupplierStatus(Supplier supplier) async {
    if (_isTogglingStatus || _togglingSupplierIds.contains(supplier.id)) return;
    if (supplier.isActive) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Deactivate Supplier?'),
          content: Text(
            'Deactivate ${supplier.companyName}? You can reactivate them later.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: TextButton.styleFrom(foregroundColor: Colors.red),
              child: const Text('Deactivate'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    }
    _isTogglingStatus = true;
    _togglingSupplierIds.add(supplier.id);
    final poService = context.read<PurchaseOrderService>();
    final successColor = context.appColors.success;
    try {
      await poService.saveSupplier(
        supplier.copyWith(isActive: !supplier.isActive),
      );
      if (!mounted) return;
      _showSnackBar(
        supplier.isActive ? 'Supplier deactivated' : 'Supplier activated',
        backgroundColor: successColor,
      );
    } catch (e) {
      if (!mounted) return;
      _showSnackBar(_friendlyError(e, 'Could not update supplier status.'));
    } finally {
      _isTogglingStatus = false;
      _togglingSupplierIds.remove(supplier.id);
    }
  }

  Widget _buildExpandedSupplierDetails(
    Supplier supplier,
    List<String> branchIds,
    List<IngredientModel> ingredients,
  ) {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colors.border),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final details = _buildSupplierDetailsPanel(supplier, ingredients);
            final history = _buildSupplierHistoryPanel(supplier, branchIds);
            final priceList = SupplierPriceListPanel(
              supplier: supplier,
              branchIds: branchIds,
              ingredients: _ingredientListCache,
            );

            if (constraints.maxWidth < 920) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  details,
                  const SizedBox(height: 16),
                  priceList,
                  const SizedBox(height: 16),
                  history,
                ],
              );
            }

            return Column(
              children: [
                priceList,
                const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: details),
                    const SizedBox(width: 16),
                    Expanded(flex: 6, child: history),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildSupplierDetailsPanel(
    Supplier supplier,
    List<IngredientModel> ingredients,
  ) {
    final colors = context.appColors;
    final branchFilter = context.watch<BranchFilterService>();
    final supplierBranches = supplier.branchIds
        .where((id) => id.trim().isNotEmpty)
        .map(branchFilter.getBranchName)
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Supplier Details',
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w800,
            fontSize: 15,
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _detailTile(
              icon: Icons.person_outline,
              label: 'Contact',
              value: supplier.contactPerson.isEmpty
                  ? 'Not provided'
                  : supplier.contactPerson,
            ),
            _detailTile(
              icon: Icons.phone_outlined,
              label: 'Phone',
              value: supplier.phone.isEmpty ? 'Not provided' : supplier.phone,
            ),
            _detailTile(
              icon: Icons.email_outlined,
              label: 'Email',
              value: supplier.email.isEmpty ? 'Not provided' : supplier.email,
            ),
            _detailTile(
              icon: Icons.star_outline,
              label: 'Rating',
              value: supplier.hasReceiptRatings
                  ? '${supplier.ratingAvg.toStringAsFixed(1)}/5 (${supplier.ratingCount} receipt${supplier.ratingCount == 1 ? '' : 's'})'
                  : 'No ratings yet',
            ),
          ],
        ),
        const SizedBox(height: 14),
        _detailLine(
          'Address',
          supplier.address.isEmpty ? 'Not provided' : supplier.address,
        ),
        const SizedBox(height: 10),
        _detailLine(
          'Branches',
          supplierBranches.isEmpty
              ? 'All branches'
              : supplierBranches.join(', '),
        ),
        const SizedBox(height: 10),
        _detailLine(
          'Notes',
          supplier.notes.isEmpty ? 'No notes added' : supplier.notes,
        ),
        const SizedBox(height: 16),
        _chipSection(
          title: 'Categories',
          emptyText: 'No categories assigned',
          values: supplier.supplierCategories,
        ),
        const SizedBox(height: 14),
        _chipSection(
          title: 'Supplied Ingredients',
          emptyText: 'No ingredients linked',
          values: ingredients.map((ingredient) => ingredient.name).toList(),
        ),
      ],
    );
  }

  Widget _buildSupplierHistoryPanel(Supplier supplier, List<String> branchIds) {
    final colors = context.appColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Order History',
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w800,
            fontSize: 15,
          ),
        ),
        const SizedBox(height: 14),
        Container(
          height: 320,
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.border),
          ),
          child: SupplierPurchaseOrdersList(
            supplierId: supplier.id,
            branchIds: branchIds,
          ),
        ),
      ],
    );
  }

  Widget _supplierAvatar(Supplier supplier, {double size = 48}) {
    final colors = context.appColors;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.primary.withValues(alpha: 0.22)),
      ),
      alignment: Alignment.center,
      child: Text(
        supplier.initials,
        style: TextStyle(
          color: colors.primary,
          fontSize: size * 0.36,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _supplierStatusBadge(bool isActive) {
    final colors = context.appColors;
    final statusColor = isActive ? colors.success : colors.textMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: statusColor.withValues(alpha: 0.25)),
      ),
      child: Text(
        isActive ? 'Active' : 'Inactive',
        style: TextStyle(
          color: statusColor,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _supplierMetaChip(IconData icon, String label) {
    final colors = context.appColors;
    return Container(
      constraints: const BoxConstraints(maxWidth: 230),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: colors.textMuted),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailTile({
    required IconData icon,
    required String label,
    required String value,
  }) {
    final colors = context.appColors;
    return Container(
      width: 220,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: colors.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailLine(String label, String value) {
    final colors = context.appColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 88,
          child: Text(
            label,
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 12,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 13,
              height: 1.35,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }

  Widget _chipSection({
    required String title,
    required String emptyText,
    required List<String> values,
  }) {
    final colors = context.appColors;
    final cleanValues =
        values.where((value) => value.trim().isNotEmpty).toSet().toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: colors.textMuted,
            fontSize: 12,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 8),
        if (cleanValues.isEmpty)
          Text(
            emptyText,
            style: TextStyle(color: colors.textMuted, fontSize: 13),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: cleanValues
                .map(
                  (value) => Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: colors.primary.withValues(alpha: 0.18),
                      ),
                    ),
                    child: Text(
                      value,
                      style: TextStyle(
                        color: colors.primary,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
      ],
    );
  }

  Widget _buildEmptyState({
    required ThemeData theme,
    String? message,
    bool hasActiveFilters = false,
    String? activeCategory,
    String? searchQuery,
    VoidCallback? onClearFilters,
  }) {
    final colors = context.appColors;
    final isFiltered = hasActiveFilters ||
        (activeCategory != null && activeCategory != 'All') ||
        (searchQuery != null && searchQuery.isNotEmpty);

    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 440),
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: (isFiltered ? Colors.amber : colors.primary)
                    .withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(
                isFiltered
                    ? Icons.filter_alt_off_outlined
                    : Icons.business_outlined,
                size: 48,
                color: isFiltered ? Colors.amber.shade700 : colors.primary,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              isFiltered ? 'No Suppliers Found' : 'No Suppliers Registered',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodyLarge?.color,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              message ??
                  (isFiltered
                      ? (activeCategory != null && activeCategory != 'All'
                          ? 'No suppliers match category "$activeCategory". Try selecting another category or clearing all filters.'
                          : 'No suppliers match your filter criteria. Try clearing search or filters.')
                      : 'You have not added any suppliers yet.'),
              style: TextStyle(
                color: theme.textTheme.bodyMedium?.color
                    ?.withValues(alpha: 0.6),
                fontSize: 14,
                height: 1.4,
              ),
              textAlign: TextAlign.center,
            ),
            if (isFiltered && onClearFilters != null) ...[
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: onClearFilters,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Clear All Filters'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
