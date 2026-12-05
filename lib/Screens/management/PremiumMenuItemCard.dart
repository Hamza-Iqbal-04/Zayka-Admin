import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../main.dart'; // UserScopeService
import '../../Widgets/AppCachedImage.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/inventory/out_of_stock_resolver.dart';
import '../../utils/currency_formatter.dart';
import '../../Widgets/item_86_sheet.dart';

class PremiumMenuItemCard extends StatelessWidget {
  final QueryDocumentSnapshot item;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const PremiumMenuItemCard({
    super.key,
    required this.item,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final data = item.data() as Map<String, dynamic>;
    final imageUrl = data['imageUrl'] as String?;
    final name = (data['name'] ?? 'Unnamed Item').toString();
    final nameAr = (data['name_ar'] ?? data['nameAr'] ?? data['arabicName'] ?? '').toString();
    final description = (data['description'] ?? data['description_ar'] ?? data['descriptionAr'] ?? 'No description').toString();
    final price = (data['price'] as num?)?.toDouble() ?? 0.0;
    final discountedPrice = (data['discountedPrice'] as num?)?.toDouble();
    final discountExpiryTimestamp = data['discountExpiryDate'] as Timestamp?;
    final discountExpiryDate = discountExpiryTimestamp?.toDate();

    // Smart Reversion Logic: Check if discount is still valid
    final bool isDiscountValid = discountedPrice != null &&
        discountedPrice > 0 &&
        (discountExpiryDate == null ||
            DateTime.now().isBefore(discountExpiryDate));

    final bool hasDiscount = isDiscountValid;
    final isPopular = data['isPopular'] ?? false;
    final variants = data['variants'] as Map? ?? {};
    final tags = data['tags'] as Map? ?? {};

    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final selectedBranchId = branchFilter.selectedBranchId;
    final menuInventoryIntegrationEnabled = FeatureAccessMatrix
        .menuInventoryIntegration
        .allowsOperational(context.watch<AppFeatureService>());

    // ── Tier-aware OOS resolution ─────────────────────────────────────────
    // OutOfStockResolver is the single source of truth. When
    // ingredientTrackingEnabled is false (Basic / Intermediate tiers) it
    // suppresses ingredient-based OOS even if stale computed fields exist in
    // the Firestore document from a previous Elite-tier configuration.
    final oosReason = OutOfStockResolver.resolve(
      data,
      selectedBranchId: selectedBranchId,
      fallbackBranchIds: userScope.branchIds,
      ingredientTrackingEnabled: menuInventoryIntegrationEnabled,
    );
    final isOutOfStock = oosReason != OutOfStockReason.none;
    // Combine variant/tag count for a clean summary
    final int variantCount = variants.length;
    final int tagCount = tags.entries.where((e) => e.value == true).length;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withOpacity(0.25)
                : Colors.black.withOpacity(0.06),
            blurRadius: 32,
            spreadRadius: -4,
            offset: const Offset(0, 12),
          ),
        ],
        border: Border.all(color: glassBorder, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. IMAGE SECTION (Fixed Height)
          Stack(
            children: [
              Container(
                height: 160,
                width: double.infinity,
                color: Colors.grey[100],
                child: imageUrl != null && imageUrl.isNotEmpty
                    ? AppCachedImage(
                        imageUrl: imageUrl,
                        width: double.infinity,
                        height: 160,
                        fallbackIcon: Icons.fastfood_rounded,
                        fallbackColor: Colors.grey[400],
                        fallbackIconSize: 40,
                        backgroundColor: Colors.grey[100],
                      )
                    : _buildPlaceholder(context),
              ),
              // Overlays
              if (isPopular)
                Positioned(
                  top: 12,
                  left: 12,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.amber,
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: [
                        BoxShadow(color: Colors.black26, blurRadius: 4)
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: const [
                        Icon(Icons.star, size: 12, color: Colors.white),
                        SizedBox(width: 4),
                        Text('POPULAR',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                ),
              if (isOutOfStock)
                Positioned(
                  top: 12,
                  right: 12,
                  child: _OosBadge(reason: oosReason),
                ),
            ],
          ),

          // 2. CONTENT SECTION
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Title
                  Text(
                    name,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: Theme.of(context).textTheme.bodyLarge?.color,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (nameAr.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        nameAr,
                        style: TextStyle(
                          fontWeight: FontWeight.w400,
                          fontSize: 14,
                          color: Colors.grey[600],
                          fontFamily: 'NotoSansArabic',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: TextDirection.rtl,
                      ),
                    ),

                  const SizedBox(height: 8),

                  // Description
                  Text(
                    description,
                    style: TextStyle(
                        fontSize: 13, color: Colors.grey[600], height: 1.4),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),

                  const Spacer(),

                  // Meta Info (Tags/Variants)
                  if (variantCount > 0 || tagCount > 0)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (tagCount > 0)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: tags.entries
                                  .where((e) => e.value == true)
                                  .map((e) => Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: _getTagColor(e.key)
                                              .withOpacity(0.1),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          border: Border.all(
                                              color: _getTagColor(e.key)
                                                  .withOpacity(0.3)),
                                        ),
                                        child: Text(
                                          e.key,
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                            color: _getTagColor(e.key),
                                          ),
                                        ),
                                      ))
                                  .toList(),
                            ),
                          ),
                        if (variantCount > 0)
                          Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? Colors.white.withOpacity(0.06)
                                  : Colors.grey[100],
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '$variantCount Options',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: isDark
                                      ? Colors.white70
                                      : Colors.grey[700],
                                  fontWeight: FontWeight.w500),
                            ),
                          ),
                      ],
                    ),

                  // 2b. RECIPE & MARGIN METRICS
                  if (menuInventoryIntegrationEnabled) ...[
                    Builder(builder: (context) {
                      final dishCost = (data['dishCost'] as num?)?.toDouble();
                      final recipeId = (data['recipeId'] as String?)?.trim();
                      final hasRecipe = recipeId != null && recipeId.isNotEmpty;
                      final effectivePrice =
                          hasDiscount ? discountedPrice : price;
                      final double? margin = (dishCost != null && dishCost > 0 && effectivePrice > 0)
                          ? ((effectivePrice - dishCost) / effectivePrice) * 100
                          : null;

                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: isDark ? Colors.white.withOpacity(0.04) : Colors.grey[50],
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isDark ? Colors.white10 : Colors.grey.shade200,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              hasRecipe ? Icons.menu_book_rounded : Icons.menu_book_outlined,
                              size: 13,
                              color: hasRecipe ? Colors.green : Colors.grey,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              hasRecipe
                                  ? (dishCost != null && dishCost > 0
                                      ? 'Cost: ${CurrencyFormatter.format(dishCost)}'
                                      : 'Recipe Linked')
                                  : 'No Recipe',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: hasRecipe
                                    ? (isDark ? Colors.white70 : Colors.grey[800])
                                    : Colors.grey,
                              ),
                            ),
                            const Spacer(),
                            if (margin != null)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: (margin >= 60 ? Colors.green : Colors.orange).withOpacity(0.12),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  '${margin.toStringAsFixed(0)}% Margin',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: margin >= 60 ? Colors.green : Colors.orange,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    }),
                  ],

                  // 3. FOOTER (Price & Actions)
                  Row(
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (hasDiscount)
                            Text(
                              CurrencyFormatter.format(price),
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.grey,
                                decoration: TextDecoration.lineThrough,
                              ),
                            ),
                          Text(
                            CurrencyFormatter.format(
                                (hasDiscount ? discountedPrice : price)),
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: hasDiscount
                                  ? Colors.green
                                  : const Color(0xFF8AB4F8),
                            ),
                          ),
                        ],
                      ),
                      const Spacer(),
                      // Actions
                      Row(
                        children: [
                          _ActionButton(
                            icon: Icons.layers_clear_outlined,
                            color: Colors.orange,
                            onTap: () {
                              final effectiveBranch = selectedBranchId ??
                                  (userScope.branchIds.isNotEmpty
                                      ? userScope.branchIds.first
                                      : '');
                              showItem86Sheet(
                                context: context,
                                itemId: item.id,
                                itemData: data,
                                branchId: effectiveBranch,
                              );
                            },
                          ),
                          const SizedBox(width: 8),
                          _ActionButton(
                            icon: Icons.edit_outlined,
                            color: const Color(0xFF8AB4F8),
                            onTap: onEdit,
                          ),
                          const SizedBox(width: 8),
                          _ActionButton(
                            icon: Icons.delete_outline,
                            color: Colors.red,
                            onTap: onDelete,
                          ),
                        ],
                      )
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPlaceholder(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      color: isDark ? const Color(0xFF202124) : Colors.amber.shade50,
      child: Center(
        child: Icon(Icons.fastfood,
            color: isDark ? Colors.grey[600] : Colors.amber.shade200, size: 48),
      ),
    );
  }

  Color _getTagColor(String tag) {
    switch (tag) {
      case 'Healthy':
        return Colors.green;
      case 'Vegetarian':
        return Colors.teal;
      case 'Vegan':
        return Colors.green.shade700;
      case 'Spicy':
        return Colors.red;
      case 'Popular':
        return Colors.amber;
      default:
        return const Color(0xFF8AB4F8);
    }
  }
}

class _ActionButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  const _ActionButton(
      {required this.icon, required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, size: 18, color: color),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// _OosBadge
// ─────────────────────────────────────────────────────────────────────────────

/// Compact badge shown on top of a menu item card image when the item is OOS.
///
/// Colour coding:
/// - Orange  → manually marked out of stock by staff (all tiers)
/// - Red     → automatically out of stock due to ingredient shortage
///             (Elite / Custom tier only; never shown on Basic / Intermediate)
class _OosBadge extends StatelessWidget {
  final OutOfStockReason reason;

  const _OosBadge({required this.reason});

  @override
  Widget build(BuildContext context) {
    if (reason == OutOfStockReason.none) return const SizedBox.shrink();

    final isManual = reason == OutOfStockReason.manual;
    final badgeColor = isManual ? Colors.orange.shade700 : Colors.red;
    final label = isManual ? 'NO STOCK' : 'NO STOCK \u00b7 AUTO';
    final icon = isManual
        ? Icons.do_not_disturb_on_outlined
        : Icons.inventory_2_outlined;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: badgeColor),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: badgeColor,
              fontSize: 10,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}
