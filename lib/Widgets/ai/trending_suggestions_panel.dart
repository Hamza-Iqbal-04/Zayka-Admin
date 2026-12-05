import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/ai/ai_insights_service.dart';
import '../../Models/ai_models.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart'; // UserScopeService
import '../../theme/app_theme_tokens.dart';

class TrendingSuggestionsPanel extends StatefulWidget {
  const TrendingSuggestionsPanel({super.key});

  @override
  State<TrendingSuggestionsPanel> createState() =>
      _TrendingSuggestionsPanelState();
}

class _TrendingSuggestionsPanelState extends State<TrendingSuggestionsPanel> {
  BranchFilterService? _branchFilterService;
  VoidCallback? _branchFilterListener;
  String? _lastLoadedBranchKey;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadSavedTrending();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final branchFilter = Provider.of<BranchFilterService>(context);
    if (_branchFilterService != branchFilter) {
      if (_branchFilterService != null && _branchFilterListener != null) {
        _branchFilterService!.removeListener(_branchFilterListener!);
      }
      _branchFilterService = branchFilter;
      _branchFilterListener = () {
        if (mounted) {
          _checkAndReloadOnBranchChange();
        }
      };
      _branchFilterService!.addListener(_branchFilterListener!);
    }
  }

  @override
  void dispose() {
    if (_branchFilterService != null && _branchFilterListener != null) {
      _branchFilterService!.removeListener(_branchFilterListener!);
    }
    super.dispose();
  }

  List<String> _getBranchIds() {
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    return branchFilter.getFilterBranchIds(userScope.branchIds);
  }

  void _loadSavedTrending() {
    final branchIds = _getBranchIds();
    final key = (branchIds.toSet().toList()..sort()).join(',');
    _lastLoadedBranchKey = key;
    Provider.of<AIInsightsService>(context, listen: false)
        .loadSavedTrendingSuggestions(branchIds);
  }

  void _checkAndReloadOnBranchChange() {
    final branchIds = _getBranchIds();
    final key = (branchIds.toSet().toList()..sort()).join(',');
    if (key != _lastLoadedBranchKey) {
      _lastLoadedBranchKey = key;
      Provider.of<AIInsightsService>(context, listen: false)
          .loadSavedTrendingSuggestions(branchIds);
    }
  }

  void _updateTrending() {
    final branchIds = _getBranchIds();
    Provider.of<AIInsightsService>(context, listen: false)
        .generateAndSaveTrendingSuggestions(branchIds);
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AIInsightsService>(
      builder: (context, aiService, child) {
        final colors = context.appColors;
        if (aiService.isTrendingLoading && aiService.trendingSuggestions.isEmpty) {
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
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Analysing Qatar regional data & inventory fit',
                  style: GoogleFonts.outfit(
                    fontSize: 14,
                    color: colors.textMuted,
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
            onRetry: _updateTrending,
            isLoading: aiService.isTrendingLoading,
          );
        }

        if (trends.isEmpty) {
          return _EmptyState(
            onUpdate: _updateTrending,
            isLoading: aiService.isTrendingLoading,
          );
        }

        return Column(
          children: [
            _TrendingHeaderBanner(
              lastUpdated: aiService.trendingLastUpdated,
              isLoading: aiService.isTrendingLoading,
              onUpdate: _updateTrending,
            ),
            if (error != null)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(
                  color: colors.danger.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.danger.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.error_outline_rounded,
                        size: 18, color: colors.danger),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _messageForError(error),
                        style: GoogleFonts.outfit(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: colors.danger,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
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
    if (error.contains('busy')) {
      return 'Service is currently busy. Please try again.';
    }
    return error;
  }
}

String _formatLastUpdated(DateTime? dt) {
  if (dt == null) return 'Never';
  final diff = DateTime.now().difference(dt);
  if (diff.inSeconds < 60) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  final day = dt.day.toString().padLeft(2, '0');
  final monthNames = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];
  final month = monthNames[dt.month - 1];
  final hour = dt.hour == 0 ? 12 : (dt.hour > 12 ? dt.hour - 12 : dt.hour);
  final minute = dt.minute.toString().padLeft(2, '0');
  final ampm = dt.hour >= 12 ? 'PM' : 'AM';
  return '$day $month ${dt.year}, $hour:$minute $ampm';
}

class _TrendingHeaderBanner extends StatelessWidget {
  final DateTime? lastUpdated;
  final bool isLoading;
  final VoidCallback onUpdate;

  const _TrendingHeaderBanner({
    required this.lastUpdated,
    required this.isLoading,
    required this.onUpdate,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final lastUpdatedStr = _formatLastUpdated(lastUpdated);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(20, 12, 20, 8),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.primary.withValues(alpha: 0.22)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.auto_awesome_rounded, size: 20, color: colors.primary),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(
                      'AI Trending in Stock',
                      style: GoogleFonts.outfit(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: colors.success.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: colors.success.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.cloud_done_rounded,
                              size: 12, color: colors.success),
                          const SizedBox(width: 4),
                          Text(
                            'Saved in DB',
                            style: GoogleFonts.outfit(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: colors.success,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  'Tailored for your current inventory & Qatar culinary trends • Last updated: $lastUpdatedStr',
                  style: GoogleFonts.outfit(
                    fontSize: 12,
                    color: colors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          ElevatedButton.icon(
            onPressed: isLoading ? null : onUpdate,
            icon: isLoading
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.refresh_rounded, size: 16),
            label: Text(
              isLoading ? 'Updating...' : 'Update Trends',
              style: GoogleFonts.outfit(
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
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

// =============================================================================
// Premium States
// =============================================================================

class _LoadingAnimation extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      width: 80,
      height: 80,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.10),
        shape: BoxShape.circle,
      ),
      child: CircularProgressIndicator(
        strokeWidth: 3,
        valueColor: AlwaysStoppedAnimation(colors.primary),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  final bool isLoading;

  const _ErrorState({
    required this.message,
    required this.onRetry,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 460),
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.all(32),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: colors.border),
          boxShadow: colors.panelShadow(blur: 20, y: 10),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 56, color: colors.danger),
            const SizedBox(height: 20),
            Text(
              'Update Failed',
              style: GoogleFonts.outfit(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: GoogleFonts.outfit(
                fontSize: 14,
                color: colors.textMuted,
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: isLoading ? null : onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: Text(isLoading ? 'Updating...' : 'Try Update Again'),
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.primary,
                foregroundColor: colors.onPrimary,
                padding:
                    const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 0,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final VoidCallback onUpdate;
  final bool isLoading;

  const _EmptyState({
    required this.onUpdate,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 480),
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.all(32),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: colors.border),
          boxShadow: colors.panelShadow(blur: 20, y: 10),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.10),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.auto_awesome_rounded,
                  size: 48, color: colors.primary),
            ),
            const SizedBox(height: 20),
            Text(
              'No Saved Trends Yet',
              style: GoogleFonts.outfit(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Trending suggestions are saved in your database and update only when you tap the button. Tap below to analyze current stock and generate culinary trends.',
              textAlign: TextAlign.center,
              style: GoogleFonts.outfit(
                fontSize: 14,
                height: 1.5,
                color: colors.textMuted,
              ),
            ),
            const SizedBox(height: 26),
            ElevatedButton.icon(
              onPressed: isLoading ? null : onUpdate,
              icon: isLoading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.refresh_rounded, size: 18),
              label: Text(
                isLoading ? 'Generating & Saving...' : 'Update & Generate Trends',
                style: GoogleFonts.outfit(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.primary,
                foregroundColor: colors.onPrimary,
                padding:
                    const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 0,
              ),
            ),
          ],
        ),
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
    final colors = context.appColors;

    // Availability ramp
    final Color fitColor = available == total
        ? colors.success
        : available == 0
            ? colors.danger
            : colors.warning;

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(24),
        boxShadow: colors.panelShadow(blur: 32, y: 12),
        border: Border.all(color: colors.border),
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
                    colors.primary,
                    colors.primary.withValues(alpha: 0.55),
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
                          color: colors.primary.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(Icons.trending_up_rounded,
                            color: colors.primary, size: 24),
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
                                color: colors.textPrimary,
                                letterSpacing: -0.3,
                              ),
                            ),
                            Text(
                              s.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.outfit(
                                fontSize: 13,
                                color: colors.textMuted,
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
                        color: colors.info,
                      ),
                      const SizedBox(height: 12),
                      _ModernInfoTile(
                        icon: Icons.campaign_rounded,
                        label: 'Campaign Strategy',
                        value: s.marketingAngle,
                        color: colors.warning,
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
                          backgroundColor:
                              colors.primary.withValues(alpha: 0.10),
                          foregroundColor: colors.primary,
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
      barrierColor: Colors.black.withValues(alpha: 0.54),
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
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.16)),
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
              color: colors.textSecondary,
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
    final colors = context.appColors;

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
                color: colors.textPrimary,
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
                color: colors.surfaceSubtle,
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
                      color: color.withValues(alpha: 0.30),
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
                color: colors.danger,
              ),
              const SizedBox(width: 8),
            ],
            if (hasSubstitutes)
              _TinyFitBadge(
                icon: Icons.sync_rounded,
                text: 'Substitutes found',
                color: colors.warning,
              ),
            if (missing == 0 && total > 0)
              _TinyFitBadge(
                icon: Icons.check_circle_rounded,
                text: 'Ready to cook',
                color: colors.success,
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

  const _TinyFitBadge(
      {required this.icon, required this.text, required this.color});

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
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.success.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.success.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.verified_rounded, color: colors.success, size: 14),
          const SizedBox(width: 4),
          Text(
            'HALAL',
            style: GoogleFonts.outfit(
              fontSize: 12,
              fontWeight: FontWeight.w900,
              color: colors.success,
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
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.auto_awesome_motion_rounded,
              size: 14, color: colors.textMuted),
          const SizedBox(width: 6),
          Text(
            difficulty.toUpperCase(),
            style: GoogleFonts.outfit(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: colors.textSecondary,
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
    final colors = context.appColors;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Container(
        width: 650,
        height: 700,
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(32),
          border: Border.all(color: colors.border),
          boxShadow: colors.panelShadow(blur: 30, y: 12),
        ),
        child: Column(
          children: [
            // --- Premium Header ---
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.12),
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(32)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: colors.surfaceRaised,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(Icons.restaurant_menu_rounded,
                        color: colors.primary),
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
                            color: colors.textPrimary,
                          ),
                        ),
                        Text(
                          'Trend Analysis & Inventory Matching',
                          style: GoogleFonts.outfit(
                            fontSize: 15,
                            color: colors.primary,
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
                unselectedLabelStyle:
                    GoogleFonts.outfit(fontWeight: FontWeight.w500),
                labelColor: colors.primary,
                unselectedLabelColor: colors.textMuted,
                indicatorColor: colors.primary,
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
                                  'Matched: ${e.matchedInventoryName}\nStock: ${e.stock.toStringAsFixed(3)} ${e.unit}',
                              badge: e.matchType,
                              badgeColor: e.matchType == 'exact'
                                  ? colors.success
                                  : colors.warning,
                            ))
                        .toList(),
                    emptyText: 'No items currently in stock.',
                    accentColor: colors.success,
                  ),
                  _IngListSection(
                    items: s.missingIngredients
                        .map((e) => _IngData(name: e.name, meta: e.measurement))
                        .toList(),
                    emptyText: 'All ingredients are available!',
                    accentColor: colors.danger,
                  ),
                  _IngListSection(
                    items: s.substituteIngredients
                        .map((e) => _IngData(
                              name: e.substituteName,
                              meta:
                                  'For: ${e.missingIngredient}\nReason: ${e.reason}\nStock: ${e.stock} ${e.unit}',
                              badge: e.category,
                              badgeColor: colors.info,
                            ))
                        .toList(),
                    emptyText: 'No substitutes found.',
                    accentColor: colors.warning,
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
                  Icon(Icons.info_outline_rounded,
                      size: 16, color: colors.textMuted),
                  const SizedBox(width: 8),
                  Text(
                    'Inventory data is branch-specific',
                    style: GoogleFonts.outfit(
                        fontSize: 12, color: colors.textMuted),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.textSecondary,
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
    final colors = context.appColors;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: colors.surfaceRaised,
          shape: BoxShape.circle,
          boxShadow: colors.panelShadow(blur: 10, y: 4),
        ),
        child: Icon(Icons.close_rounded, size: 18, color: colors.textSecondary),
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

  _IngData(
      {required this.name, required this.meta, this.badge, this.badgeColor});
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
    final colors = context.appColors;
    if (items.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.inventory_rounded,
                size: 48, color: colors.textMuted.withValues(alpha: 0.35)),
            const SizedBox(height: 16),
            Text(emptyText, style: GoogleFonts.outfit(color: colors.textMuted)),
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
            color: colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 2),
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: accentColor ?? colors.primary,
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
                            color: colors.textPrimary,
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
                        color: colors.textMuted,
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
    final colors = context.appColors;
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
                  color: colors.primary.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  '${i + 1}',
                  style: GoogleFonts.outfit(
                    color: colors.primary,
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
                      color: colors.textPrimary,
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
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.20)),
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
