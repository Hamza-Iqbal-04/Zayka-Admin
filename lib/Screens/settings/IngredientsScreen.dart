import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Models/IngredientModel.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../main.dart'; // UserScopeService is defined here
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/AppCachedImage.dart';
import '../../Widgets/IngredientFormSheet.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../services/inventory/inventory_branch_query_helper.dart';
import '../../services/inventory/bulk_import_service.dart';
import '../inventory/bulk_upload_studio.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/responsive_helper.dart';
import '../../theme/app_theme_tokens.dart';

class IngredientsScreen extends StatefulWidget {
  const IngredientsScreen({super.key});

  @override
  State<IngredientsScreen> createState() => _IngredientsScreenState();
}

class _IngredientsScreenState extends State<IngredientsScreen> {
  late final IngredientService _ingredientService;
  bool _serviceInitialized = false;
  String _searchQuery = '';
  String _selectedCategory = 'all';
  Stream<List<IngredientModel>>? _ingredientsStream;
  String? _streamKey;

  Stream<List<IngredientModel>> _getIngredientsStream(
    List<String> branchIds,
    bool isSuperAdmin,
  ) {
    final sorted = List<String>.from(branchIds)..sort();
    final key = '${sorted.join('|')}::$isSuperAdmin';
    if (_ingredientsStream == null || _streamKey != key) {
      _streamKey = key;
      _ingredientsStream = _ingredientService.streamAllIngredients(
        branchIds,
        isSuperAdmin: isSuperAdmin,
      );
    }
    return _ingredientsStream!;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _ingredientService =
          Provider.of<IngredientService>(context, listen: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);

    final colors = context.appColors;

    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isLargeScreen = ResponsiveHelper.isLargeWorkspace(context);
          return Column(
            children: [
              if (!isLargeScreen) _buildSearchAndFilter(),
              Expanded(
                child: StreamBuilder<List<IngredientModel>>(
                  stream: _getIngredientsStream(
                    branchIds,
                    userScope.isSuperAdmin,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const QoreAnalyticsSkeleton(
                        showChart: false,
                        tableRows: 7,
                      );
                    }
                    if (snapshot.hasError) {
                      LargeScreenErrorState.logTechnical(
                        'IngredientsScreen.ingredientsStream',
                        snapshot.error,
                      );
                      return _buildError(
                        'Refresh Ingredients. If the list still does not load, contact an admin.',
                      );
                    }
                    final all = snapshot.data ?? [];
                    final filtered = _filter(all);

                    if (isLargeScreen) {
                      return _buildLargeScreenLayout(
                        filtered,
                        all,
                        userScope,
                        branchIds,
                      );
                    }

                    if (filtered.isEmpty) return _buildEmpty();
                    return _buildList(filtered, userScope, branchIds);
                  },
                ),
              ),
            ],
          );
        },
      ),
      floatingActionButton: LayoutBuilder(
        builder: (context, constraints) {
          if (ResponsiveHelper.isLargeWorkspace(context)) {
            return const SizedBox.shrink();
          }
          return FloatingActionButton.extended(
            onPressed: () => _openForm(context, userScope, branchIds),
            backgroundColor: colors.primary,
            foregroundColor: colors.onPrimary,
            icon: const Icon(Icons.add),
            label: const Text('Add Ingredient'),
            elevation: 4,
          );
        },
      ),
    );
  }

  // ─── PC LAYOUT (LARGE SCREEN) ────────────────────────────────────────────────

  Widget _buildLargeScreenLayout(
    List<IngredientModel> filtered,
    List<IngredientModel> all,
    UserScopeService userScope,
    List<String> branchIds,
  ) {
    // Top headers and layout matching the prompt but with app colors
    return Column(
      children: [
        // Header
        _buildTopHeader(context, userScope, branchIds),

        // Dashboard Content
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildSummaryStatsRow(all, branchIds),
                const SizedBox(height: 32),
                _buildFiltersBarPC(),
                const SizedBox(height: 32),
                if (filtered.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 48.0),
                    child: _buildEmpty(),
                  )
                else
                  _buildInventoryTable(filtered, userScope, branchIds),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTopHeader(BuildContext context, UserScopeService userScope,
      List<String> branchIds) {
    final colors = context.appColors;
    final isCompact = MediaQuery.sizeOf(context).width < 1100;
    return Container(
      height: isCompact ? 62 : 72,
      padding: EdgeInsets.symmetric(horizontal: isCompact ? 16 : 32),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          Text(
            'Inventory Management',
            style: TextStyle(
                color: colors.textPrimary,
                fontSize: isCompact ? 17 : 20,
                fontWeight: FontWeight.bold),
          ),
          SizedBox(width: isCompact ? 16 : 48),

          // Search Bar
          Expanded(
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.border),
              ),
              child: TextField(
                style: TextStyle(color: colors.textPrimary, fontSize: 14),
                decoration: InputDecoration(
                  hintText: 'Search by Name, SKU, or Barcode...',
                  hintStyle: TextStyle(color: colors.textMuted),
                  prefixIcon:
                      Icon(Icons.search, color: colors.primary, size: 20),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onChanged: (v) =>
                    setState(() => _searchQuery = v.toLowerCase()),
              ),
            ),
          ),

          const SizedBox(width: 32),

          // Actions
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: () async {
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
                            'Bulk import complete: ${result.ingredientsCreated + result.ingredientsUpdated} ingredients updated!'),
                        backgroundColor: Colors.green,
                      ),
                    );
                  }
                },
                icon: Icon(Icons.cloud_upload_outlined,
                    size: 18, color: colors.primary),
                label: Text('Bulk Upload',
                    style: TextStyle(
                        color: colors.primary, fontWeight: FontWeight.bold)),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: colors.primary.withValues(alpha: 0.5)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(width: 12),
              ElevatedButton.icon(
                onPressed: () => _openForm(context, userScope, branchIds),
                icon: Icon(Icons.add, size: 18, color: colors.onPrimary),
                label: Text('Add New Ingredient',
                    style: TextStyle(
                        color: colors.onPrimary, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  elevation: 2,
                ),
              ),
            ],
          )
        ],
      ),
    );
  }

  Widget _buildSummaryStatsRow(
      List<IngredientModel> all, List<String> branchIds) {
    final colors = context.appColors;
    final scopedBranchIds =
        InventoryBranchQueryHelper.normalizeBranchIds(branchIds);
    final totalValue = all.fold<double>(
      0,
      (sum, i) =>
          sum + (i.costPerUnit * i.getStockForBranches(scopedBranchIds)),
    );
    final lowStockCount =
        all.where((i) => i.isLowStockInAnyBranch(scopedBranchIds)).length;
    final outOfStockCount =
        all.where((i) => i.isOutOfStockInAnyBranch(scopedBranchIds)).length;

    return Row(
      children: [
        _buildStatCard(
          title: 'Total Ingredients',
          value: all.length.toString(),
          icon: Icons.inventory_2_outlined,
          iconColor: colors.primary,
          bgColor: colors.primary.withValues(alpha: 0.1),
        ),
        const SizedBox(width: 16),
        _buildStatCard(
          title: 'Low Stock Items',
          value: lowStockCount.toString(),
          icon: Icons.warning_amber_rounded,
          iconColor: Colors.orange.shade700,
          bgColor: Colors.orange.shade50,
        ),
        const SizedBox(width: 16),
        _buildStatCard(
          title: 'Out of Stock',
          value: outOfStockCount.toString().padLeft(2, '0'),
          icon: Icons.block,
          iconColor: Colors.red.shade600,
          bgColor: Colors.red.shade50,
        ),
        const SizedBox(width: 16),
        _buildStatCard(
          title: 'Inventory Value',
          value: CurrencyFormatter.format(totalValue),
          icon: Icons.payments_outlined,
          iconColor: Colors.teal.shade600,
          bgColor: Colors.teal.shade50,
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
  }) {
    final colors = context.appColors;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
            color: colors.surface,
            border: Border.all(color: colors.border),
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: colors.shadow.withValues(alpha: 0.4),
                blurRadius: 10,
                offset: const Offset(0, 4),
              )
            ]),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(title,
                    style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: iconColor, size: 22),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(value,
                style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 32,
                    fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  Widget _buildFiltersBarPC() {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.border),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Text('FILTERS:',
              style: TextStyle(
                  color: colors.textMuted,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.0)),
          const SizedBox(width: 16),
          _buildFilterDropdown(
            label: 'Category',
            value: _selectedCategory,
            items: ['all', ...IngredientModel.categories],
            labelFn: (v) => v == 'all'
                ? 'All Categories'
                : IngredientModel.categoryLabel(v),
            onChanged: (v) => setState(() => _selectedCategory = v ?? 'all'),
          ),

          const Spacer(),

          // View Toggles (Visual only for now matching UI)
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.primary.withValues(alpha: 0.2)),
            ),
            child: Icon(Icons.view_list, color: colors.primary, size: 20),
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
    final colors = context.appColors;
    final safeItems = SafeDropdown.uniqueItems<String>(
      items.map((String item) {
        return DropdownMenuItem<String>(
          value: item,
          child: Text(labelFn(item)),
        );
      }),
    );
    final safeValue = SafeDropdown.value<String>(value, safeItems) ??
        SafeDropdown.fallbackValue(safeItems);
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        border: Border.all(color: colors.border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$label: ',
              style: TextStyle(color: colors.textMuted, fontSize: 13)),
          DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: safeValue,
              icon: Icon(Icons.expand_more, color: colors.textMuted, size: 18),
              style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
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
    UserScopeService userScope,
    List<String> branchIds,
  ) {
    final colors = context.appColors;
    return Container(
      decoration: BoxDecoration(
          color: colors.surface,
          border: Border.all(color: colors.border),
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: colors.shadow.withValues(alpha: 0.05),
              blurRadius: 10,
              offset: const Offset(0, 4),
            )
          ]),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Table constraints for horizontal scrolling
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: 1200, // min-w-[1200px]
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Table Header
                  Container(
                    color: Colors.grey.shade50,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 16),
                    child: Row(
                      children: [
                        _buildTableHeaderCell('Ingredient / SKU', 300),
                        _buildTableHeaderCell('Category', 110),
                        _buildTableHeaderCell('Current Stock', 200),
                        _buildTableHeaderCell('Unit Cost', 110),
                        _buildTableHeaderCell('Allergens', 110),
                        _buildTableHeaderCell('Expiry / Status', 150),
                        _buildTableHeaderCell('Actions', 150,
                            alignment: Alignment.centerRight),
                      ],
                    ),
                  ),

                  // Table Rows
                  ...ingredients.map((i) => _buildTableRowPC(
                      context: context,
                      ingredient: i,
                      userScope: userScope,
                      branchIds: branchIds)),
                ],
              ),
            ),
          ),

          // Pagination Footer placeholder
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Colors.grey.shade100)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                RichText(
                  text: TextSpan(
                      style: TextStyle(
                          color: Colors.grey.shade600,
                          fontSize: 13,
                          fontWeight: FontWeight.w500),
                      children: [
                        const TextSpan(text: 'Showing total '),
                        TextSpan(
                            text: '${ingredients.length}',
                            style: const TextStyle(
                                color: Colors.black87,
                                fontWeight: FontWeight.bold)),
                        const TextSpan(text: ' entries'),
                      ]),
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
              color: Colors.grey.shade500,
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
    required UserScopeService userScope,
    required List<String> branchIds,
  }) {
    final i = ingredient;

    // Icon and colors based on category
    final catIcon = _getCategoryIcon(i.category);
    final catColor = _getCategoryColor(i.category);
    final scopedBranchIds =
        InventoryBranchQueryHelper.normalizeBranchIds(branchIds);
    final stock = i.getStockForBranches(scopedBranchIds);
    final minThreshold = i.getMinThresholdForBranches(scopedBranchIds);

    // Stock indicators
    final stockPercent =
        minThreshold > 0 ? (stock / (minThreshold * 2)).clamp(0.0, 1.0) : 1.0;

    Color stockColor = Colors.green;
    if (i.isOutOfStockInAnyBranch(scopedBranchIds)) {
      stockColor = Colors.red;
    } else if (i.isLowStockInAnyBranch(scopedBranchIds)) {
      stockColor = Colors.orange;
    }

    // Expiry indicators
    IconData expiryIcon = Icons.event_available;
    Color expiryColor = Colors.grey.shade600;
    String expiryText = '-';
    String statusStr = 'Good';

    if (i.isPerishable) {
      final currentExpiryDate = i.getEarliestExpiryDateForBranches(branchIds);

      if (i.isExpiredForBranches(branchIds)) {
        expiryIcon = Icons.error_outline;
        expiryColor = Colors.red;
        expiryText = 'Expired';
        statusStr = 'Discard';
      } else if (i.isExpiringSoonForBranches(branchIds)) {
        expiryIcon = Icons.alarm;
        expiryColor = Colors.orange.shade700;
        expiryText = 'Expiring Soon';
        statusStr = 'Urgent';
      } else if (currentExpiryDate != null) {
        expiryColor = Colors.green.shade600;
        expiryText =
            '${currentExpiryDate.day}/${currentExpiryDate.month}/${currentExpiryDate.year}';
        statusStr = 'Fresh';
      } else if (i.shelfLifeDays != null) {
        expiryIcon = Icons.timer_outlined;
        expiryText = '${i.shelfLifeDays} days';
      }
    }

    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.grey.shade100)),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: MediaQuery.sizeOf(context).width < 1100 ? 14 : 24,
        vertical: MediaQuery.sizeOf(context).width < 1100 ? 12 : 16,
      ),
      child: Row(
        children: [
          // 1. Ingredient / SKU
          SizedBox(
            width: MediaQuery.sizeOf(context).width < 1100 ? 220 : 300,
            child: Row(
              children: [
                _buildAvatarPC(i, catColor, catIcon),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        i.name,
                        style: const TextStyle(
                            color: Colors.black87,
                            fontSize: 15,
                            fontWeight: FontWeight.bold),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (i.nameAr != null && i.nameAr!.trim().isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          i.nameAr!.trim(),
                          style: TextStyle(
                              color: Colors.grey.shade600,
                              fontSize: 13,
                              fontFamily: 'NotoSansArabic'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textDirection: TextDirection.rtl,
                        ),
                      ],
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          if (i.sku != null && i.sku!.isNotEmpty) ...[
                            Text('SKU: ${i.sku}',
                                style: TextStyle(
                                    color: Colors.grey.shade500, fontSize: 12)),
                            Container(
                              width: 4,
                              height: 4,
                              margin: const EdgeInsets.symmetric(horizontal: 8),
                              decoration: BoxDecoration(
                                  color: Colors.grey.shade300,
                                  shape: BoxShape.circle),
                            ),
                          ],
                          if (i.barcode != null && i.barcode!.isNotEmpty)
                            Text('BC: ${i.barcode}',
                                style: TextStyle(
                                    color: Colors.grey.shade500, fontSize: 12)),
                        ],
                      )
                    ],
                  ),
                )
              ],
            ),
          ),

          // 2. Category
          SizedBox(
            width: 110,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: catColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: catColor.withOpacity(0.2)),
                ),
                child: Text(
                  IngredientModel.categoryLabel(i.category).toUpperCase(),
                  style: TextStyle(
                      color: catColor,
                      fontSize: 11,
                      fontWeight: FontWeight.bold),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),

          // 3. Current Stock
          SizedBox(
            width: 200,
            child: Padding(
              padding: const EdgeInsets.only(right: 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                          '${stock.toStringAsFixed(stock.truncateToDouble() == stock ? 0 : 2)} ${i.unit}',
                          style: TextStyle(
                              color: Colors.black87,
                              fontSize: 14,
                              fontWeight: FontWeight.bold)),
                      Text(
                          'Min: ${minThreshold.toStringAsFixed(minThreshold.truncateToDouble() == minThreshold ? 0 : 2)}${i.unit}',
                          style: TextStyle(
                              color: Colors.grey.shade500, fontSize: 11)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Container(
                    height: 6,
                    decoration: BoxDecoration(
                        color: Colors.grey.shade200,
                        borderRadius: BorderRadius.circular(3)),
                    child: Row(
                      children: [
                        Expanded(
                          flex: (stockPercent * 100).toInt(),
                          child: Container(
                            decoration: BoxDecoration(
                                color: stockColor,
                                borderRadius: BorderRadius.circular(3)),
                          ),
                        ),
                        Expanded(
                          flex:
                              ((1 - stockPercent) * 100).toInt().clamp(0, 100),
                          child: Container(),
                        )
                      ],
                    ),
                  )
                ],
              ),
            ),
          ),

          // 4. Unit Cost
          SizedBox(
            width: 110,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(CurrencyFormatter.format(i.costPerUnit),
                    style: const TextStyle(
                        color: Colors.black87,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text('Per ${i.unit}',
                    style:
                        TextStyle(color: Colors.grey.shade500, fontSize: 11)),
              ],
            ),
          ),

          // 5. Allergens
          SizedBox(
            width: 110,
            child: i.allergenTags.isEmpty
                ? Container(
                    width: 24,
                    height: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Colors.grey.shade100,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.grey.shade200),
                    ),
                    child: Text('-',
                        style: TextStyle(
                            color: Colors.grey.shade400,
                            fontSize: 12,
                            fontWeight: FontWeight.bold)),
                  )
                : Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: i.allergenTags
                        .take(2)
                        .map((allergen) => Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.orange.shade50,
                                borderRadius: BorderRadius.circular(4),
                                border:
                                    Border.all(color: Colors.orange.shade200),
                              ),
                              child: Text(
                                  IngredientModel.allergenLabel(allergen)
                                      .toUpperCase(),
                                  style: TextStyle(
                                      color: Colors.orange.shade800,
                                      fontSize: 9,
                                      fontWeight: FontWeight.bold)),
                            ))
                        .toList(),
                  ),
          ),

          // 6. Expiry / Status
          SizedBox(
            width: 150,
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
                            fontSize: 13,
                            fontWeight: expiryColor != Colors.grey.shade600
                                ? FontWeight.bold
                                : FontWeight.w500)),
                  ],
                ),
                const SizedBox(height: 4),
                Text(statusStr.toUpperCase(),
                    style: TextStyle(
                        color: i.isActive ? Colors.grey.shade500 : Colors.red,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.5)),
              ],
            ),
          ),

          // 7. Actions
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  IconButton(
                    icon: Icon(Icons.edit_square,
                        size: 20, color: context.appColors.primary),
                    onPressed: () =>
                        _openForm(context, userScope, branchIds, existing: i),
                    tooltip: 'Edit',
                    splashRadius: 24,
                  ),
                  IconButton(
                    icon: Icon(Icons.delete_outline,
                        size: 20, color: Colors.red.shade300),
                    onPressed: () => _confirmDelete(context, i),
                    tooltip: 'Delete',
                    hoverColor: Colors.red.shade50,
                    splashRadius: 24,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAvatarPC(IngredientModel i, Color catColor, IconData catIcon) {
    return AppCachedImage(
      imageUrl: i.imageUrl,
      width: 48,
      height: 48,
      borderRadius: BorderRadius.circular(10),
      fallbackIcon: catIcon,
      fallbackColor: catColor,
      backgroundColor: catColor.withOpacity(0.08),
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
        return context.appColors.primary;
    }
  }

  // ─── END PC LAYOUT ───────────────────────────────────────────────────────────

  // ─── FILTER BAR ────────────────────────────────────────────────────────────

  Widget _buildSearchAndFilter() {
    final colors = context.appColors;
    return Container(
      color: colors.surface,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        children: [
          // Search
          TextField(
            decoration: InputDecoration(
              hintText: 'Search ingredients…',
              hintStyle: TextStyle(color: colors.textMuted),
              prefixIcon: Icon(Icons.search_rounded, color: colors.primary),
              filled: true,
              fillColor: colors.surfaceSubtle,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onChanged: (v) => setState(() => _searchQuery = v.toLowerCase()),
          ),
          const SizedBox(height: 10),
          // Category chips
          SizedBox(
            height: 38,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                _categoryChip('all', 'All'),
                ...IngredientModel.categories.map(
                  (c) => _categoryChip(c, IngredientModel.categoryLabel(c)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _categoryChip(String value, String label) {
    final selected = _selectedCategory == value;
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        onSelected: (_) => setState(() => _selectedCategory = value),
        showCheckmark: false,
        color: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return colors.primary;
          return colors.surfaceSubtle;
        }),
        labelStyle: TextStyle(
          color: selected ? colors.onPrimary : colors.textSecondary,
          fontWeight: selected ? FontWeight.bold : FontWeight.w500,
        ),
        side: BorderSide(
          color: selected ? colors.primary : colors.border,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
      ),
    );
  }

  // ─── LIST ──────────────────────────────────────────────────────────────────

  List<IngredientModel> _filter(List<IngredientModel> all) {
    return all.where((i) {
      final matchSearch = _searchQuery.isEmpty ||
          i.name.toLowerCase().contains(_searchQuery) ||
          (i.nameAr != null && i.nameAr!.toLowerCase().contains(_searchQuery));
      final matchCat =
          _selectedCategory == 'all' || i.category == _selectedCategory;
      return matchSearch && matchCat;
    }).toList();
  }

  Widget _buildList(
    List<IngredientModel> items,
    UserScopeService userScope,
    List<String> branchIds,
  ) {
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (ctx, i) => _IngredientCard(
        ingredient: items[i],
        onEdit: () => _openForm(ctx, userScope, branchIds, existing: items[i]),
        onDelete: () => _confirmDelete(ctx, items[i]),
        branchIds: branchIds,
      ),
    );
  }

  // ─── FORM OPENER ───────────────────────────────────────────────────────────

  void _openForm(
    BuildContext context,
    UserScopeService userScope,
    List<String> branchIds, {
    IngredientModel? existing,
  }) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => IngredientFormSheet(
        existing: existing,
        branchIds: branchIds,
        service: _ingredientService,
      ),
    );
  }

  // ─── DELETE ────────────────────────────────────────────────────────────────

  Future<void> _confirmDelete(
      BuildContext ctx, IngredientModel ingredient) async {
    final colors = ctx.appColors;
    final confirm = await showDialog<bool>(
      context: ctx,
      builder: (_) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.border),
        ),
        title: Text('Delete Ingredient?',
            style: TextStyle(
                color: colors.textPrimary, fontWeight: FontWeight.bold)),
        content: Text(
          '"${ingredient.name}" will be deactivated and hidden from all screens.',
          style: TextStyle(color: colors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: colors.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true && ctx.mounted) {
      try {
        await _ingredientService.deleteIngredient(
          ingredient.id,
          ingredient.supplierIds,
        );
        if (ctx.mounted) {
          ScaffoldMessenger.of(ctx).showSnackBar(
            SnackBar(
              content: Text('"${ingredient.name}" deleted.'),
              backgroundColor: Colors.green,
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

  // ─── EMPTY / ERROR ─────────────────────────────────────────────────────────

  Widget _buildEmpty() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.blender_outlined, size: 72, color: Colors.grey[300]),
          const SizedBox(height: 16),
          Text(
            _searchQuery.isNotEmpty
                ? 'No ingredients found'
                : 'No ingredients yet',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: Colors.grey[600],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _searchQuery.isNotEmpty
                ? 'Try a different search or category.'
                : 'Tap + to add your first ingredient.',
            style: TextStyle(color: Colors.grey[500], fontSize: 14),
          ),
        ],
      ),
    );
  }

  Widget _buildError(String msg) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 48, color: Colors.red),
            const SizedBox(height: 12),
            const Text('Failed to load ingredients',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(msg,
                style: const TextStyle(color: Colors.red, fontSize: 13),
                textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// INGREDIENT CARD
// ─────────────────────────────────────────────────────────────────────────────

class _IngredientCard extends StatelessWidget {
  final IngredientModel ingredient;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final List<String> branchIds;

  const _IngredientCard({
    required this.ingredient,
    required this.onEdit,
    required this.onDelete,
    required this.branchIds,
  });

  @override
  Widget build(BuildContext context) {
    final i = ingredient;
    final colors = context.appColors;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: colors.primary.withValues(alpha: 0.06),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onEdit,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                // Avatar / image
                _buildAvatar(context, i),
                const SizedBox(width: 14),
                // Info
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              i.name,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                color: colors.textPrimary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          _stockBadge(i, branchIds),
                        ],
                      ),
                      if (i.nameAr != null && i.nameAr!.trim().isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          i.nameAr!.trim(),
                          style: TextStyle(
                            fontSize: 13,
                            color: colors.textSecondary,
                            fontFamily: 'NotoSansArabic',
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textDirection: TextDirection.rtl,
                        ),
                      ],
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          _chip(
                            IngredientModel.categoryLabel(i.category),
                            colors.primary.withValues(alpha: 0.1),
                            colors.primary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'QAR ${i.costPerUnit.toStringAsFixed(2)} / ${i.unit}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[600],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      // Stock row
                      Row(
                        children: [
                          Icon(Icons.inventory_2_outlined,
                              size: 13, color: Colors.grey[500]),
                          const SizedBox(width: 4),
                          Text(
                            'Stock: ${i.getStockForBranches(InventoryBranchQueryHelper.normalizeBranchIds(branchIds)).toStringAsFixed(3).replaceAll(RegExp(r'\.0$'), '')} ${i.unit}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[600],
                            ),
                          ),
                          if (i.isExpiringSoonForBranches(branchIds) ||
                              i.isExpiredForBranches(branchIds)) ...[
                            const SizedBox(width: 8),
                            _expiryBadge(i, branchIds),
                          ],
                        ],
                      ),
                      // Allergen row
                      if (i.allergenTags.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 4,
                          runSpacing: 2,
                          children: i.allergenTags
                              .map((a) => _chip(
                                    IngredientModel.allergenLabel(a),
                                    Colors.orange.shade50,
                                    Colors.orange.shade800,
                                  ))
                              .toList(),
                        ),
                      ],
                    ],
                  ),
                ),
                // Actions
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(Icons.edit_outlined,
                          size: 20, color: colors.primary),
                      onPressed: onEdit,
                      tooltip: 'Edit',
                      visualDensity: VisualDensity.compact,
                    ),
                    IconButton(
                      icon: Icon(Icons.delete_outline,
                          size: 20, color: Colors.red.shade400),
                      onPressed: onDelete,
                      tooltip: 'Delete',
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

  Widget _buildAvatar(BuildContext context, IngredientModel i) {
    final colors = context.appColors;
    return AppCachedImage(
      imageUrl: i.imageUrl,
      width: 56,
      height: 56,
      borderRadius: BorderRadius.circular(12),
      fallbackIcon: Icons.blender_outlined,
      fallbackColor: colors.primary,
      backgroundColor: colors.primary.withValues(alpha: 0.08),
      fallbackIconSize: 28,
    );
  }

  Widget _stockBadge(IngredientModel i, List<String> branchIds) {
    final scopedBranchIds =
        InventoryBranchQueryHelper.normalizeBranchIds(branchIds);
    Color color;
    String label;
    if (i.isOutOfStockInAnyBranch(scopedBranchIds)) {
      color = Colors.red;
      label = 'Out';
    } else if (i.isLowStockInAnyBranch(scopedBranchIds)) {
      color = Colors.orange;
      label = 'Low';
    } else {
      color = Colors.green;
      label = 'OK';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Text(label,
              style: TextStyle(
                  color: color, fontSize: 11, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Widget _expiryBadge(IngredientModel i, List<String> branchIds) {
    final color =
        i.isExpiredForBranches(branchIds) ? Colors.red : Colors.amber.shade700;
    final label = i.isExpiredForBranches(branchIds) ? 'Expired' : 'Expiring';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(label,
          style: TextStyle(
              color: color, fontSize: 10, fontWeight: FontWeight.bold)),
    );
  }

  Widget _chip(String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration:
          BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Text(label,
          style:
              TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w600)),
    );
  }
}
