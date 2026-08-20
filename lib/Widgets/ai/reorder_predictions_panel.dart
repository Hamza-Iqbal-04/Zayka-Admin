import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/ai/ai_insights_service.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart';
import '../../Screens/purchases/CreatePurchaseOrderScreen.dart';

class ReorderPredictionsPanel extends StatefulWidget {
  const ReorderPredictionsPanel({super.key});

  @override
  State<ReorderPredictionsPanel> createState() =>
      _ReorderPredictionsPanelState();
}

class _ReorderPredictionsPanelState extends State<ReorderPredictionsPanel> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fetchPredictions();
    });
  }

  void _fetchPredictions() {
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    if (branchIds.isNotEmpty) {
      Provider.of<AIInsightsService>(context, listen: false)
          .getReorderPredictions(branchIds);
    }
  }

  void _forceRefresh() {
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    if (branchIds.isNotEmpty) {
      Provider.of<AIInsightsService>(context, listen: false)
          .forceRefreshReorder(branchIds);
    }
  }

  String _formatLastUpdated(DateTime? lastUpdated) {
    if (lastUpdated == null) return '';
    final diff = DateTime.now().difference(lastUpdated);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    // Premium Design Tokens
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF3C4043) : Colors.black.withOpacity(0.06);

    return Consumer<AIInsightsService>(
      builder: (context, aiService, child) {
        if (aiService.isReorderLoading) {
          return _buildLoading(theme);
        }

        if (aiService.reorderError != null) {
          return _buildError(
              aiService.reorderError!, isDark, innerBoxBg, glassBorder);
        }

        final predictions = aiService.reorderPredictions;
        final lastUpdatedStr = _formatLastUpdated(aiService.reorderLastUpdated);

        if (predictions.isEmpty) {
          return _buildAllGood(isDark, innerBoxBg, glassBorder,
              lastUpdatedStr: lastUpdatedStr);
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Fixed header with count badge ──────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 0, 0, 12),
              child: Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.red.withOpacity(isDark ? 0.15 : 0.08),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: Colors.red.withOpacity(isDark ? 0.3 : 0.15)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            size: 14,
                            color: isDark
                                ? Colors.redAccent
                                : Colors.red.shade700),
                        const SizedBox(width: 6),
                        Text(
                          '${predictions.length} item${predictions.length > 1 ? 's' : ''} need attention',
                          style: GoogleFonts.outfit(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color:
                                isDark ? Colors.redAccent : Colors.red.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (lastUpdatedStr.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(
                        color: innerBoxBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: glassBorder),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.access_time_rounded,
                              size: 12, color: theme.hintColor),
                          const SizedBox(width: 4),
                          Text(
                            lastUpdatedStr,
                            style: GoogleFonts.outfit(
                              fontSize: 11,
                              color: theme.hintColor,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  TextButton.icon(
                    onPressed: _forceRefresh,
                    icon: Icon(Icons.refresh_rounded,
                        size: 16, color: theme.colorScheme.primary),
                    label: Text(
                      'Refresh',
                      style: GoogleFonts.outfit(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ],
              ),
            ),
            // ── Scrollable prediction cards ────────────────────
            Expanded(
              child: ListView.builder(
                padding: EdgeInsets.zero,
                itemCount: predictions.length,
                itemBuilder: (context, index) => _ReorderCard(
                  prediction: predictions[index],
                  key: ValueKey(predictions[index].ingredientId),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildLoading(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 48),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 36,
            height: 36,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Checking live stock & PAR levels...',
            style: GoogleFonts.outfit(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: theme.hintColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(
      String error, bool isDark, Color innerBoxBg, Color glassBorder) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.red.withOpacity(isDark ? 0.1 : 0.05),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.red.withOpacity(isDark ? 0.3 : 0.2)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded,
              color: isDark ? Colors.redAccent : Colors.red.shade600, size: 28),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              error,
              style: GoogleFonts.outfit(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: isDark ? Colors.redAccent : Colors.red.shade700),
            ),
          ),
          ElevatedButton(
            onPressed: _fetchPredictions,
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: Text('Retry',
                style: GoogleFonts.outfit(fontWeight: FontWeight.bold)),
          )
        ],
      ),
    );
  }

  Widget _buildAllGood(bool isDark, Color innerBoxBg, Color glassBorder,
      {String lastUpdatedStr = ''}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.green.withOpacity(isDark ? 0.15 : 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.check_circle_rounded,
                color: isDark ? Colors.greenAccent : Colors.green.shade600,
                size: 28),
          ),
          const SizedBox(width: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Inventory Levels Optimal',
                style: GoogleFonts.outfit(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                lastUpdatedStr.isNotEmpty
                    ? 'No reorders needed · Updated $lastUpdatedStr'
                    : 'No reorders needed right now.',
                style: GoogleFonts.outfit(
                    fontSize: 13, color: Theme.of(context).hintColor),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Individual Reorder Card (Clean Premium Version without Side Line)
// ─────────────────────────────────────────────────────────────────────────────
class _ReorderCard extends StatelessWidget {
  final dynamic prediction;

  const _ReorderCard({required this.prediction, super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    // Premium Design Tokens
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF3C4043) : Colors.black.withOpacity(0.06);
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.4)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    final p = prediction;
    final urgency = (p.urgency ?? '').toString().toLowerCase();
    final isOutOfStock = p.currentStock <= 0;

    final Color urgencyColor;
    final String urgencyLabel;
    final IconData urgencyIcon;

    if (isOutOfStock) {
      urgencyColor = const Color(0xFFDC2626);
      urgencyLabel = 'OUT OF STOCK';
      urgencyIcon = Icons.highlight_off_rounded;
    } else if (urgency.contains('critical')) {
      urgencyColor = const Color(0xFFDC2626);
      urgencyLabel = 'CRITICAL';
      urgencyIcon = Icons.warning_amber_rounded;
    } else if (urgency.contains('high') || urgency.contains('urgent')) {
      urgencyColor = const Color(0xFFEA580C);
      urgencyLabel = 'URGENT';
      urgencyIcon = Icons.warning_amber_rounded;
    } else {
      urgencyColor = const Color(0xFFCA8A04);
      urgencyLabel = 'LOW STOCK';
      urgencyIcon = Icons.info_outline_rounded;
    }

    // Dynamic background based on theme
    final Color urgencyBg = urgencyColor.withOpacity(isDark ? 0.15 : 0.08);
    final daysLeft = p.daysUntilStockout as int;

    return Container(
      margin: const EdgeInsets.only(bottom: 24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24), // Expanded to premium 24px
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Header row ──────────────────────────────────
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: urgencyBg,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(Icons.inventory_2_outlined,
                      size: 24, color: urgencyColor),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.ingredientName,
                        style: GoogleFonts.outfit(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: theme.textTheme.bodyLarge?.color,
                          letterSpacing: -0.5,
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (p.supplierName.isNotEmpty &&
                          p.supplierName != 'No Supplier')
                        Row(
                          children: [
                            Icon(Icons.local_shipping_outlined,
                                size: 14, color: theme.hintColor),
                            const SizedBox(width: 6),
                            Text(
                              p.supplierName,
                              style: GoogleFonts.outfit(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: theme.hintColor,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: urgencyBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: urgencyColor.withOpacity(0.25)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(urgencyIcon, size: 12, color: urgencyColor),
                      const SizedBox(width: 6),
                      Text(
                        urgencyLabel,
                        style: GoogleFonts.outfit(
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          color: urgencyColor,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: 24),

            // ── Stats row (Clean Inner Boxes) ────────────────
            Row(
              children: [
                _Stat(
                  label: 'Current Stock',
                  value:
                      '${p.currentStock.toStringAsFixed(3)} ${p.ingredientUnit}',
                  color: isOutOfStock
                      ? urgencyColor
                      : (theme.textTheme.bodyLarge?.color ?? Colors.black),
                  icon: Icons.inventory_outlined,
                  innerBoxBg: innerBoxBg,
                  glassBorder: glassBorder,
                ),
                const SizedBox(width: 12),
                _Stat(
                  label: 'Daily Usage',
                  value: p.avgDailyConsumption > 0
                      ? '${p.avgDailyConsumption.toStringAsFixed(3)}/day'
                      : 'No history',
                  color: p.avgDailyConsumption > 0 ? theme.hintColor : theme.hintColor.withOpacity(0.5),
                  icon: Icons.trending_down_rounded,
                  innerBoxBg: innerBoxBg,
                  glassBorder: glassBorder,
                ),
                const SizedBox(width: 12),
                _Stat(
                  label: 'Stockout In',
                  value: isOutOfStock
                      ? 'Now'
                      : daysLeft >= 999
                          ? '–'
                          : '$daysLeft day${daysLeft == 1 ? '' : 's'}',
                  color: urgencyColor,
                  icon: Icons.timer_outlined,
                  highlighted: true,
                  highlightColor: urgencyBg,
                  highlightBorder: urgencyColor.withOpacity(0.2),
                  innerBoxBg: innerBoxBg,
                  glassBorder: glassBorder,
                ),
              ],
            ),

            // ── Branch Stock Breakdown ────────────────────────
            if (p.branchStockBreakdown.length > 1) ...[
              const SizedBox(height: 16),
              _BranchBreakdownRow(
                breakdown: p.branchStockBreakdown,
                unit: p.ingredientUnit,
                innerBoxBg: innerBoxBg,
                glassBorder: glassBorder,
                isDark: isDark,
              ),
            ],

            // ── AI Recommendation ────────────────────────────
            if (p.aiRecommendation != null &&
                p.aiRecommendation!.isNotEmpty) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary
                      .withOpacity(isDark ? 0.1 : 0.05),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: theme.colorScheme.primary.withOpacity(0.2),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.analytics_rounded,
                        size: 18, color: theme.colorScheme.primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        p.aiRecommendation!,
                        style: GoogleFonts.outfit(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: theme.textTheme.bodyLarge?.color,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 24),

            // ── Footer: Suggested Qty + CTA ──────────────────
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              decoration: BoxDecoration(
                color: innerBoxBg,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: glassBorder),
              ),
              child: Row(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'SUGGESTED ORDER',
                        style: GoogleFonts.outfit(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.0,
                          color: theme.hintColor,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            '${p.suggestedOrderQty.toStringAsFixed(0)}',
                            style: GoogleFonts.outfit(
                              fontSize: 26,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -1.0,
                              color: theme.textTheme.bodyLarge?.color,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            p.ingredientUnit,
                            style: GoogleFonts.outfit(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: theme.hintColor,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const Spacer(),
                  _CreatePOButton(
                      p: p,
                      cardBg: cardBg,
                      innerBoxBg: innerBoxBg,
                      glassBorder: glassBorder),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Extracted Create PO Button ───────────────────────────────────────────────
class _CreatePOButton extends StatelessWidget {
  final dynamic p;
  final Color cardBg;
  final Color innerBoxBg;
  final Color glassBorder;

  const _CreatePOButton(
      {required this.p,
      required this.cardBg,
      required this.innerBoxBg,
      required this.glassBorder});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;

    return Material(
      color: primary,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          final userScope =
              Provider.of<UserScopeService>(context, listen: false);
          final branchFilter =
              Provider.of<BranchFilterService>(context, listen: false);
          final branchIds =
              branchFilter.getFilterBranchIds(userScope.branchIds);

          void navigateToPO() {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => CreatePurchaseOrderScreen(
                  prefilledIngredient: p.ingredientId,
                  prefilledIngredientName: p.ingredientName,
                  prefilledUnit: p.ingredientUnit,
                  prefilledCost: p.costPerUnit,
                  prefilledQty: p.suggestedOrderQty,
                  prefilledSupplierId: p.supplierId,
                  initialSupplierName: p.supplierName,
                ),
              ),
            );
          }

          if (branchFilter.selectedBranchId == null && branchIds.length > 1) {
            showModalBottomSheet(
              context: context,
              backgroundColor: Colors.transparent,
              isScrollControlled: true,
              builder: (ctx) {
                return Container(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(32)),
                    border: Border(top: BorderSide(color: glassBorder)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 48,
                        height: 6,
                        margin: const EdgeInsets.only(bottom: 24),
                        decoration: BoxDecoration(
                          color: theme.dividerColor,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      Text('Select Branch for PO',
                          style: GoogleFonts.outfit(
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.5,
                            color: theme.textTheme.bodyLarge?.color,
                          )),
                      const SizedBox(height: 8),
                      Text(
                          'Please specify which branch to generate this order for.',
                          style: TextStyle(
                            color: theme.hintColor,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          )),
                      const SizedBox(height: 24),
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: branchIds.length,
                          itemBuilder: (context, index) {
                            final bId = branchIds[index];
                            final bName = branchFilter.getBranchName(bId);
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 24, vertical: 6),
                              child: InkWell(
                                onTap: () {
                                  Navigator.pop(ctx);
                                  branchFilter.selectBranch(bId);
                                  navigateToPO();
                                },
                                borderRadius: BorderRadius.circular(16),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 20, vertical: 16),
                                  decoration: BoxDecoration(
                                    color: innerBoxBg,
                                    border: Border.all(color: glassBorder),
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(10),
                                        decoration: BoxDecoration(
                                          color: primary.withOpacity(0.1),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Icon(Icons.storefront_outlined,
                                            color: primary, size: 20),
                                      ),
                                      const SizedBox(width: 16),
                                      Text(bName,
                                          style: TextStyle(
                                              fontWeight: FontWeight.w700,
                                              color: theme
                                                  .textTheme.bodyLarge?.color,
                                              fontSize: 15)),
                                      const Spacer(),
                                      Icon(Icons.chevron_right,
                                          color: theme.hintColor),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),
                );
              },
            );
          } else {
            navigateToPO();
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.add_shopping_cart_rounded,
                  size: 18, color: Colors.white),
              const SizedBox(width: 10),
              Text('Create PO',
                  style: GoogleFonts.outfit(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  )),
            ],
          ),
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final IconData icon;
  final bool highlighted;
  final Color? highlightColor;
  final Color? highlightBorder;
  final Color innerBoxBg;
  final Color glassBorder;

  const _Stat({
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
    required this.innerBoxBg,
    required this.glassBorder,
    this.highlighted = false,
    this.highlightColor,
    this.highlightBorder,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: highlighted ? (highlightColor ?? innerBoxBg) : innerBoxBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: highlighted ? (highlightBorder ?? glassBorder) : glassBorder,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon,
                    size: 14,
                    color: highlighted ? color : Theme.of(context).hintColor),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: GoogleFonts.outfit(
                    fontSize: 11,
                    color: Theme.of(context).hintColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              value,
              style: GoogleFonts.outfit(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: color,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Branch Stock Breakdown Row — shows per-branch stock status chips
// ─────────────────────────────────────────────────────────────────────────────
class _BranchBreakdownRow extends StatelessWidget {
  final Map<String, double> breakdown;
  final String unit;
  final Color innerBoxBg;
  final Color glassBorder;
  final bool isDark;

  const _BranchBreakdownRow({
    required this.breakdown,
    required this.unit,
    required this.innerBoxBg,
    required this.glassBorder,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.store_outlined,
                  size: 14, color: Theme.of(context).hintColor),
              const SizedBox(width: 8),
              Text(
                'Branch Breakdown',
                style: GoogleFonts.outfit(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).hintColor,
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: breakdown.entries.map((e) {
              final branchName = branchFilter.getBranchName(e.key);
              final stock = e.value;
              final isOut = stock <= 0;

              final Color chipColor =
                  isOut ? const Color(0xFFDC2626) : const Color(0xFFCA8A04);
              final Color chipBg = chipColor.withOpacity(isDark ? 0.15 : 0.08);

              return Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: chipBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: chipColor.withOpacity(0.3)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isOut
                          ? Icons.highlight_off_rounded
                          : Icons.warning_amber_rounded,
                      size: 12,
                      color: chipColor,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '$branchName: ${stock.toStringAsFixed(3)} $unit',
                      style: GoogleFonts.outfit(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: chipColor,
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}
