// lib/Screens/settings/DataMaintenanceScreen.dart
//
// Admin utility for database health, branch mapping repair, and network-wide
// recipe costing & margin synchronization.

import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../services/ingredients/recipe_service.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../theme/app_theme_tokens.dart';

class DataMaintenanceScreen extends StatefulWidget {
  const DataMaintenanceScreen({super.key});

  @override
  State<DataMaintenanceScreen> createState() => _DataMaintenanceScreenState();
}

class _DataMaintenanceScreenState extends State<DataMaintenanceScreen> {
  bool _isLoading = false;
  String _activeOperation = '';

  int _totalDishes = 0;
  int _orphanedDishes = 0;
  int _totalRecipes = 0;
  int _totalIngredients = 0;
  bool _statsLoaded = false;

  @override
  void initState() {
    super.initState();
    _fetchStats();
  }

  Future<void> _fetchStats() async {
    try {
      final db = FirebaseFirestore.instance;
      final menuSnap = await db.collection('menu_items').get();
      final recipeSnap = await db.collection('recipes').where('isActive', isEqualTo: true).get();
      final ingSnap = await db.collection('ingredients').where('isActive', isEqualTo: true).get();

      int orphaned = 0;
      for (final doc in menuSnap.docs) {
        final data = doc.data();
        final branchIds = data['branchIds'];
        if (branchIds == null || (branchIds is List && branchIds.isEmpty)) {
          orphaned++;
        }
      }

      if (mounted) {
        setState(() {
          _totalDishes = menuSnap.docs.length;
          _orphanedDishes = orphaned;
          _totalRecipes = recipeSnap.docs.length;
          _totalIngredients = ingSnap.docs.length;
          _statsLoaded = true;
        });
      }
    } catch (e) {
      debugPrint('[DataMaintenanceScreen] Error fetching stats: $e');
    }
  }

