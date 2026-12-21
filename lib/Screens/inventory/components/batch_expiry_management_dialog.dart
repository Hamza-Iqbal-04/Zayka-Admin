import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../../Models/IngredientModel.dart';
import '../../../Widgets/TimeUtils.dart';
import '../../../constants.dart';
import '../../../main.dart';
import '../../../services/ingredients/ingredient_service.dart';
import '../../../utils/currency_formatter.dart';
import '../../../utils/perishable_batch_utils.dart';
import '../../../utils/unit_utils.dart';

/// An industry-grade, HACCP & FEFO compliant Batch & Expiry Management dialog.
/// Provides full lot traceability, inline expiry date editing with mandatory
/// audit reasoning, new batch receiving, and waste write-offs with loss valuation.
class BatchExpiryManagementDialog extends StatefulWidget {
  final IngredientModel ingredient;
  final List<String> branchIds;
  final UserScopeService userScope;
  final VoidCallback? onIngredientUpdated;
  final VoidCallback? onOpenEditDetails;

  const BatchExpiryManagementDialog({
    super.key,
    required this.ingredient,
    required this.branchIds,
    required this.userScope,
    this.onIngredientUpdated,
    this.onOpenEditDetails,
  });

  static Future<void> show(
    BuildContext context, {
    required IngredientModel ingredient,
    required List<String> branchIds,
    required UserScopeService userScope,
    VoidCallback? onIngredientUpdated,
    VoidCallback? onOpenEditDetails,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => BatchExpiryManagementDialog(
        ingredient: ingredient,
        branchIds: branchIds,
        userScope: userScope,
        onIngredientUpdated: onIngredientUpdated,
        onOpenEditDetails: onOpenEditDetails,
      ),
    );
  }

  @override
  State<BatchExpiryManagementDialog> createState() =>
      _BatchExpiryManagementDialogState();
}

