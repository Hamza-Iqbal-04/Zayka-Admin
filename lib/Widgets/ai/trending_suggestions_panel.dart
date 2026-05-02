import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/ai/ai_insights_service.dart';
import '../../Models/ai_models.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart'; // UserScopeService

class TrendingSuggestionsPanel extends StatefulWidget {
  const TrendingSuggestionsPanel({super.key});

  @override
  State<TrendingSuggestionsPanel> createState() =>
      _TrendingSuggestionsPanelState();
}

class _TrendingSuggestionsPanelState extends State<TrendingSuggestionsPanel> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fetchTrending();
    });
  }

  void _fetchTrending() {
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    Provider.of<AIInsightsService>(context, listen: false)
        .getTrendingFoodSuggestions(branchIds);
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AIInsightsService>(
      builder: (context, aiService, child) {
        if (aiService.isTrendingLoading) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _LoadingAnimation(),
                const SizedBox(height: 24),
                Text(
                  'Identifying Food Trends...',
                  style: GoogleFonts.outfit(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).brightness == Brightness.dark ? Colors.deepPurple.shade200 : Colors.deepPurple.shade900,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Analysing Qatar regional data & inventory fit',
                  style: GoogleFonts.outfit(
                    fontSize: 14,
                    color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.6),
                  ),
                ),
              ],
            ),
          );
        }

        final trends = aiService.trendingSuggestions;
        final error = aiService.trendingError;

        if (error != null && trends.isEmpty) {
          return _ErrorState(
            message: _messageForError(error),
            onRetry: _fetchTrending,
          );
        }

        if (trends.isEmpty) {
          return _EmptyState(onRefresh: _fetchTrending);
        }

        return Column(
          children: [
            if (aiService.trendingCacheExpiry != null)
              _CacheBanner(expiry: aiService.trendingCacheExpiry!),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: trends.asMap().entries.map((entry) {
                      final index = entry.key;
                      final suggestion = entry.value;
                      return Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(
                              right: index == trends.length - 1 ? 0 : 20,
                              bottom: 12),
                          child: _TrendingCard(
                            suggestion: suggestion,
                            index: index,
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  String _messageForError(String error) {
    if (error.contains('busy')) return 'Service is currently busy. Please try again.';
    return error;
  }
}

class _CacheBanner extends StatelessWidget {
  final DateTime expiry;
  const _CacheBanner({required this.expiry});

  @override
  Widget build(BuildContext context) {
    // Calculate days remaining roughly or just fixed message
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(20, 12, 20, 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark 
            ? const Color(0xFF8AB4F8).withOpacity(0.1) 
            : Colors.deepPurple.shade50.withOpacity(0.5),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Theme.of(context).brightness == Brightness.dark 
            ? const Color(0xFF8AB4F8).withOpacity(0.2) 
            : Colors.deepPurple.shade100),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, 
               size: 18, color: Theme.of(context).brightness == Brightness.dark ? Colors.deepPurple.shade300 : Colors.deepPurple.shade700),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Trending suggestions are updated every 2 weeks. Come back later for new ideas!',
              style: GoogleFonts.outfit(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: Theme.of(context).brightness == Brightness.dark ? Colors.deepPurple.shade100 : Colors.deepPurple.shade900,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// Premium States
// =============================================================================

class _LoadingAnimation extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: 80,
      height: 80,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withOpacity(0.05) : Colors.deepPurple.shade50,
        shape: BoxShape.circle,
      ),
      child: CircularProgressIndicator(
        strokeWidth: 3,
        valueColor: AlwaysStoppedAnimation(isDark ? Colors.deepPurple.shade300 : Colors.deepPurple),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _ErrorState({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.all(32),
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.02) : Colors.white,
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.05),
              blurRadius: 20,
              offset: const Offset(0, 10),
            )
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded,
                size: 64, color: Colors.red.shade300),
            const SizedBox(height: 20),
            Text(
              'Something went wrong',
              style: GoogleFonts.outfit(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).textTheme.bodyLarge?.color,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: GoogleFonts.outfit(
                fontSize: 14,
                color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.6),
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: onRetry,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF8AB4F8),
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 32, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 0,
              ),
              child: const Text('Try Again'),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final VoidCallback onRefresh;
  const _EmptyState({required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.auto_awesome_rounded, size: 64, color: isDark ? const Color(0xFF8AB4F8).withOpacity(0.2) : Colors.deepPurple.shade100),
          const SizedBox(height: 20),
          Text(
            'No Trends Found',
            style: GoogleFonts.outfit(
                fontSize: 20, fontWeight: FontWeight.bold, color: Theme.of(context).textTheme.bodyLarge?.color),
          ),
          const SizedBox(height: 8),
          Text(
            'Check back later for fresh trending ideas.',
            style: GoogleFonts.outfit(fontSize: 14, color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.5)),
          ),
          const SizedBox(height: 24),
          TextButton.icon(
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Refresh'),
            style: TextButton.styleFrom(foregroundColor: const Color(0xFF8AB4F8)),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// Premium Trending Card
// =============================================================================

class _TrendingCard extends StatelessWidget {
  final TrendingSuggestion suggestion;
  final int index;

  const _TrendingCard({required this.suggestion, required this.index});

  @override
  Widget build(BuildContext context) {
    final s = suggestion;
    final available = s.availableIngredients.length;
    final total = s.recipeIngredients.length;
    final missing = s.missingIngredients.length;

    // Availability ramp
    final Color fitColor = available == total
        ? const Color(0xFF10B981) // Emerald
        : available == 0
            ? const Color(0xFFEF4444) // Red
            : const Color(0xFFF59E0B); // Amber

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF3C4043) : Colors.white;
    final glassBorder = isDark ? const Color(0xFF3C4043).withOpacity(0.15) : Colors.black.withOpacity(0.06);
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: isDark ? Colors.black.withOpacity(0.25) : Colors.black.withOpacity(0.06),
            blurRadius: 32,
            spreadRadius: -4,
            offset: const Offset(0, 12),
          ),
        ],
        border: Border.all(color: glassBorder),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Top Accent Bar
            Container(
              height: 6,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Theme.of(context).primaryColor,
                    Theme.of(context).primaryColor.withOpacity(0.5),
                  ],
                ),
              ),
            ),

            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // --- Header ---
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF8AB4F8).withOpacity(0.1) : Colors.deepPurple.shade50,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(Icons.trending_up_rounded,
                            color: Theme.of(context).brightness == Brightness.dark ? Colors.deepPurple.shade300 : Colors.deepPurple.shade700, size: 24),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.name,
                              style: GoogleFonts.outfit(
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).textTheme.bodyLarge?.color,
                                letterSpacing: -0.3,
                              ),
                            ),
                            Text(
                              s.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.outfit(
                                fontSize: 13,
                                color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.6),
                                fontWeight: FontWeight.normal,
                              ),
                            ),
                          ],
                        ),
                      ),
                      _HalalBadge(confirmed: s.isHalalConfirmed),
                    ],
                  ),

                  const SizedBox(height: 20),

                  // --- Insights ---
                  Column(
                    children: [
                      _ModernInfoTile(
                        icon: Icons.auto_graph_rounded,
                        label: 'Trend Insight',
                        value: s.whyTrending,
                        color: Colors.blue.shade600,
                      ),
                      const SizedBox(height: 12),
                      _ModernInfoTile(
                        icon: Icons.campaign_rounded,
                        label: 'Campaign Strategy',
                        value: s.marketingAngle,
                        color: Colors.orange.shade600,
                      ),
                    ],
                  ),

                  const SizedBox(height: 20),

                  // --- Inventory Fit ---
                  _InventoryFitBar(
                    available: available,
                    total: total,
                    color: fitColor,
                    missing: missing,
                    hasSubstitutes: s.substituteIngredients.isNotEmpty,
                  ),

                  const SizedBox(height: 20),

                  // --- Footer / Actions ---
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _DifficultyChip(difficulty: s.difficulty),
                      ElevatedButton(
                        onPressed: () => _showRecipeDialog(context, s),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Theme.of(context).brightness == Brightness.dark 
                              ? const Color(0xFF8AB4F8).withOpacity(0.1) 
                              : Colors.deepPurple.shade50,
                          foregroundColor: Theme.of(context).brightness == Brightness.dark 
                              ? Colors.deepPurple.shade200 
                              : Colors.deepPurple.shade700,
                          elevation: 0,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Text('Analyse Recipe'),
                            const SizedBox(width: 8),
                            Icon(Icons.arrow_forward_rounded, size: 16),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showRecipeDialog(BuildContext context, TrendingSuggestion s) {
    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: '',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (ctx, anim1, anim2) => _RecipeDialog(suggestion: s),
      transitionBuilder: (ctx, anim1, anim2, child) {
        return FadeTransition(
          opacity: anim1,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.9, end: 1.0).animate(
              CurvedAnimation(parent: anim1, curve: Curves.easeOutBack),
            ),
            child: child,
          ),
        );
      },
    );
  }
}