  Future<void> _repairDishBranchIds() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.store_mall_directory_rounded, color: Color(0xFF10B981)),
            SizedBox(width: 10),
            Text('Repair Dish Branch IDs'),
          ],
        ),
        content: const Text(
          'This utility scans all dishes in your menu. Any dish without branch associations '
          '(empty branchIds: []) will be assigned to all active branches.\n\n'
          'This resolves dishes not appearing on POS terminals or branch-filtered dashboards.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF10B981),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Start Repair'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    setState(() {
      _isLoading = true;
      _activeOperation = 'Repairing dish branch associations...';
    });

    try {
      final db = FirebaseFirestore.instance;
      final branchSnap = await db.collection('Branch').get();
      final allBranchIds = branchSnap.docs.map((d) => d.id).toList();

      if (allBranchIds.isEmpty) {
        throw Exception('No active branches found in database.');
      }

      final menuSnap = await db.collection('menu_items').get();
      final orphanedDocs = <DocumentSnapshot<Map<String, dynamic>>>[];

      for (final doc in menuSnap.docs) {
        final data = doc.data();
        final branchIds = data['branchIds'];
        if (branchIds == null || (branchIds is List && branchIds.isEmpty)) {
          orphanedDocs.add(doc);
        }
      }

      if (orphanedDocs.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('All dishes already have valid branch associations! No repair needed.'),
              backgroundColor: Colors.blue,
            ),
          );
        }
        await _fetchStats();
        return;
      }

      WriteBatch batch = db.batch();
      int opCount = 0;
      int repairedCount = 0;

      for (final doc in orphanedDocs) {
        batch.update(doc.reference, {
          'branchIds': allBranchIds,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        opCount++;
        repairedCount++;

        if (opCount >= 450) {
          await batch.commit();
          batch = db.batch();
          opCount = 0;
        }
      }

      if (opCount > 0) {
        await batch.commit();
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Successfully repaired $repairedCount orphaned dishes across ${allBranchIds.length} branches!'),
            backgroundColor: const Color(0xFF10B981),
          ),
        );
      }
      await _fetchStats();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to repair dishes. Please try again.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _activeOperation = '';
        });
      }
    }
  }

  Future<void> _recalculateAllRecipeCosts() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.calculate_rounded, color: Colors.orange),
            SizedBox(width: 10),
            Text('Recalculate All Recipe Costs'),
          ],
        ),
        content: const Text(
          'This will recalculate the live cost of all active recipes across your network using '
          'the latest ingredient unit prices and yield percentages.\n\n'
          'Linked menu items will automatically receive their updated dishCost and food cost percentages.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Recalculate Costs'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    setState(() {
      _isLoading = true;
      _activeOperation = 'Recalculating recipe costs and updating menu items...';
    });

    try {
      final updatedCount = await RecipeService().recalculateCosts();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Recalculated costs for $updatedCount active recipes and synced linked menu items!'),
            backgroundColor: Colors.green,
          ),
        );
      }
      await _fetchStats();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to recalculate recipe costs. Please try again.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _activeOperation = '';
        });
      }
    }
  }

  Future<void> _repairIngredientBranchSync() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.sync_rounded, color: Colors.blue),
            SizedBox(width: 10),
            Text('Sync Ingredient Branch Stocks'),
          ],
        ),
        content: const Text(
          'This utility ensures every active ingredient has initialized stock entries '
          'for every active branch in the system.\n\n'
          'Use this if new branches were added or if stock levels appear blank on certain branches.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.blue,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sync Branch Stocks'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    setState(() {
      _isLoading = true;
      _activeOperation = 'Syncing ingredient branch stock mappings...';
    });

    try {
      await IngredientService().repairIngredientBranchSync();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Ingredient branch stock mapping synchronized successfully!'),
            backgroundColor: Colors.green,
          ),
        );
      }
      await _fetchStats();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to sync ingredient branch stocks. Please try again.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _activeOperation = '';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colors = context.appColors;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF10B981).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.build_circle_rounded,
                  color: Color(0xFF10B981),
                  size: 28,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Data Maintenance & Integrity Tools',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Automated repair and cascade synchronization utilities for branch scoping, recipe costing, and raw stock deduction.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (_isLoading)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        _activeOperation,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.amber,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),

          const SizedBox(height: 24),

          // Diagnostic KPI Grid
          _buildKpiGrid(isDark, colors),

          const SizedBox(height: 32),

          Text(
            'Maintenance Utilities',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 16),

          // Utility Cards
          _buildUtilityCard(
            isDark: isDark,
            colors: colors,
            icon: Icons.store_mall_directory_rounded,
            iconColor: const Color(0xFF10B981),
            title: 'Repair Missing Dish Branch Associations',
            description:
                'Scans all menu items and identifies dishes created without branch assignments. '
                'Backfills orphaned dishes to all active branches so they immediately appear in branch filters, POS terminals, and online menus.',
            statusText: _orphanedDishes > 0
                ? '$_orphanedDishes dishes need branch repair'
                : 'All dishes properly assigned to branches',
            statusColor: _orphanedDishes > 0 ? Colors.red : Colors.green,
            buttonLabel: 'Repair Branch Associations',
            onTap: _isLoading ? null : _repairDishBranchIds,
          ),

          const SizedBox(height: 16),

          _buildUtilityCard(
            isDark: isDark,
            colors: colors,
            icon: Icons.calculate_rounded,
            iconColor: Colors.orange,
            title: 'Recalculate All Recipe Costs & Margins',
            description:
                'Forces an atomic network-wide recalculation of all active recipes. '
                'Applies the yield percentage formula (Line Cost = [Cost/Unit * Qty] / [Yield% / 100]) and '
                'propagates the resulting dishCost to all linked menu items.',
            statusText: '$_totalRecipes active recipes available for sync',
            statusColor: Colors.blue,
            buttonLabel: 'Recalculate All Costs',
            onTap: _isLoading ? null : _recalculateAllRecipeCosts,
          ),

          const SizedBox(height: 16),

          _buildUtilityCard(
            isDark: isDark,
            colors: colors,
            icon: Icons.sync_rounded,
            iconColor: const Color(0xFF6366F1),
            title: 'Synchronize Ingredient Branch Stock Mapping',
            description:
                'Ensures all active ingredients maintain a synchronized branch stock entry across all active branches. '
                'Eliminates null-pointer stock exceptions when viewing inventory from newly created branches.',
            statusText: '$_totalIngredients active ingredients monitored',
            statusColor: const Color(0xFF6366F1),
            buttonLabel: 'Sync Branch Stocks',
            onTap: _isLoading ? null : _repairIngredientBranchSync,
          ),
        ],
      ),
    );
  }

  Widget _buildKpiGrid(bool isDark, dynamic colors) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = constraints.maxWidth > 980 ? 4 : 2;
        final cards = [
          _buildKpiCard(
            title: 'Total Menu Dishes',
            value: _statsLoaded ? '$_totalDishes' : '...',
            icon: Icons.restaurant_menu_rounded,
            color: const Color(0xFF3B82F6),
            isDark: isDark,
            colors: colors,
          ),
          _buildKpiCard(
            title: 'Orphaned Dishes',
            value: _statsLoaded ? '$_orphanedDishes' : '...',
            icon: Icons.warning_amber_rounded,
            color: _orphanedDishes > 0 ? Colors.red : Colors.green,
            isDark: isDark,
            colors: colors,
            subtitle: _orphanedDishes > 0 ? 'Action required' : 'Healthy',
          ),
          _buildKpiCard(
            title: 'Active Recipes',
            value: _statsLoaded ? '$_totalRecipes' : '...',
            icon: Icons.menu_book_rounded,
            color: Colors.orange,
            isDark: isDark,
            colors: colors,
          ),
          _buildKpiCard(
            title: 'Tracked Ingredients',
            value: _statsLoaded ? '$_totalIngredients' : '...',
            icon: Icons.inventory_2_rounded,
            color: const Color(0xFF10B981),
            isDark: isDark,
            colors: colors,
          ),
        ];
        return GridView.builder(
          itemCount: cards.length,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            crossAxisSpacing: 14,
            mainAxisSpacing: 14,
            mainAxisExtent: 124,
          ),
          itemBuilder: (_, index) => cards[index],
        );
      },
    );
  }

  Widget _buildKpiCard({
    required String title,
    required String value,
    required IconData icon,
    required Color color,
    required bool isDark,
    required dynamic colors,
    String? subtitle,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? colors.surface : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.textSecondary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitle != null)
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUtilityCard({
    required bool isDark,
    required dynamic colors,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String description,
    required String statusText,
    required Color statusColor,
    required String buttonLabel,
    required VoidCallback? onTap,
  }) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: isDark ? colors.surface : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: iconColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: iconColor, size: 24),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  description,
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.textSecondary,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: statusColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      statusText,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 24),
          ElevatedButton.icon(
            onPressed: onTap,
            icon: Icon(icon, size: 16),
            label: Text(buttonLabel),
            style: ElevatedButton.styleFrom(
              backgroundColor: iconColor,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