class _BatchExpiryManagementDialogState
    extends State<BatchExpiryManagementDialog> {
  late String _selectedBranchId;
  bool _isActionBusy = false;
  Stream<DocumentSnapshot<Map<String, dynamic>>>? _ingredientStream;

  IngredientService get _ingredientService => context.read<IngredientService>();

  @override
  void initState() {
    super.initState();
    final available = widget.branchIds
        .map((b) => b.trim())
        .where((b) => b.isNotEmpty)
        .toList();

    if (available.isNotEmpty) {
      _selectedBranchId = available.first;
    } else if (widget.userScope.branchIds.isNotEmpty) {
      _selectedBranchId = widget.userScope.branchIds.first;
    } else {
      _selectedBranchId = '';
    }
    _ingredientStream = FirebaseFirestore.instance
        .collection(AppConstants.collectionIngredients)
        .doc(widget.ingredient.id)
        .snapshots();
  }

  String get _currentActor =>
      widget.userScope.displayName.isNotEmpty
          ? widget.userScope.displayName
          : (widget.userScope.userEmail.isNotEmpty
              ? widget.userScope.userEmail
              : 'Inventory Manager');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Dialog(
      backgroundColor: isDark ? const Color(0xFF242528) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 920,
          maxHeight:
              (MediaQuery.sizeOf(context).height * 0.85).clamp(400.0, 800.0),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: _ingredientStream,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Could not load batch and expiry details. Please close and try again.',
                      style: TextStyle(color: theme.colorScheme.error),
                      textAlign: TextAlign.center,
                    ),
                  ),
                );
              }
              final rawData = snapshot.data?.data();
              final ingredient = rawData != null
                  ? IngredientModel.fromMap(widget.ingredient.id, rawData)
                  : widget.ingredient;

              final branches = PerishableBatchUtils.batchesForBranch(
                rawData ?? const {},
                _selectedBranchId,
              );
              final branchStock = ingredient.getStock(_selectedBranchId);
              final stats = PerishableBatchUtils.stats(branches);

              return Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildHeader(context, ingredient, isDark),
                      if (_isActionBusy)
                        LinearProgressIndicator(
                          color: Theme.of(context).colorScheme.primary,
                          backgroundColor: Theme.of(context)
                              .colorScheme
                              .primary
                              .withOpacity(0.15),
                          minHeight: 3,
                        )
                      else
                        const Divider(height: 1),
                      if (!ingredient.isPerishable)
                        _buildNonPerishableWarning(context, ingredient, isDark)
                      else ...[
                        _buildBranchSelectorAndAddButton(
                            context, ingredient, isDark),
                        _buildKpiSummaryCards(
                            context, ingredient, branchStock, stats, isDark),
                        const SizedBox(height: 8),
                        Expanded(
                          child: _buildBatchesList(
                            context,
                            ingredient,
                            branches,
                            isDark,
                          ),
                        ),
                      ],
                      const Divider(height: 1),
                      _buildFooter(context, isDark),
                    ],
                  ),
                  if (_isActionBusy)
                    Positioned.fill(
                      child: Container(
                        color: (isDark ? Colors.black : Colors.white)
                            .withOpacity(0.5),
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 24, vertical: 18),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF303134)
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: isDark
                                    ? const Color(0xFF424448)
                                    : Colors.black.withOpacity(0.08),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withOpacity(0.15),
                                  blurRadius: 24,
                                  spreadRadius: 2,
                                ),
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .primary,
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Text(
                                  'Updating Batch & Expiry Records…',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: Theme.of(context)
                                        .textTheme
                                        .bodyLarge
                                        ?.color,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  // ─── HEADER ───────────────────────────────────────────────────────────────

  Widget _buildHeader(
    BuildContext context,
    IngredientModel ingredient,
    bool isDark,
  ) {
    final catColor = _getCategoryColor(ingredient.category);
    final catIcon = _getCategoryIcon(ingredient.category);

    return Container(
      padding: const EdgeInsets.fromLTRB(24, 20, 20, 16),
      color: isDark ? const Color(0xFF1E1F21) : const Color(0xFFF8F9FA),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: catColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: catColor.withValues(alpha: 0.25)),
            ),
            child: Icon(catIcon, color: catColor, size: 26),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        ingredient.name,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          letterSpacing: -0.3,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: catColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: catColor.withValues(alpha: 0.3)),
                      ),
                      child: Text(
                        IngredientModel.categoryLabel(ingredient.category).toUpperCase(),
                        style: TextStyle(
                          color: catColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (ingredient.isPerishable) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.teal.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.teal.withValues(alpha: 0.3)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.inventory_2_outlined,
                                size: 12, color: Colors.teal.shade700),
                            const SizedBox(width: 4),
                            Text(
                              'FEFO Tracked',
                              style: TextStyle(
                                color: Colors.teal.shade800,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Batch & Expiry Management • Standard Cost: ${CurrencyFormatter.format(ingredient.costPerUnit)} / ${ingredient.unit}'
                  '${ingredient.sku?.isNotEmpty == true ? ' • SKU: ${ingredient.sku}' : ''}',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).hintColor,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).pop(),
            splashRadius: 20,
            tooltip: 'Close',
          ),
        ],
      ),
    );
  }

  // ─── NON PERISHABLE WARNING ────────────────────────────────────────────────

  Widget _buildNonPerishableWarning(
    BuildContext context,
    IngredientModel ingredient,
    bool isDark,
  ) {
    return Expanded(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.timer_off_outlined,
                    size: 36, color: Colors.amber.shade800),
              ),
              const SizedBox(height: 20),
              const Text(
                'Non-Perishable Ingredient',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Text(
                  '${ingredient.name} is currently configured as non-perishable. '
                  'Batch lot numbers and expiry dates are only tracked for perishable ingredients with a defined shelf life.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).hintColor,
                    height: 1.4,
                  ),
                ),
              ),
              const SizedBox(height: 24),
              ElevatedButton.icon(
                onPressed: () {
                  Navigator.of(context).pop();
                  widget.onOpenEditDetails?.call();
                },
                icon: const Icon(Icons.edit_calendar_outlined, size: 16),
                label: const Text('Enable Perishable Tracking & Shelf Life'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).primaryColor,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ─── BRANCH SELECTOR & ADD BATCH BUTTON ────────────────────────────────────

  Widget _buildBranchSelectorAndAddButton(
    BuildContext context,
    IngredientModel ingredient,
    bool isDark,
  ) {
    final branchIds = widget.branchIds.isNotEmpty
        ? widget.branchIds
        : (widget.userScope.branchIds.isNotEmpty
            ? widget.userScope.branchIds
            : [_selectedBranchId]);

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
      child: Row(
        children: [
          Icon(Icons.storefront_outlined,
              size: 18, color: Theme.of(context).hintColor),
          const SizedBox(width: 8),
          Text(
            'Branch:',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).hintColor,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF2E3034) : const Color(0xFFF1F3F4),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Theme.of(context).dividerColor),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: branchIds.contains(_selectedBranchId)
                    ? _selectedBranchId
                    : (branchIds.isNotEmpty ? branchIds.first : _selectedBranchId),
                isDense: true,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                ),
                dropdownColor:
                    isDark ? const Color(0xFF2C2D30) : Colors.white,
                borderRadius: BorderRadius.circular(10),
                items: branchIds.map((bId) {
                  return DropdownMenuItem<String>(
                    value: bId,
                    child: Text(_formatBranchLabel(bId)),
                  );
                }).toList(),
                onChanged: (newBranch) {
                  if (newBranch != null && newBranch != _selectedBranchId) {
                    setState(() => _selectedBranchId = newBranch);
                  }
                },
              ),
            ),
          ),
          const Spacer(),
          ElevatedButton.icon(
            onPressed: _isActionBusy
                ? null
                : () => _openAddBatchModal(context, ingredient),
            icon: const Icon(Icons.add_circle_outline, size: 16),
            label: const Text('Receive / Add Batch',
                style: TextStyle(fontWeight: FontWeight.bold)),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.teal.shade700,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
              elevation: 0,
            ),
          ),
        ],
      ),
    );
  }

  // ─── KPI SUMMARY STRIP ─────────────────────────────────────────────────────

  Widget _buildKpiSummaryCards(
    BuildContext context,
    IngredientModel ingredient,
    double totalStock,
    PerishableBatchStats stats,
    bool isDark,
  ) {
    final valuation = totalStock * ingredient.costPerUnit;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < 650;
          return GridView.count(
            crossAxisCount: isNarrow ? 2 : 4,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: isNarrow ? 2.4 : 2.5,
            children: [
              _kpiCard(
                title: 'On-Hand Stock',
                value: UnitUtils.formatQuantity(totalStock, ingredient.unit),
                subtitle: 'Valued at ${CurrencyFormatter.format(valuation)}',
                color: Colors.blue.shade700,
                icon: Icons.inventory_2_outlined,
                isDark: isDark,
              ),
              _kpiCard(
                title: 'Usable (Fresh)',
                value: UnitUtils.formatQuantity(stats.usableQuantity, ingredient.unit),
                subtitle: 'Ready for prep/FEFO dispatch',
                color: Colors.green.shade600,
                icon: Icons.check_circle_outline,
                isDark: isDark,
              ),
              _kpiCard(
                title: 'Expiring Soon',
                value: UnitUtils.formatQuantity(stats.expiringSoonQuantity, ingredient.unit),
                subtitle: 'Expires within 3 days',
                color: Colors.orange.shade700,
                icon: Icons.alarm_outlined,
                isDark: isDark,
              ),
              _kpiCard(
                title: 'Expired Stock',
                value: UnitUtils.formatQuantity(stats.expiredQuantity, ingredient.unit),
                subtitle: stats.expiredQuantity > 0
                    ? 'Write-off recommended'
                    : 'No expired batches',
                color: stats.expiredQuantity > 0 ? Colors.red : Colors.grey.shade600,
                icon: Icons.error_outline,
                isDark: isDark,
                isUrgent: stats.expiredQuantity > 0,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _kpiCard({
    required String title,
    required String value,
    required String subtitle,
    required Color color,
    required IconData icon,
    required bool isDark,
    bool isUrgent = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: isUrgent
            ? Colors.red.withValues(alpha: 0.08)
            : (isDark ? const Color(0xFF2B2D31) : const Color(0xFFF8F9FA)),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isUrgent
              ? Colors.red.withValues(alpha: 0.35)
              : Theme.of(context).dividerColor,
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).hintColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: isUrgent ? Colors.red.shade700 : color,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 10,
                    color: Theme.of(context).hintColor.withValues(alpha: 0.8),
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

  // ─── BATCHES LIST (FEFO) ───────────────────────────────────────────────────

  Widget _buildBatchesList(
    BuildContext context,
    IngredientModel ingredient,
    List<Map<String, dynamic>> batches,
    bool isDark,
  ) {
    if (batches.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.layers_clear_outlined,
                  size: 48, color: Colors.grey.shade400),
              const SizedBox(height: 12),
              const Text(
                'No Active Batches Found',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              Text(
                'No tracked lots exist for this branch. Tap "Receive / Add Batch" to record an incoming lot.',
                style: TextStyle(fontSize: 13, color: Theme.of(context).hintColor),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
      itemCount: batches.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final batch = batches[index];
        return _buildBatchRowCard(context, ingredient, batch, isDark);
      },
    );
  }

  Widget _buildBatchRowCard(
    BuildContext context,
    IngredientModel ingredient,
    Map<String, dynamic> batch,
    bool isDark,
  ) {
    final batchId = (batch['batchId'] ?? 'Unknown').toString();
    final qty = _safeDouble(batch['quantity']);
    final unitCost = _safeDouble(batch['costPerUnit']) > 0
        ? _safeDouble(batch['costPerUnit'])
        : ingredient.costPerUnit;
    final totalVal = qty * unitCost;

    final expiryDate = _safeDate(batch['expiryDate']);
    final receivedAt = _safeDate(batch['receivedAt']);
    final sourceType = (batch['sourceType'] ?? 'manual').toString();
    final sourceId = batch['sourceId']?.toString();
    final auditLogs = batch['auditLog'] is List
        ? List<Map<String, dynamic>>.from(
            (batch['auditLog'] as List).whereType<Map<String, dynamic>>())
        : const <Map<String, dynamic>>[];

    // Expiry Status Analysis
    final now = TimeUtils.nowQatar();
    final isExpired = expiryDate != null && PerishableBatchUtils.isExpired(expiryDate, now: now);
    final daysToExpiry = expiryDate?.difference(now).inDays;
    final isExpiringSoon = !isExpired && daysToExpiry != null && daysToExpiry <= 3;
    final isUnknown = expiryDate == null;

    Color badgeBg;
    Color badgeFg;
    String statusText;
    IconData statusIcon;

    if (isUnknown) {
      badgeBg = Colors.grey.withValues(alpha: 0.12);
      badgeFg = Colors.grey.shade700;
      statusText = 'No Expiry Set';
      statusIcon = Icons.help_outline;
    } else if (isExpired) {
      badgeBg = Colors.red.withValues(alpha: 0.12);
      badgeFg = Colors.red.shade700;
      final daysAgo = now.difference(expiryDate).inDays;
      statusText = daysAgo == 0 ? 'Expired Today' : 'Expired $daysAgo d ago';
      statusIcon = Icons.error_outline;
    } else if (isExpiringSoon) {
      badgeBg = Colors.orange.withValues(alpha: 0.12);
      badgeFg = Colors.orange.shade800;
      statusText = daysToExpiry == 0
          ? 'Expires Today'
          : (daysToExpiry == 1 ? 'Expires Tomorrow' : 'Expires in $daysToExpiry days');
      statusIcon = Icons.alarm;
    } else {
      badgeBg = Colors.green.withValues(alpha: 0.12);
      badgeFg = Colors.green.shade700;
      statusText = 'Fresh (${daysToExpiry ?? 0}d left)';
      statusIcon = Icons.check_circle_outline;
    }

    final vendorBatchNumber =
        (batch['vendorBatchNumber'] ?? batch['lotNumber'])?.toString().trim();

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF282A2D) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isExpired
              ? Colors.red.withValues(alpha: 0.35)
              : (isExpiringSoon
                  ? Colors.orange.withValues(alpha: 0.3)
                  : Theme.of(context).dividerColor),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    // Batch / Lot Tag
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: isDark ? Colors.white10 : const Color(0xFFF1F3F4),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.qr_code_2_outlined,
                              size: 14, color: Theme.of(context).hintColor),
                          const SizedBox(width: 5),
                          Text(
                            batchId,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: Theme.of(context).textTheme.bodyLarge?.color,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (vendorBatchNumber != null && vendorBatchNumber.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.blue.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.blue.withValues(alpha: 0.3)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.inventory_2_outlined,
                                size: 13, color: Colors.blue.shade700),
                            const SizedBox(width: 4),
                            Text(
                              'Lot: $vendorBatchNumber',
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                                color: Colors.blue.shade700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    // Status Badge
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: badgeBg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: badgeFg.withValues(alpha: 0.25)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(statusIcon, size: 12, color: badgeFg),
                          const SizedBox(width: 4),
                          Text(
                            statusText,
                            style: TextStyle(
                              color: badgeFg,
                              fontWeight: FontWeight.w700,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              // Quantity & Total Value
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${qty.toStringAsFixed(2)} ${ingredient.unit}',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: isExpired ? Colors.red.shade600 : null,
                    ),
                  ),
                  Text(
                    CurrencyFormatter.format(totalVal),
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).hintColor,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.calendar_today_outlined,
                      size: 13, color: Theme.of(context).hintColor),
                  const SizedBox(width: 5),
                  Text(
                    expiryDate != null
                        ? 'Use by: ${DateFormat('dd MMM yyyy').format(expiryDate)}'
                        : 'Expiry: Unknown / Not Set',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: isExpired
                          ? Colors.red.shade700
                          : (isExpiringSoon ? Colors.orange.shade800 : null),
                    ),
                  ),
                ],
              ),
              if (receivedAt != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.local_shipping_outlined,
                        size: 13, color: Theme.of(context).hintColor),
                    const SizedBox(width: 5),
                    Text(
                      'Received: ${DateFormat('dd MMM yyyy').format(receivedAt)}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).hintColor,
                      ),
                    ),
                  ],
                ),
              Text(
                'Source: $sourceType${sourceId?.isNotEmpty == true ? " ($sourceId)" : ""}',
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).hintColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Action Buttons Row
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton.icon(
                    onPressed: _isActionBusy
                        ? null
                        : () => _openEditExpiryModal(
                              context,
                              ingredient: ingredient,
                              batchId: batchId,
                              currentExpiry: expiryDate,
                            ),
                    icon: const Icon(Icons.edit_calendar, size: 14),
                    label: Text(
                      isUnknown ? 'Set Expiry Date' : 'Edit Expiry Date',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      side: BorderSide(color: Theme.of(context).dividerColor),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: _isActionBusy
                        ? null
                        : () => _openWriteOffModal(
                              context,
                              ingredient: ingredient,
                              batchId: batchId,
                              maxQuantity: qty,
                              unitCost: unitCost,
                              isExpired: isExpired,
                            ),
                    icon: Icon(
                      Icons.delete_outline,
                      size: 14,
                      color: isExpired ? Colors.red.shade600 : Colors.orange.shade700,
                    ),
                    label: Text(
                      'Write-Off / Waste',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: isExpired ? Colors.red.shade700 : Colors.orange.shade800,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      side: BorderSide(
                        color: isExpired
                            ? Colors.red.withValues(alpha: 0.3)
                            : Colors.orange.withValues(alpha: 0.3),
                      ),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                ],
              ),
              if (auditLogs.isNotEmpty)
                TextButton.icon(
                  onPressed: () => _openAuditLogsModal(context, batchId, auditLogs),
                  icon: const Icon(Icons.history, size: 14),
                  label: Text(
                    '${auditLogs.length} Edit Log${auditLogs.length == 1 ? '' : 's'}',
                    style: const TextStyle(fontSize: 11),
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).hintColor,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  // ─── EDIT EXPIRY MODAL (HACCP AUDIT COMPLIANT) ─────────────────────────────

  void _openEditExpiryModal(
    BuildContext context, {
    required IngredientModel ingredient,
    required String batchId,
    required DateTime? currentExpiry,
  }) {
    DateTime selectedDate = currentExpiry ??
        TimeUtils.nowQatar().add(Duration(days: ingredient.shelfLifeDays ?? 7));

    String selectedReason = 'Data Entry Correction (Typo on receiving)';
    final reasonOptions = [
      'Data Entry Correction (Typo on receiving)',
      'Supplier / Manufacturer Extension',
      'Opened Package / Secondary Shelf Life',
      'Quality Inspection / Sensory Verification Passed',
      'Other (Specify in notes)',
    ];
    final notesController = TextEditingController();

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (modalCtx) {
        bool isSaving = false;
        return StatefulBuilder(
          builder: (context, setModalState) {
            final isDark = Theme.of(context).brightness == Brightness.dark;

            return AlertDialog(
              backgroundColor: isDark ? const Color(0xFF242528) : Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: [
                  Icon(Icons.edit_calendar_outlined,
                      color: Theme.of(context).primaryColor, size: 22),
                  const SizedBox(width: 10),
                  const Text('Update Expiry Date',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                ],
              ),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Batch: $batchId • ${ingredient.name}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).hintColor,
                      ),
                    ),
                    const SizedBox(height: 16),
                    // Current vs New Date
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: isDark
                            ? const Color(0xFF2E3034)
                            : const Color(0xFFF1F3F4),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('New Expiry Date:',
                                    style: TextStyle(
                                        fontSize: 11,
                                        color: Theme.of(context).hintColor)),
                                const SizedBox(height: 2),
                                Text(
                                  DateFormat('dd MMMM yyyy').format(selectedDate),
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          ElevatedButton.icon(
                            onPressed: isSaving
                                ? null
                                : () async {
                                    final picked = await showDatePicker(
                                      context: context,
                                      initialDate: selectedDate,
                                      firstDate: DateTime(2020),
                                      lastDate: DateTime(2035),
                                    );
                                    if (picked != null) {
                                      setModalState(() {
                                        selectedDate = DateTime(picked.year, picked.month, picked.day, 23, 59, 59, 999);
                                      });
                                    }
                                  },
                            icon: const Icon(Icons.calendar_month, size: 14),
                            label: const Text('Pick Date'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Theme.of(context).primaryColor,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    // Mandatory Audit Reason
                    Text(
                      'Reason for Expiry Change (Mandatory Audit):',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).hintColor,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 4),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Theme.of(context).dividerColor),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: selectedReason,
                          isExpanded: true,
                          style: TextStyle(
                            fontSize: 13,
                            color: Theme.of(context).textTheme.bodyLarge?.color,
                          ),
                          dropdownColor: isDark
                              ? const Color(0xFF2C2D30)
                              : Colors.white,
                          items: reasonOptions.map((r) {
                            return DropdownMenuItem(value: r, child: Text(r));
                          }).toList(),
                          onChanged: isSaving
                              ? null
                              : (v) {
                                  if (v != null) {
                                    setModalState(() => selectedReason = v);
                                  }
                                },
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Optional Notes
                    TextField(
                      controller: notesController,
                      enabled: !isSaving,
                      decoration: InputDecoration(
                        labelText: 'Additional Notes (Optional)',
                        labelStyle: const TextStyle(fontSize: 12),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8)),
                        isDense: true,
                        contentPadding: const EdgeInsets.all(12),
                      ),
                      style: const TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Audited by: $_currentActor',
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).hintColor.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: isSaving ? null : () => Navigator.of(modalCtx).pop(),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          setModalState(() => isSaving = true);
                          try {
                            await _executeExpiryUpdate(
                              ingredientId: ingredient.id,
                              branchId: _selectedBranchId,
                              batchId: batchId,
                              newDate: selectedDate,
                              reason: selectedReason,
                              notes: notesController.text.trim(),
                            );
                            if (modalCtx.mounted) {
                              Navigator.of(modalCtx).pop();
                            }
                          } catch (_) {
                            if (modalCtx.mounted) {
                              setModalState(() => isSaving = false);
                            }
                          }
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).primaryColor,
                    foregroundColor: Colors.white,
                  ),
                  child: isSaving
                      ? const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(width: 8),
                            Text('Saving…'),
                          ],
                        )
                      : const Text('Save Expiry Date'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _executeExpiryUpdate({
    required String ingredientId,
    required String branchId,
    required String batchId,
    required DateTime newDate,
    required String reason,
    required String notes,
  }) async {
    setState(() => _isActionBusy = true);
    try {
      await _ingredientService.updateBatchExpiryDate(
        ingredientId: ingredientId,
        branchId: branchId,
        batchId: batchId,
        newExpiryDate: newDate,
        reason: reason,
        notes: notes,
        recordedBy: _currentActor,
        recordedByName: widget.userScope.displayName,
        recordedByEmail: widget.userScope.userEmail,
        recordedByUid: widget.userScope.userIdentifier,
      );

      // Brief delay to allow Firestore stream to push updated document before clearing loading state
      await Future.delayed(const Duration(milliseconds: 1000));

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Updated expiry date for batch $batchId to ${DateFormat('dd MMM yyyy').format(newDate)}'),
            backgroundColor: Colors.green.shade700,
          ),
        );
      }
      widget.onIngredientUpdated?.call();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to update expiry date. Please try again.'),
            backgroundColor: Colors.red.shade700,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isActionBusy = false);
    }
  }

  // ─── WRITE OFF / WASTE MODAL ───────────────────────────────────────────────

  void _openWriteOffModal(
    BuildContext context, {
    required IngredientModel ingredient,
    required String batchId,
    required double maxQuantity,
    required double unitCost,
    required bool isExpired,
  }) {
    final initialQtyStr = maxQuantity < 0.1
        ? maxQuantity.toStringAsFixed(4).replaceAll(RegExp(r'\.?0+$'), '')
        : maxQuantity.toStringAsFixed(2);
    final qtyController = TextEditingController(text: initialQtyStr);
    String selectedReason =
        isExpired ? 'Expired / Past Use-By Date' : 'Spoiled / Degraded Quality';
    final reasonOptions = [
      'Expired / Past Use-By Date',
      'Spoiled / Degraded Quality',
      'Damaged Packaging / Contaminated',
      'Quality Inspection Failure',
      'Other Waste / Disposal',
    ];
    final notesController = TextEditingController();

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (modalCtx) {
        bool isSaving = false;
        return StatefulBuilder(
          builder: (context, setModalState) {
            final isDark = Theme.of(context).brightness == Brightness.dark;
            final enteredQty = double.tryParse(qtyController.text.trim()) ?? 0.0;
            final totalLoss = enteredQty * unitCost;

            return AlertDialog(
              backgroundColor: isDark ? const Color(0xFF242528) : Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: [
                  Icon(Icons.delete_outline,
                      color: Colors.red.shade600, size: 22),
                  const SizedBox(width: 10),
                  const Text('Write-Off / Waste Batch',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                ],
              ),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Batch: $batchId • ${ingredient.name}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).hintColor,
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: qtyController,
                      enabled: !isSaving,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        labelText: 'Disposal Quantity (${ingredient.unit})',
                        helperText: 'Available in lot: ${UnitUtils.formatQuantity(maxQuantity, ingredient.unit)}',
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8)),
                        isDense: true,
                        contentPadding: const EdgeInsets.all(12),
                      ),
                      onChanged: (_) => setModalState(() {}),
                    ),
                    const SizedBox(height: 14),
                    // Financial Loss Display
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.red.withValues(alpha: 0.2)),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Estimated Inventory Loss:',
                              style: TextStyle(fontSize: 12)),
                          Text(
                            CurrencyFormatter.format(totalLoss),
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: Colors.red.shade700,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Waste Reason:',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).hintColor,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 4),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Theme.of(context).dividerColor),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: selectedReason,
                          isExpanded: true,
                          style: TextStyle(
                            fontSize: 13,
                            color: Theme.of(context).textTheme.bodyLarge?.color,
                          ),
                          dropdownColor: isDark
                              ? const Color(0xFF2C2D30)
                              : Colors.white,
                          items: reasonOptions.map((r) {
                            return DropdownMenuItem(value: r, child: Text(r));
                          }).toList(),
                          onChanged: isSaving
                              ? null
                              : (v) {
                                  if (v != null) {
                                    setModalState(() => selectedReason = v);
                                  }
                                },
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: notesController,
                      enabled: !isSaving,
                      decoration: InputDecoration(
                        labelText: 'Disposal Notes',
                        labelStyle: const TextStyle(fontSize: 12),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8)),
                        isDense: true,
                        contentPadding: const EdgeInsets.all(12),
                      ),
                      style: const TextStyle(fontSize: 13),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: isSaving ? null : () => Navigator.of(modalCtx).pop(),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: enteredQty <= 0 ||
                          enteredQty > maxQuantity + 1e-6 ||
                          isSaving
                      ? null
                      : () async {
                          setModalState(() => isSaving = true);
                          try {
                            await _executeWriteOff(
                              ingredientId: ingredient.id,
                              branchId: _selectedBranchId,
                              batchId: batchId,
                              qty: min(enteredQty, maxQuantity),
                              reason: selectedReason,
                              notes: notesController.text.trim(),
                            );
                            if (modalCtx.mounted) {
                              Navigator.of(modalCtx).pop();
                            }
                          } catch (_) {
                            if (modalCtx.mounted) {
                              setModalState(() => isSaving = false);
                            }
                          }
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red.shade700,
                    foregroundColor: Colors.white,
                  ),
                  child: isSaving
                      ? const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(width: 8),
                            Text('Disposing…'),
                          ],
                        )
                      : const Text('Confirm Disposal'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _executeWriteOff({
    required String ingredientId,
    required String branchId,
    required String batchId,
    required double qty,
    required String reason,
    required String notes,
  }) async {
    setState(() => _isActionBusy = true);
    try {
      await _ingredientService.writeOffBatchFromIngredient(
        ingredientId: ingredientId,
        branchId: branchId,
        batchId: batchId,
        quantityToWriteOff: qty,
        reason: reason,
        notes: notes,
        recordedBy: _currentActor,
        recordedByName: widget.userScope.displayName,
        recordedByEmail: widget.userScope.userEmail,
        recordedByUid: widget.userScope.userIdentifier,
      );

      // Brief delay to allow Firestore stream to push updated document before clearing loading state
      await Future.delayed(const Duration(milliseconds: 1000));

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Written off ${qty.toStringAsFixed(2)} from batch $batchId'),
            backgroundColor: Colors.green.shade700,
          ),
        );
      }
      widget.onIngredientUpdated?.call();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to write off batch. Please try again.'),
            backgroundColor: Colors.red.shade700,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isActionBusy = false);
    }
  }

  // ─── ADD / RECEIVE BATCH MODAL ─────────────────────────────────────────────

  void _openAddBatchModal(BuildContext context, IngredientModel ingredient) {
    final now = TimeUtils.nowQatar();
    final suggestedBatchId =
        'LOT-${DateFormat('yyyyMMdd-HHmm').format(now)}';
    final batchIdController = TextEditingController(text: suggestedBatchId);
    final qtyController = TextEditingController();
    final costController =
        TextEditingController(text: ingredient.costPerUnit.toStringAsFixed(2));
    final sourceController = TextEditingController();
    final notesController = TextEditingController();

    bool isSaving = false;
    DateTime selectedExpiry = now.add(Duration(
        days: ingredient.shelfLifeDays != null && ingredient.shelfLifeDays! > 0
            ? ingredient.shelfLifeDays!
            : 7));

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (modalCtx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final isDark = Theme.of(context).brightness == Brightness.dark;

            return AlertDialog(
              backgroundColor: isDark ? const Color(0xFF242528) : Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: Row(
                children: [
                  Icon(Icons.add_box_outlined,
                      color: Colors.teal.shade700, size: 22),
                  const SizedBox(width: 10),
                  const Text('Receive / Add Batch',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                ],
              ),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Ingredient: ${ingredient.name} • Branch: ${_formatBranchLabel(_selectedBranchId)}',
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).hintColor,
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: batchIdController,
                        enabled: !isSaving,
                        decoration: InputDecoration(
                          labelText: 'Lot / Batch Number',
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                          isDense: true,
                          contentPadding: const EdgeInsets.all(12),
                        ),
                        style: const TextStyle(
                            fontFamily: 'monospace', fontSize: 13),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: qtyController,
                              enabled: !isSaving,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                      decimal: true),
                              decoration: InputDecoration(
                                labelText: 'Quantity (${ingredient.unit})',
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8)),
                                isDense: true,
                                contentPadding: const EdgeInsets.all(12),
                              ),
                              onChanged: (_) => setModalState(() {}),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: costController,
                              enabled: !isSaving,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                      decimal: true),
                              decoration: InputDecoration(
                                labelText: 'Cost / ${ingredient.unit} (QAR)',
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8)),
                                isDense: true,
                                contentPadding: const EdgeInsets.all(12),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      // Expiry Date Picker Container
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: isDark
                              ? const Color(0xFF2E3034)
                              : const Color(0xFFF1F3F4),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Expiry Date:',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: Theme.of(context).hintColor)),
                                  const SizedBox(height: 2),
                                  Text(
                                    DateFormat('dd MMMM yyyy')
                                        .format(selectedExpiry),
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            ElevatedButton.icon(
                              onPressed: isSaving
                                  ? null
                                  : () async {
                                      final picked = await showDatePicker(
                                        context: context,
                                        initialDate: selectedExpiry,
                                        firstDate: DateTime(2020),
                                        lastDate: DateTime(2035),
                                      );
                                      if (picked != null) {
                                        setModalState(() => selectedExpiry = DateTime(picked.year, picked.month, picked.day, 23, 59, 59, 999));
                                      }
                                    },
                              icon: const Icon(Icons.calendar_month, size: 14),
                              label: const Text('Pick Expiry'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.teal.shade700,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: sourceController,
                        enabled: !isSaving,
                        decoration: InputDecoration(
                          labelText: 'Source / Invoice / PO Reference (Optional)',
                          hintText: 'e.g. PO-2026-089 or Vendor Invoice #',
                          hintStyle: const TextStyle(fontSize: 12),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                          isDense: true,
                          contentPadding: const EdgeInsets.all(12),
                        ),
                        style: const TextStyle(fontSize: 13),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: notesController,
                        enabled: !isSaving,
                        decoration: InputDecoration(
                          labelText: 'Receiving Notes (Optional)',
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                          isDense: true,
                          contentPadding: const EdgeInsets.all(12),
                        ),
                        style: const TextStyle(fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: isSaving ? null : () => Navigator.of(modalCtx).pop(),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          final qty = double.tryParse(qtyController.text.trim()) ?? 0.0;
                          if (qty <= 0) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Please enter a valid quantity greater than zero.'),
                                backgroundColor: Colors.red,
                              ),
                            );
                            return;
                          }
                          final cost = double.tryParse(costController.text.trim()) ??
                              ingredient.costPerUnit;

                          setModalState(() => isSaving = true);
                          try {
                            await _executeAddBatch(
                              ingredientId: ingredient.id,
                              branchId: _selectedBranchId,
                              batchId: batchIdController.text.trim(),
                              quantity: qty,
                              expiryDate: selectedExpiry,
                              costPerUnit: cost,
                              sourceId: sourceController.text.trim(),
                              notes: notesController.text.trim(),
                            );
                            if (modalCtx.mounted) {
                              Navigator.of(modalCtx).pop();
                            }
                          } catch (_) {
                            if (modalCtx.mounted) {
                              setModalState(() => isSaving = false);
                            }
                          }
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.teal.shade700,
                    foregroundColor: Colors.white,
                  ),
                  child: isSaving
                      ? const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(width: 8),
                            Text('Receiving…'),
                          ],
                        )
                      : const Text('Add Batch'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _executeAddBatch({
    required String ingredientId,
    required String branchId,
    required String batchId,
    required double quantity,
    required DateTime expiryDate,
    required double costPerUnit,
    required String sourceId,
    required String notes,
  }) async {
    setState(() => _isActionBusy = true);
    try {
      await _ingredientService.addBatchToIngredient(
        ingredientId: ingredientId,
        branchId: branchId,
        batchId: batchId,
        quantity: quantity,
        expiryDate: expiryDate,
        costPerUnit: costPerUnit,
        sourceType: sourceId.isNotEmpty ? 'purchase_receiving' : 'manual_receiving',
        sourceId: sourceId.isNotEmpty ? sourceId : null,
        reason: 'Manual batch intake by $_currentActor',
        notes: notes,
        recordedBy: _currentActor,
        recordedByName: widget.userScope.displayName,
        recordedByEmail: widget.userScope.userEmail,
        recordedByUid: widget.userScope.userIdentifier,
      );

      // Brief delay to allow Firestore stream to push updated document before clearing loading state
      await Future.delayed(const Duration(milliseconds: 1000));

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Added batch $batchId (+${quantity.toStringAsFixed(2)})'),
            backgroundColor: Colors.green.shade700,
          ),
        );
      }
      widget.onIngredientUpdated?.call();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to add batch. Please try again.'),
            backgroundColor: Colors.red.shade700,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isActionBusy = false);
    }
  }

  // ─── AUDIT LOGS MODAL ──────────────────────────────────────────────────────

  void _openAuditLogsModal(
    BuildContext context,
    String batchId,
    List<Map<String, dynamic>> auditLogs,
  ) {
    showDialog<void>(
      context: context,
      builder: (modalCtx) {
        final isDark = Theme.of(context).brightness == Brightness.dark;

        return AlertDialog(
          backgroundColor: isDark ? const Color(0xFF242528) : Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              const Icon(Icons.history, size: 20),
              const SizedBox(width: 8),
              Text('Audit Trail — $batchId',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480, maxHeight: 400),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: auditLogs.length,
              separatorBuilder: (_, __) => const Divider(),
              itemBuilder: (context, idx) {
                final log = auditLogs[auditLogs.length - 1 - idx];
                final changedAt = _safeDate(log['changedAt']);
                final changedBy = log['changedBy']?.toString() ?? 'System';
                final reason = log['reason']?.toString() ?? 'No reason provided';
                final notes = log['notes']?.toString();
                final oldDate = _safeDate(log['oldExpiryDate']);
                final newDate = _safeDate(log['newExpiryDate']);

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            changedBy,
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                          if (changedAt != null)
                            Text(
                              DateFormat('dd MMM yyyy, HH:mm').format(changedAt),
                              style: TextStyle(
                                  fontSize: 11,
                                  color: Theme.of(context).hintColor),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Reason: $reason',
                        style: const TextStyle(fontSize: 12),
                      ),
                      if (notes?.isNotEmpty == true)
                        Text('Notes: $notes',
                            style: TextStyle(
                                fontSize: 11,
                                color: Theme.of(context).hintColor)),
                      const SizedBox(height: 4),
                      Text(
                        '${oldDate != null ? DateFormat('dd/MM/yy').format(oldDate) : "None"} → '
                        '${newDate != null ? DateFormat('dd/MM/yy').format(newDate) : "None"}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).primaryColor,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(modalCtx).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  // ─── FOOTER ────────────────────────────────────────────────────────────────

  Widget _buildFooter(BuildContext context, bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      color: isDark ? const Color(0xFF1E1F21) : const Color(0xFFF8F9FA),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(Icons.shield_outlined,
                  size: 14, color: Colors.green.shade700),
              const SizedBox(width: 6),
              Text(
                'FEFO & HACCP Compliant Inventory System',
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).hintColor,
                ),
              ),
            ],
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(),
            style: ElevatedButton.styleFrom(
              backgroundColor: isDark ? const Color(0xFF3C4043) : Colors.grey.shade200,
              foregroundColor: isDark ? Colors.white : Colors.black87,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Done', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  // ─── HELPERS ───────────────────────────────────────────────────────────────

  String _formatBranchLabel(String branchId) {
    if (branchId == 'main') return 'Main Branch';
    return branchId.replaceAll('_', ' ').toUpperCase();
  }

  Color _getCategoryColor(String cat) {
    switch (cat.toLowerCase()) {
      case 'produce':
        return Colors.green.shade600;
      case 'meat':
        return Colors.red.shade600;
      case 'dairy':
        return Colors.amber.shade700;
      case 'spices':
        return Colors.deepOrange.shade600;
      case 'beverages':
        return Colors.blue.shade600;
      case 'dry_goods':
        return Colors.brown.shade600;
      default:
        return Colors.purple.shade600;
    }
  }

  IconData _getCategoryIcon(String cat) {
    switch (cat.toLowerCase()) {
      case 'produce':
        return Icons.eco;
      case 'meat':
        return Icons.set_meal;
      case 'dairy':
        return Icons.egg_alt;
      case 'spices':
        return Icons.grain;
      case 'beverages':
        return Icons.local_cafe;
      case 'dry_goods':
        return Icons.inventory_2;
      default:
        return Icons.category;
    }
  }

  static double _safeDouble(dynamic val) {
    if (val is num) return val.toDouble();
    if (val is String) return double.tryParse(val.replaceAll(',', '').trim()) ?? 0.0;
    return 0.0;
  }

  static DateTime? _safeDate(dynamic val) {
    if (val is Timestamp) return val.toDate();
    if (val is DateTime) return val;
    if (val is String) return DateTime.tryParse(val);
    return null;
  }
}