// =============================================================================
// Modern Supporting Widgets
// =============================================================================

class _ModernInfoTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _ModernInfoTile({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.04),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withOpacity(0.1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 4),
              Text(
                label,
                style: GoogleFonts.outfit(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: color,
                  letterSpacing: 0.2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.outfit(
              fontSize: 13,
              height: 1.3,
              fontWeight: FontWeight.w500,
              color: Theme.of(context).textTheme.bodyMedium?.color,
            ),
          ),
        ],
      ),
    );
  }
}

class _InventoryFitBar extends StatelessWidget {
  final int available;
  final int total;
  final Color color;
  final int missing;
  final bool hasSubstitutes;

  const _InventoryFitBar({
    required this.available,
    required this.total,
    required this.color,
    required this.missing,
    required this.hasSubstitutes,
  });

  @override
  Widget build(BuildContext context) {
    double progress = total > 0 ? available / total : 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Inventory Readiness',
              style: GoogleFonts.outfit(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).textTheme.bodyLarge?.color,
              ),
            ),
            Text(
              '$available / $total items',
              style: GoogleFonts.outfit(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Stack(
          children: [
            Container(
              height: 8,
              width: double.infinity,
              decoration: BoxDecoration(
                color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.05) : Colors.grey.shade100,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            FractionallySizedBox(
              widthFactor: progress,
              child: Container(
                height: 8,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(4),
                  boxShadow: [
                    BoxShadow(
                      color: color.withOpacity(0.3),
                      blurRadius: 4,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            if (missing > 0) ...[
              _TinyFitBadge(
                icon: Icons.warning_amber_rounded,
                text: '$missing missing',
                color: Colors.red.shade600,
              ),
              const SizedBox(width: 8),
            ],
            if (hasSubstitutes)
              _TinyFitBadge(
                icon: Icons.sync_rounded,
                text: 'Substitutes found',
                color: Colors.orange.shade700,
              ),
            if (missing == 0 && total > 0)
              _TinyFitBadge(
                icon: Icons.check_circle_rounded,
                text: 'Ready to cook',
                color: Colors.green.shade600,
              ),
          ],
        ),
      ],
    );
  }
}

class _TinyFitBadge extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;

  const _TinyFitBadge({required this.icon, required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 4),
        Text(
          text,
          style: GoogleFonts.outfit(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ],
    );
  }
}

class _HalalBadge extends StatelessWidget {
  final bool confirmed;
  const _HalalBadge({required this.confirmed});

  @override
  Widget build(BuildContext context) {
    if (!confirmed) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: isDark ? Colors.green.withOpacity(0.1) : const Color(0xFFECFDF5), // Emerald 50
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: isDark ? Colors.green.withOpacity(0.2) : const Color(0xFF10B981).withOpacity(0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.verified_rounded, color: isDark ? Colors.green.shade400 : const Color(0xFF059669), size: 14),
          const SizedBox(width: 4),
          Text(
            'HALAL',
            style: GoogleFonts.outfit(
              fontSize: 12,
              fontWeight: FontWeight.w900,
              color: isDark ? Colors.green.shade300 : const Color(0xFF047857),
            ),
          ),
        ],
      ),
    );
  }
}

