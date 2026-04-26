import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/ai/ai_insights_service.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart';
import '../../Models/ai_models.dart';
import '../../Screens/purchases/CreatePurchaseOrderScreen.dart';

class ReorderPredictionsPanel extends StatefulWidget {
  const ReorderPredictionsPanel({Key? key}) : super(key: key);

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
    return Consumer<AIInsightsService>(
      builder: (context, aiService, child) {
        if (aiService.isReorderLoading) {
          return _buildLoading();
        }

        if (aiService.reorderError != null) {
          return _buildError(aiService.reorderError!);
        }

        final predictions = aiService.reorderPredictions;
        final lastUpdatedStr = _formatLastUpdated(aiService.reorderLastUpdated);

        if (predictions.isEmpty) {
          return _buildAllGood(lastUpdatedStr: lastUpdatedStr);
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header with count badge
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 0, 0, 12),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.red.shade100),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            size: 13, color: Colors.red.shade700),
                        const SizedBox(width: 4),
                        Text(
                          '${predictions.length} item${predictions.length > 1 ? 's' : ''} need attention',
                          style: GoogleFonts.outfit(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Colors.red.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (lastUpdatedStr.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.access_time_rounded,
                              size: 11, color: Colors.grey.shade500),
                          const SizedBox(width: 3),
                          Text(
                            lastUpdatedStr,
                            style: GoogleFonts.outfit(
                              fontSize: 10,
                              color: Colors.grey.shade600,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  TextButton.icon(
                    onPressed: _forceRefresh,
                    icon: Icon(Icons.refresh_rounded,
                        size: 14, color: Colors.deepPurple.shade400),
                    label: Text(
                      'Refresh',
                      style: GoogleFonts.outfit(
                        fontSize: 12,
                        color: Colors.deepPurple.shade500,
                      ),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
            ),
            // Prediction cards
            ...predictions.map((p) => _ReorderCard(
                  prediction: p,
                  key: ValueKey(p.ingredientId),
                )),
          ],
        );
      },
    );
  }

