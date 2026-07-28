import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../management/MenuManagementWidgets.dart';
import '../management/PremiumMenuItemCard.dart';
import '../../Widgets/ai/trending_suggestions_panel.dart';
import '../../Widgets/AppCachedImage.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import 'DishEditScreenLarge.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/core/feature_access_matrix.dart';
import '../inventory/bulk_upload_studio.dart';
import '../../services/inventory/bulk_import_service.dart';

class MenuManagementScreenLarge extends StatefulWidget {
  const MenuManagementScreenLarge({super.key});

  @override
  State<MenuManagementScreenLarge> createState() =>
      _MenuManagementScreenLargeState();
}

class _MenuManagementScreenLargeState extends State<MenuManagementScreenLarge> {
  String? _selectedCategoryId;
  String _searchQuery = '';
  bool _showTrending = false;
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final showAiTrending = context.select<AppFeatureService, bool>(
      (features) => FeatureAccessMatrix.requirementForRouteKey('ai_trending')
          .allowsOperational(features),
    );
    if (_showTrending && !showAiTrending) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _showTrending) {
          setState(() => _showTrending = false);
        }
      });
    }
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Row(
        children: [
          // LEFT PANE: CATEGORIES
          SizedBox(
            width: 350, // Fixed width for categories
            child: Container(
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF303134) : Colors.white,
                border: Border(
                    right: BorderSide(
                  color: isDark
                      ? const Color(0xFF3C4043).withOpacity(0.15)
                      : Colors.black.withOpacity(0.06),
                )),
              ),
              child: Column(
                children: [
                  _buildCategoriesHeader(),
                  Expanded(
                    child: _CategoriesList(
                      selectedCategoryId:
                          _showTrending ? null : _selectedCategoryId,
                      onCategorySelected: (id) => setState(() {
                        _selectedCategoryId = id;
                        _showTrending = false;
                      }),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // RIGHT PANE: MENU ITEMS
          Expanded(
            child: Column(
              children: [
                _buildMenuItemsHeader(showAiTrending: showAiTrending),
                Expanded(
                  child: _showTrending && showAiTrending
                      ? const TrendingSuggestionsPanel()
                      : _selectedCategoryId == null
                          ? Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.restaurant_menu,
                                    size: 64,
                                    color: theme.hintColor,
                                  ),
                                  const SizedBox(height: 16),
                                  Text('Select a category to view items',
                                      style: TextStyle(
                                          color:
                                              theme.textTheme.bodyLarge?.color,
                                          fontSize: 18)),
                                ],
                              ),
                            )
                          : _MenuItemsGrid(
                              categoryId: _selectedCategoryId!,
                              searchQuery: _searchQuery,
                            ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoriesHeader() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF303134) : Colors.white,
        border: Border(
            bottom: BorderSide(
          color: isDark
              ? const Color(0xFF3C4043).withOpacity(0.15)
              : Colors.black.withOpacity(0.06),
        )),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Categories',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              IconButton(
                icon: Icon(Icons.add_circle, color: theme.colorScheme.primary),
                onPressed: () => showDialog(
                  context: context,
                  builder: (ctx) => const CategoryDialog(),
                ),
                tooltip: 'Add Category',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMenuItemsHeader({required bool showAiTrending}) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF303134) : Colors.white,
        border: Border(
            bottom: BorderSide(
          color: isDark
              ? const Color(0xFF3C4043).withOpacity(0.15)
              : Colors.black.withOpacity(0.06),
        )),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Search items...',
                prefixIcon: Icon(Icons.search, color: theme.hintColor),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
                filled: true,
                fillColor:
                    isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              onChanged: (val) => setState(() => _searchQuery = val),
            ),
          ),
          if (showAiTrending) ...[
            const SizedBox(width: 16),
            ElevatedButton.icon(
              icon: Icon(Icons.trending_up,
                  color: _showTrending ? Colors.white : primary),
              label: Text(_showTrending ? 'Hide Trends' : 'AI Trends'),
              onPressed: () => setState(() => _showTrending = !_showTrending),
              style: ElevatedButton.styleFrom(
                backgroundColor: _showTrending
                    ? primary
                    : primary.withOpacity(
                        theme.brightness == Brightness.dark ? 0.16 : 0.08),
                foregroundColor: _showTrending ? Colors.white : primary,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: primary.withOpacity(0.24))),
              ),
            ),
          ],
          const SizedBox(width: 12),
          ElevatedButton.icon(
            icon: const Icon(Icons.cloud_upload_rounded),
            label: const Text('Bulk Upload Studio'),
            onPressed: () => _handleBulkUpload(context),
            style: ElevatedButton.styleFrom(
              backgroundColor: primary.withOpacity(isDark ? 0.16 : 0.08),
              foregroundColor: primary,
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: primary.withOpacity(0.3))),
            ),
          ),
          if (_selectedCategoryId != null && !_showTrending) ...[
            const SizedBox(width: 12),
            ElevatedButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Add Item'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const DishEditScreenLarge(),
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ],
      ),
    );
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
}