class _DifficultyChip extends StatelessWidget {
  final String difficulty;
  const _DifficultyChip({required this.difficulty});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.05) : Colors.grey.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.auto_awesome_motion_rounded,
              size: 14, color: Colors.grey.shade600),
          const SizedBox(width: 6),
          Text(
            difficulty.toUpperCase(),
            style: GoogleFonts.outfit(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.8),
            ),
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// Premium Recipe Analysis Dialog
// =============================================================================

class _RecipeDialog extends StatefulWidget {
  final TrendingSuggestion suggestion;
  const _RecipeDialog({required this.suggestion});

  @override
  State<_RecipeDialog> createState() => _RecipeDialogState();
}

class _RecipeDialogState extends State<_RecipeDialog>
    with SingleTickerProviderStateMixin {
  late TabController _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 5, vsync: this);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.suggestion;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Container(
        width: 650,
        height: 700,
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF121212) : Colors.white,
          borderRadius: BorderRadius.circular(32),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.2),
              blurRadius: 30,
              spreadRadius: -5,
            )
          ],
        ),
        child: Column(
          children: [
            // --- Premium Header ---
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF8AB4F8).withOpacity(0.15) : Colors.deepPurple.shade50,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(32)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: Theme.of(context).brightness == Brightness.dark ? Colors.white10 : Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(Icons.restaurant_menu_rounded,
                        color: Theme.of(context).brightness == Brightness.dark ? Colors.deepPurple.shade200 : Colors.deepPurple),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.name,
                          style: GoogleFonts.outfit(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            color: Theme.of(context).textTheme.bodyLarge?.color,
                          ),
                        ),
                        Text(
                          'Trend Analysis & Inventory Matching',
                          style: GoogleFonts.outfit(
                            fontSize: 15,
                            color: Theme.of(context).brightness == Brightness.dark ? Colors.deepPurple.shade200 : Colors.deepPurple.shade700,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _CloseButton(onTap: () => Navigator.pop(context)),
                ],
              ),
            ),

            // --- Styled Tabs ---
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: TabBar(
                controller: _tabs,
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelStyle: GoogleFonts.outfit(fontWeight: FontWeight.bold),
                unselectedLabelStyle: GoogleFonts.outfit(fontWeight: FontWeight.w500),
                labelColor: const Color(0xFF8AB4F8),
                unselectedLabelColor: Colors.grey.shade500,
                indicatorColor: const Color(0xFF8AB4F8),
                indicatorWeight: 3,
                dividerColor: Colors.transparent,
                labelPadding: const EdgeInsets.symmetric(horizontal: 20),
                tabs: const [
                  Tab(text: 'Ingredients'),
                  Tab(text: 'Available'),
                  Tab(text: 'Missing'),
                  Tab(text: 'Substitutes'),
                  Tab(text: 'Recipe Steps'),
                ],
              ),
            ),

            const Divider(height: 1),

            // --- Tab Views ---
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  _IngListSection(
                    items: s.recipeIngredients
                        .map((e) => _IngData(name: e.name, meta: e.measurement))
                        .toList(),
                    emptyText: 'No ingredients listed.',
                  ),
                  _IngListSection(
                    items: s.availableIngredients
                        .map((e) => _IngData(
                              name: e.recipeName,
                              meta:
                                  'Matched: ${e.matchedInventoryName}\nStock: ${e.stock.toStringAsFixed(1)} ${e.unit}',
                              badge: e.matchType,
                              badgeColor: e.matchType == 'exact'
                                  ? Colors.green
                                  : Colors.orange,
                            ))
                        .toList(),
                    emptyText: 'No items currently in stock.',
                    accentColor: Colors.green,
                  ),
                  _IngListSection(
                    items: s.missingIngredients
                        .map((e) => _IngData(name: e.name, meta: e.measurement))
                        .toList(),
                    emptyText: 'All ingredients are available!',
                    accentColor: Colors.red,
                  ),
                  _IngListSection(
                    items: s.substituteIngredients
                        .map((e) => _IngData(
                              name: e.substituteName,
                              meta:
                                  'For: ${e.missingIngredient}\nReason: ${e.reason}\nStock: ${e.stock} ${e.unit}',
                              badge: e.category,
                              badgeColor: Colors.blue,
                            ))
                        .toList(),
                    emptyText: 'No substitutes found.',
                    accentColor: Colors.orange,
                  ),
                  _RecipeStepsSection(steps: s.recipeSteps),
                ],
              ),
            ),

            // --- Footer ---
            Padding(
              padding: const EdgeInsets.all(24),
              child: Row(
                children: [
                  const Icon(Icons.info_outline_rounded,
                      size: 16, color: Colors.grey),
                  const SizedBox(width: 8),
                  Text(
                    'Inventory data is branch-specific',
                    style: GoogleFonts.outfit(
                        fontSize: 12, color: Colors.grey.shade500),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.grey.shade700,
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                    ),
                    child: const Text('Back to Trends'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CloseButton extends StatelessWidget {
  final VoidCallback onTap;
  const _CloseButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark ? Colors.white12 : Colors.white,
          shape: BoxShape.circle,
          boxShadow: Theme.of(context).brightness == Brightness.dark ? [] : [
            BoxShadow(
                color: Colors.black.withOpacity(0.05),
                blurRadius: 10)
          ],
        ),
        child: Icon(Icons.close_rounded, size: 18, color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.7)),
      ),
    );
  }
}