  Widget _buildLoading() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        children: [
          SizedBox(
            width: 36,
            height: 36,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: Colors.deepPurple.shade400,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Analysing inventory levels...',
            style: GoogleFonts.outfit(
              fontSize: 14,
              color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(String error) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.red.shade50,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.red.shade100),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded,
              color: Colors.red.shade400, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              error,
              style: GoogleFonts.outfit(
                  fontSize: 13, color: Colors.red.shade700),
            ),
          ),
          TextButton(
            onPressed: _fetchPredictions,
            child: Text('Retry',
                style: GoogleFonts.outfit(color: Colors.red.shade600)),
          )
        ],
      ),
    );
  }

  Widget _buildAllGood({String lastUpdatedStr = ''}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.green.shade50,
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.check_circle_outline_rounded,
                color: Colors.green.shade500, size: 24),
          ),
          const SizedBox(width: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'All ingredients adequately stocked',
                style: GoogleFonts.outfit(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                ),
              ),
              Text(
                lastUpdatedStr.isNotEmpty
                    ? 'No reorders needed · Updated $lastUpdatedStr'
                    : 'No reorders needed right now.',
                style: GoogleFonts.outfit(
                    fontSize: 12, color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.5)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Individual Reorder Card
// ─────────────────────────────────────────────────────────────────────────────
class _ReorderCard extends StatelessWidget {
  final dynamic prediction;

  const _ReorderCard({required this.prediction, Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final p = prediction;
    final urgency = (p.urgency ?? '').toString().toLowerCase();
    final isOutOfStock = p.currentStock <= 0;

    final Color urgencyColor;
    final Color urgencyBg;
    final String urgencyLabel;
    final IconData urgencyIcon;

    if (isOutOfStock) {
      urgencyColor = const Color(0xFFDC2626);
      urgencyBg = const Color(0xFFFEF2F2);
      urgencyLabel = 'OUT OF STOCK';
      urgencyIcon = Icons.highlight_off_rounded;
    } else if (urgency.contains('critical')) {
      urgencyColor = const Color(0xFFDC2626);
      urgencyBg = const Color(0xFFFEF2F2);
      urgencyLabel = 'CRITICAL';
      urgencyIcon = Icons.warning_amber_rounded;
    } else if (urgency.contains('high') || urgency.contains('urgent')) {
      urgencyColor = const Color(0xFFEA580C);
      urgencyBg = const Color(0xFFFFF7ED);
      urgencyLabel = 'URGENT';
      urgencyIcon = Icons.warning_amber_rounded;
    } else {
      urgencyColor = const Color(0xFFCA8A04);
      urgencyBg = const Color(0xFFFEFCE8);
      urgencyLabel = 'LOW STOCK';
      urgencyIcon = Icons.info_outline_rounded;
    }

    final daysLeft = p.daysUntilStockout as int;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.02) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: urgencyColor.withOpacity(0.15)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.035),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Column(
          children: [
            // Urgency accent bar
            Container(
              height: 4,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [urgencyColor, urgencyColor.withOpacity(0.4)],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Header row ──────────────────────────────────
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: urgencyBg,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(Icons.inventory_2_outlined,
                            size: 20, color: urgencyColor),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.ingredientName,
                              style: GoogleFonts.outfit(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: Theme.of(context).textTheme.bodyLarge?.color,
                              ),
                            ),
                            if (p.supplierName.isNotEmpty &&
                                p.supplierName != 'No Supplier')
                              Text(
                                p.supplierName,
                                style: GoogleFonts.outfit(
                                  fontSize: 12,
                                  color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.5),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: urgencyBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                              color: urgencyColor.withOpacity(0.25)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(urgencyIcon, size: 11, color: urgencyColor),
                            const SizedBox(width: 4),
                            Text(
                              urgencyLabel,
                              style: GoogleFonts.outfit(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: urgencyColor,
                                letterSpacing: 0.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 14),

                  // ── Stats row ────────────────────────────────────
                  Row(
                    children: [
                      _Stat(
                        label: 'Current Stock',
                        value:
                            '${p.currentStock.toStringAsFixed(1)} ${p.ingredientUnit}',
                        color: isOutOfStock ? urgencyColor : (Theme.of(context).textTheme.bodyLarge?.color ?? const Color(0xFF1E293B)),
                        icon: Icons.inventory_outlined,
                      ),
                      const SizedBox(width: 8),
                      _Stat(
                        label: 'Daily Usage',
                        value: p.avgDailyConsumption > 0
                            ? '${p.avgDailyConsumption.toStringAsFixed(1)}/day'
                            : 'No data',
                        color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.6) ?? const Color(0xFF64748B),
                        icon: Icons.trending_down_rounded,
                      ),
                      const SizedBox(width: 8),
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
                      ),
                    ],
                  ),

                  // ── Branch Stock Breakdown ────────────────────────
                  if (p.branchStockBreakdown.length > 1) ...[
                    const SizedBox(height: 10),
                    _BranchBreakdownRow(breakdown: p.branchStockBreakdown, unit: p.ingredientUnit),
                  ],

                  // ── AI Recommendation ────────────────────────────
                  if (p.aiRecommendation != null &&
                      p.aiRecommendation!.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.deepPurple.shade50,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.auto_awesome_outlined,
                              size: 14,
                              color: Colors.deepPurple.shade400),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              p.aiRecommendation!,
                              style: GoogleFonts.outfit(
                                fontSize: 12,
                                color: Colors.deepPurple.shade800,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: 12),

                  // ── Footer: Suggested Qty + CTA ──────────────────
                  Row(
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Suggested Order',
                            style: GoogleFonts.outfit(
                              fontSize: 11,
                              color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.5),
                            ),
                          ),
                          Text(
                            '${p.suggestedOrderQty.toStringAsFixed(0)} ${p.ingredientUnit}',
                            style: GoogleFonts.outfit(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: Theme.of(context).textTheme.bodyLarge?.color,
                            ),
                          ),
                        ],
                      ),
                      const Spacer(),
                      Material(
                        color: Colors.deepPurple,
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            final userScope = Provider.of<UserScopeService>(context, listen: false);
                            final branchFilter = Provider.of<BranchFilterService>(context, listen: false);
                            final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
                            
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
                              // Robust branch selector modal
                              showModalBottomSheet(
                                context: context,
                                backgroundColor: Colors.transparent,
                                isScrollControlled: true,
                                builder: (ctx) => Container(
                                  padding: const EdgeInsets.symmetric(vertical: 20),
                                  decoration: BoxDecoration(
                                    color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF121212) : Colors.white,
                                    borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 40,
                                        height: 4,
                                        margin: const EdgeInsets.only(bottom: 20),
                                        decoration: BoxDecoration(
                                          color: Colors.grey[300],
                                          borderRadius: BorderRadius.circular(2),
                                        ),
                                      ),
                                      Text(
                                        'Select Branch for PO',
                                        style: GoogleFonts.outfit(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.deepPurple.shade800,
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        'Please specify which branch to generate this order for.',
                                        style: TextStyle(color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.6), fontSize: 13),
                                      ),
                                      const SizedBox(height: 16),
                                      Flexible(
                                        child: ListView.builder(
                                          shrinkWrap: true,
                                          itemCount: branchIds.length,
                                          itemBuilder: (context, index) {
                                            final bId = branchIds[index];
                                            final bName = branchFilter.getBranchName(bId);
                                            return Padding(
                                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                                              child: InkWell(
                                                onTap: () {
                                                  Navigator.pop(ctx);
                                                  branchFilter.selectBranch(bId);
                                                  navigateToPO();
                                                },
                                                borderRadius: BorderRadius.circular(12),
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                                                  decoration: BoxDecoration(
                                                    border: Border.all(color: Theme.of(context).dividerColor),
                                                    borderRadius: BorderRadius.circular(12),
                                                  ),
                                                  child: Row(
                                                    children: [
                                                      Container(
                                                        padding: const EdgeInsets.all(8),
                                                        decoration: BoxDecoration(
                                                          color: Colors.deepPurple.shade50,
                                                          shape: BoxShape.circle,
                                                        ),
                                                        child: const Icon(Icons.storefront_outlined, color: Colors.deepPurple, size: 20),
                                                      ),
                                                      const SizedBox(width: 16),
                                                      Text(
                                                        bName,
                                                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                                                      ),
                                                      const Spacer(),
                                                      const Icon(Icons.chevron_right, color: Colors.grey),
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
                                ),
                              );
                            } else {
                              navigateToPO();
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 10),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.add_shopping_cart_rounded,
                                    size: 16, color: Colors.white),
                                const SizedBox(width: 8),
                                Text(
                                  'Create PO',
                                  style: GoogleFonts.outfit(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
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
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final IconData icon;
  final bool highlighted;
  final Color? highlightColor;
  final Color? highlightBorder;

  const _Stat({
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
    this.highlighted = false,
    this.highlightColor,
    this.highlightBorder,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: highlighted
              ? (highlightColor ?? (Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.05) : Colors.grey.shade50))
              : (Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.05) : Colors.grey.shade50),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: highlighted
                ? (highlightBorder ?? Theme.of(context).dividerColor)
                : Theme.of(context).dividerColor,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 11, color: highlighted ? color : Colors.grey.shade400),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: GoogleFonts.outfit(
                    fontSize: 10,
                    color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.5),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              value,
              style: GoogleFonts.outfit(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: color,
              ),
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

  const _BranchBreakdownRow({required this.breakdown, required this.unit});

  @override
  Widget build(BuildContext context) {
    final branchFilter = Provider.of<BranchFilterService>(context, listen: false);

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? Colors.white.withOpacity(0.05) : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.store_outlined, size: 12, color: Colors.grey.shade500),
              const SizedBox(width: 4),
              Text(
                'Branch Breakdown',
                style: GoogleFonts.outfit(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.6),
                  letterSpacing: 0.3,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: breakdown.entries.map((e) {
              final branchName = branchFilter.getBranchName(e.key);
              final stock = e.value;
              final isOut = stock <= 0;
              final Color chipColor = isOut
                  ? const Color(0xFFDC2626)
                  : const Color(0xFFCA8A04);
              final Color chipBg = isOut
                  ? const Color(0xFFFEF2F2)
                  : const Color(0xFFFEFCE8);

              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: chipBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: chipColor.withOpacity(0.25)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isOut ? Icons.highlight_off_rounded : Icons.warning_amber_rounded,
                      size: 10,
                      color: chipColor,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '$branchName: ${stock.toStringAsFixed(1)} $unit',
                      style: GoogleFonts.outfit(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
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
