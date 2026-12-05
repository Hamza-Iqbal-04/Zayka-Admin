import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../Widgets/AppErrorDialog.dart';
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
import '../../services/upload/image_upload_service.dart';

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
  Timer? _searchDebounceTimer;

  void _onSearchChanged(String val) {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted) {
        setState(() => _searchQuery = val.trim());
      }
    });
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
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
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isCompactWorkspace = constraints.maxWidth < 1020;
          final double categoryPaneWidth = constraints.maxWidth < 780
              ? 210.0
              : (isCompactWorkspace ? 250.0 : 350.0);
          return Row(
            children: [
              // LEFT PANE: CATEGORIES
              SizedBox(
                width: categoryPaneWidth,
                child: Container(
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF303134) : Colors.white,
                    border: Border(
                        right: BorderSide(
                      color: isDark
                          ? const Color(0xFF3C4043).withValues(alpha: 0.15)
                          : Colors.black.withValues(alpha: 0.06),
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
                                              color: theme.textTheme.bodyLarge
                                                  ?.color,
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
          );
        },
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
              ? const Color(0xFF3C4043).withValues(alpha: 0.15)
              : Colors.black.withValues(alpha: 0.06),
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final compactHeader = constraints.maxWidth < 780;
        final searchField = TextField(
          controller: _searchController,
          decoration: InputDecoration(
            hintText: 'Search items...',
            prefixIcon: Icon(Icons.search, color: theme.hintColor),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(compactHeader ? 12 : 16),
              borderSide: BorderSide.none,
            ),
            filled: true,
            fillColor:
                isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB),
            isDense: compactHeader,
            contentPadding: EdgeInsets.symmetric(
              horizontal: compactHeader ? 12 : 16,
              vertical: compactHeader ? 10 : 14,
            ),
          ),
          onChanged: _onSearchChanged,
        );

        final actionButtons = <Widget>[
          if (showAiTrending)
            ElevatedButton.icon(
              icon: Icon(
                Icons.trending_up,
                size: compactHeader ? 18 : 20,
                color: _showTrending ? Colors.white : primary,
              ),
              label: Text(_showTrending ? 'Hide Trends' : 'AI Trends'),
              onPressed: () => setState(() => _showTrending = !_showTrending),
              style: ElevatedButton.styleFrom(
                backgroundColor: _showTrending
                    ? primary
                    : primary.withValues(
                        alpha: isDark ? 0.16 : 0.08),
                foregroundColor: _showTrending ? Colors.white : primary,
                padding: EdgeInsets.symmetric(
                  horizontal: compactHeader ? 12 : 16,
                  vertical: compactHeader ? 11 : 16,
                ),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: primary.withValues(alpha: 0.24)),
                ),
              ),
            ),
          ElevatedButton.icon(
            icon: Icon(
              Icons.cloud_upload_rounded,
              size: compactHeader ? 18 : 20,
            ),
            label: Text(compactHeader ? 'Bulk Upload' : 'Bulk Upload Studio'),
            onPressed: () => _handleBulkUpload(context),
            style: ElevatedButton.styleFrom(
              backgroundColor: primary.withValues(alpha: isDark ? 0.16 : 0.08),
              foregroundColor: primary,
              padding: EdgeInsets.symmetric(
                horizontal: compactHeader ? 12 : 16,
                vertical: compactHeader ? 11 : 16,
              ),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: primary.withValues(alpha: 0.3)),
              ),
            ),
          ),
          if (_selectedCategoryId != null && !_showTrending)
            ElevatedButton.icon(
              icon: Icon(Icons.add, size: compactHeader ? 18 : 20),
              label: const Text('Add Item'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => DishEditScreenLarge(
                    categoryId: _selectedCategoryId,
                  ),
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.white,
                padding: EdgeInsets.symmetric(
                  horizontal: compactHeader ? 14 : 20,
                  vertical: compactHeader ? 11 : 16,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
        ];

        return Container(
          padding: EdgeInsets.symmetric(
            horizontal: compactHeader ? 14 : 24,
            vertical: compactHeader ? 12 : 16,
          ),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF303134) : Colors.white,
            border: Border(
              bottom: BorderSide(
                color: isDark
                    ? const Color(0xFF3C4043).withValues(alpha: 0.15)
                    : Colors.black.withValues(alpha: 0.06),
              ),
            ),
          ),
          child: compactHeader
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    searchField,
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: actionButtons,
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: searchField),
                    for (final btn in actionButtons) ...[
                      const SizedBox(width: 12),
                      btn,
                    ],
                  ],
                ),
        );
      },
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
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.category_outlined,
                    size: 48, color: Theme.of(context).hintColor),
                const SizedBox(height: 12),
                Text(
                  'No categories found',
                  style: TextStyle(
                      color: Theme.of(context).textTheme.bodyLarge?.color),
                ),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add Category'),
                  onPressed: () => showDialog(
                    context: context,
                    builder: (ctx) => const CategoryDialog(),
                  ),
                ),
              ],
            ),
          );
        }

        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: docs.length,
          itemBuilder: (context, index) {
            final doc = docs[index];
            final data = doc.data();
            final isSelected = doc.id == selectedCategoryId;
            final theme = Theme.of(context);
            final isDark = theme.brightness == Brightness.dark;
            final primary = theme.colorScheme.primary;

            final branchIds = List<String>.from(data['branchIds'] ?? []);
            final branchCountText = branchIds.isEmpty
                ? 'All Branches'
                : '${branchIds.length} Branch${branchIds.length > 1 ? "es" : ""}';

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
                                ? const Color(0xFF3C4043).withValues(alpha: 0.15)
                                : Colors.black.withValues(alpha: 0.06)),
                        width: isSelected ? 2 : 1,
                      ),
                      boxShadow: isSelected
                          ? []
                          : [
                              BoxShadow(
                                color: isDark
                                    ? Colors.black.withValues(alpha: 0.15)
                                    : Colors.black.withValues(alpha: 0.04),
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
                              branchCountText,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: isSelected
                                      ? Colors.white
                                      : theme.textTheme.bodyMedium?.color
                                          ?.withValues(alpha: 0.72)),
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
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        color: isSelected
                            ? Colors.white.withValues(alpha: 0.8)
                            : Colors.red.shade400,
                        tooltip: 'Delete Category',
                        onPressed: () => _deleteCategory(context, doc),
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

  Future<void> _deleteCategory(
      BuildContext context, DocumentSnapshot doc) async {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    final name = data['name'] ?? 'this category';

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Category'),
        content: Text(
            'Are you sure you want to delete "$name"? Items in this category will not be deleted, but may become uncategorized.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red, foregroundColor: Colors.white),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      try {
        await doc.reference.delete();
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text('Category deleted'),
                backgroundColor: Colors.red),
          );
        }
      } catch (e) {
        if (context.mounted) {
          showAppErrorDialog(context, e);
        }
      }
    }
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

        // Client-side filtering for search (supports English & Arabic fields)
        if (searchQuery.isNotEmpty) {
          final q = searchQuery.toLowerCase();
          docs = docs.where((doc) {
            final data = doc.data();
            final name = (data['name'] as String? ?? '').toLowerCase();
            final nameAr = (data['name_ar'] as String? ?? '').toLowerCase();
            final desc = (data['description'] as String? ?? '').toLowerCase();
            final descAr = (data['description_ar'] as String? ?? '').toLowerCase();
            return name.contains(q) ||
                nameAr.contains(q) ||
                desc.contains(q) ||
                descAr.contains(q);
          }).toList();
        }

        // Client-side sorting
        docs.sort((a, b) {
          final dataA = a.data();
          final dataB = b.data();
          final sortA = (dataA['sortOrder'] as num?)?.toInt() ?? 0;
          final sortB = (dataB['sortOrder'] as num?)?.toInt() ?? 0;
          return sortA.compareTo(sortB);
        });

        if (docs.isEmpty) {
          final isSearching = searchQuery.isNotEmpty;
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  isSearching
                      ? Icons.search_off
                      : Icons.restaurant_menu_outlined,
                  size: 64,
                  color: Theme.of(context).hintColor,
                ),
                const SizedBox(height: 16),
                Text(
                  isSearching
                      ? 'No items found matching "$searchQuery"'
                      : 'No items in this category yet',
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                    fontSize: 16,
                  ),
                ),
                if (!isSearching) ...[
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.add),
                    label: const Text('Add First Item'),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => DishEditScreenLarge(
                          categoryId: categoryId,
                        ),
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ],
              ],
            ),
          );
        }

        return LayoutBuilder(
          builder: (context, gridConstraints) {
            final compactGrid = gridConstraints.maxWidth < 780;
            return GridView.builder(
              padding: EdgeInsets.all(compactGrid ? 14 : 24),
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: compactGrid ? 290 : 310,
                mainAxisExtent: compactGrid ? 390 : 440,
                crossAxisSpacing: compactGrid ? 14 : 20,
                mainAxisSpacing: compactGrid ? 14 : 20,
              ),
              itemCount: docs.length,
              itemBuilder: (context, index) {
                final doc = docs[index];
                return PremiumMenuItemCard(
                  item: doc,
                  onEdit: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => DishEditScreenLarge(
                        doc: doc,
                        categoryId: categoryId,
                      ),
                    ),
                  ),
                  onDelete: () => _deleteItem(context, doc),
                );
              },
            );
          },
        );
      },
    );
  }

  Future<void> _deleteItem(BuildContext context, DocumentSnapshot doc) async {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    final itemName = data['name'] ?? 'this item';
    final recipeId = data['recipeId'] as String?;
    final imageStoragePath = data['imageStoragePath'] as String?;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Delete'),
        content: Text(
            'Are you sure you want to delete "$itemName"?\n\nDeleting this dish will also remove its linked recipe and stored image.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red, foregroundColor: Colors.white),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      try {
        final db = FirebaseFirestore.instance;

        // 1. Delete image from Firebase Storage if path exists
        if (imageStoragePath != null && imageStoragePath.trim().isNotEmpty) {
          try {
            await ImageUploadService().deleteImageByPath(imageStoragePath);
          } catch (e) {
            debugPrint('Error deleting item image: $e');
          }
        }

        // 2. Delete linked recipe document if exists
        if (recipeId != null && recipeId.trim().isNotEmpty) {
          try {
            await db.collection('recipes').doc(recipeId).delete();
          } catch (e) {
            debugPrint('Error deleting linked recipe: $e');
          }
        }

        // 3. Batch delete edit_history sub-collection and dish document
        try {
          final historySnap =
              await doc.reference.collection('edit_history').get();
          final batch = db.batch();
          for (var hDoc in historySnap.docs) {
            batch.delete(hDoc.reference);
          }
          batch.delete(doc.reference);
          await batch.commit();
        } catch (e) {
          // Fallback if batch fails
          await doc.reference.delete();
        }

        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text('Item and related records deleted'),
                backgroundColor: Colors.red),
          );
        }
      } catch (e) {
        if (context.mounted) {
          showAppErrorDialog(context, e);
        }
      }
    }
  }
}