// =============================================================================
// Dialog Content Components
// =============================================================================

class _IngData {
  final String name;
  final String meta;
  final String? badge;
  final Color? badgeColor;

  _IngData({required this.name, required this.meta, this.badge, this.badgeColor});
}

class _IngListSection extends StatelessWidget {
  final List<_IngData> items;
  final String emptyText;
  final Color? accentColor;

  const _IngListSection({
    required this.items,
    required this.emptyText,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.inventory_rounded,
                size: 48, color: Colors.grey.shade200),
            const SizedBox(height: 16),
            Text(emptyText, style: GoogleFonts.outfit(color: Colors.grey)),
          ],
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(24),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 16),
      itemBuilder: (context, i) {
        final item = items[i];
        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.03) : Colors.grey.shade50,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Theme.of(context).dividerColor),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 2),
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: accentColor ?? const Color(0xFF8AB4F8),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          item.name,
                          style: GoogleFonts.outfit(
                            fontWeight: FontWeight.bold,
                            fontSize: 18,
                          ),
                        ),
                        if (item.badge != null) ...[
                          const SizedBox(width: 8),
                          _TinyLabel(
                              text: item.badge!, color: item.badgeColor!),
                        ]
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.meta,
                      style: GoogleFonts.outfit(
                        fontSize: 15,
                        color: Colors.grey.shade600,
                        height: 1.4,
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
  }
}

class _RecipeStepsSection extends StatelessWidget {
  final List<String> steps;
  const _RecipeStepsSection({required this.steps});

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      padding: const EdgeInsets.all(24),
      itemCount: steps.length,
      itemBuilder: (context, i) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF8AB4F8).withOpacity(0.2) : Colors.deepPurple.shade50,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  '${i + 1}',
                  style: GoogleFonts.outfit(
                    color: Theme.of(context).brightness == Brightness.dark ? Colors.deepPurple.shade200 : Colors.deepPurple,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      steps[i],
                      style: GoogleFonts.outfit(
                        fontSize: 18,
                        height: 1.5,
                        color: Theme.of(context).textTheme.bodyLarge?.color,
                      ),
                    ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TinyLabel extends StatelessWidget {
  final String text;
  final Color color;
  const _TinyLabel({required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Text(
        text.toUpperCase(),
        style: GoogleFonts.outfit(
          fontSize: 9,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
  }
}