class _CategoriesList extends StatelessWidget {
  final String? selectedCategoryId;
  final ValueChanged<String> onCategorySelected;

  const _CategoriesList({
    required this.selectedCategoryId,
    required this.onCategorySelected,
  });

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final query = FirebaseFirestore.instance
        .collection('menu_categories')
        .orderBy('sortOrder');

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: query,
        branchIds: filterBranchIds,
        isSuperAdmin: userScope.isSuperAdmin && filterBranchIds.isEmpty,
        operation: 'Large menu categories',
      ),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return LargeScreenErrorState(
            title: 'Categories could not load',
            message:
                'Refresh this screen. If menu categories still do not load, contact an admin.',
            source: 'MenuManagementScreenLarge.categories',
            error: snapshot.error,
            compact: true,
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final docs = snapshot.data!.docs;
        if (docs.isEmpty) {
          return Center(
            child: Text(
              'No categories found',
              style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color),
            ),
          );
        }

        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: docs.length,
          itemBuilder: (context, index) {
            final doc = docs[index];
            final data = doc.data() as Map<String, dynamic>;
            final isSelected = doc.id == selectedCategoryId;
            final theme = Theme.of(context);
            final isDark = theme.brightness == Brightness.dark;
            final primary = theme.colorScheme.primary;

            // Simplified Card for List View
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: InkWell(
                onTap: () => onCategorySelected(doc.id),
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                      color: isSelected
                          ? primary
                          : (isDark ? const Color(0xFF303134) : Colors.white),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isSelected
                            ? primary
                            : (isDark
                                ? const Color(0xFF3C4043).withOpacity(0.15)
                                : Colors.black.withOpacity(0.06)),
                        width: isSelected ? 2 : 1,
                      ),
                      boxShadow: isSelected
                          ? []
                          : [
                              BoxShadow(
                                color: isDark
                                    ? Colors.black.withOpacity(0.15)
                                    : Colors.black.withOpacity(0.04),
                                blurRadius: 12,
                                spreadRadius: -2,
                                offset: const Offset(0, 4),
                              ),
                            ]),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: theme.brightness == Brightness.dark
                              ? theme.colorScheme.surface
                              : Colors.grey[100],
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: AppCachedImage(
                          imageUrl: data['imageUrl']?.toString(),
                          width: 40,
                          height: 40,
                          borderRadius: BorderRadius.circular(8),
                          fallbackIcon: Icons.category,
                          fallbackColor: Colors.grey,
                          fallbackIconSize: 20,
                          backgroundColor: theme.brightness == Brightness.dark
                              ? theme.colorScheme.surface
                              : Colors.grey[100],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              data['name'] ?? 'Unnamed',
                              style: TextStyle(
                                fontWeight: isSelected
                                    ? FontWeight.bold
                                    : FontWeight.w600,
                                color: isSelected
                                    ? Colors.white
                                    : theme.textTheme.bodyLarge?.color,
                                fontSize: 14,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              '${data['branchIds']?.length ?? 0} Branches',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: isSelected
                                      ? Colors.white
                                      : theme.textTheme.bodyMedium?.color
                                          ?.withOpacity(0.72)),
                            )
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.edit, size: 18),
                        color: isSelected ? Colors.white : theme.hintColor,
                        onPressed: () => showDialog(
                          context: context,
                          builder: (ctx) => CategoryDialog(doc: doc),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _MenuItemsGrid extends StatelessWidget {
  final String categoryId;
  final String searchQuery;

  const _MenuItemsGrid({
    required this.categoryId,
    required this.searchQuery,
  });

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    final query = FirebaseFirestore.instance
        .collection('menu_items')
        .where('categoryId', isEqualTo: categoryId);

    // Note: Firestore doesn't support multiple array-contains or complex ordering with inequality easily.
    // The original code sorted by sortOrder locally or in query if possible.
    // If I add orderBy('sortOrder') it might require composite index.
    // I'll stick to client-side sorting for simplicity if data set is small-ish,
    // OR just use default order. The original code used snapshots and then sort in memory.

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: query,
        branchIds: filterBranchIds,
        isSuperAdmin: userScope.isSuperAdmin && filterBranchIds.isEmpty,
        operation: 'Large menu items',
      ),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return LargeScreenErrorState(
            title: 'Menu items could not load',
            message:
                'Refresh this screen. If dishes still do not load, contact an admin.',
            source: 'MenuManagementScreenLarge.menuItems',
            error: snapshot.error,
            compact: true,
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        var docs = snapshot.data!.docs;

        // Client-side filtering for search
        if (searchQuery.isNotEmpty) {
          final q = searchQuery.toLowerCase();
          docs = docs.where((doc) {
            final data = doc.data() as Map<String, dynamic>;
            final name = (data['name'] as String? ?? '').toLowerCase();
            final desc = (data['description'] as String? ?? '').toLowerCase();
            return name.contains(q) || desc.contains(q);
          }).toList();
        }

        // Client-side sorting
        docs.sort((a, b) {
          final dataA = a.data() as Map<String, dynamic>;
          final dataB = b.data() as Map<String, dynamic>;
          final sortA = (dataA['sortOrder'] as num?)?.toInt() ?? 0;
          final sortB = (dataB['sortOrder'] as num?)?.toInt() ?? 0;
          return sortA.compareTo(sortB);
        });

        if (docs.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.search_off,
                    size: 64, color: Theme.of(context).hintColor),
                const SizedBox(height: 16),
                Text(
                  searchQuery.isNotEmpty
                      ? 'No items found matching "$searchQuery"'
                      : 'No items in this category',
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                    fontSize: 16,
                  ),
                ),
              ],
            ),
          );
        }

// ... inside _MenuItemsGrid ...

        return GridView.builder(
          padding: const EdgeInsets.all(24),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent:
                300, // Reduced slightly to fit more columns if space permits
            mainAxisExtent:
                440, // INCREASED to fit all tags and variants without overflow
            crossAxisSpacing: 20,
            mainAxisSpacing: 20,
          ),
          itemCount: docs.length,
          itemBuilder: (context, index) {
            final doc = docs[index];
            return PremiumMenuItemCard(
              item: doc,
              onEdit: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => DishEditScreenLarge(doc: doc),
                ),
              ),
              onDelete: () => _deleteItem(context, doc),
            );
          },
        );
      },
    );
  }

  Future<void> _deleteItem(BuildContext context, DocumentSnapshot doc) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Delete'),
        content: const Text('Are you sure you want to delete this item?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await doc.reference.delete();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Item deleted'), backgroundColor: Colors.red),
        );
      }
    }
  }
}
