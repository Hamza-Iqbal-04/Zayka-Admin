import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../theme/app_theme_tokens.dart';
import '../promotions/ComboMealsScreen.dart';
import '../promotions/CouponsScreen.dart';
import '../promotions/PromoSalesScreen.dart';

class MobilePromotionsHubScreen extends StatelessWidget {
  const MobilePromotionsHubScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final features = context.watch<AppFeatureService>();
    final items = <_PromotionHubItem>[
      if (const FeatureAccessRequirement(
        label: 'Combo Deals',
        anyOf: [FeatureKey('promotions', 'combo_meals')],
      ).allows(features, isDevAdmin: false))
        const _PromotionHubItem(
          title: 'Combo Deals',
          subtitle: 'Create meal bundles and grouped offers',
          icon: Icons.fastfood_rounded,
          color: Color(0xFF7C3AED),
          screen: ComboMealsScreen(),
        ),
      if (const FeatureAccessRequirement(
        label: 'Promo Sales',
        anyOf: [FeatureKey('promotions', 'promo_sales')],
      ).allows(features, isDevAdmin: false))
        const _PromotionHubItem(
          title: 'Promo Sales',
          subtitle: 'Timed discounts and sales campaigns',
          icon: Icons.campaign_rounded,
          color: Color(0xFFEA580C),
          screen: PromoSalesScreen(),
        ),
      if (const FeatureAccessRequirement(
        label: 'Coupons',
        anyOf: [FeatureKey('promotions', 'coupons')],
      ).allows(features, isDevAdmin: false))
        const _PromotionHubItem(
          title: 'Coupons',
          subtitle: 'Discount codes and coupon controls',
          icon: Icons.confirmation_number_rounded,
          color: Color(0xFF059669),
          screen: CouponManagementScreen(),
        ),
    ];

    return QoreMobileScaffold(
      child: items.isEmpty
          ? const QoreMobileAsyncState(
              title: 'Promotions are not enabled',
              message: 'Enabled promotion tools will appear here.',
              icon: Icons.local_offer_outlined,
            )
          : ListView(
              padding: qoreMobileContentPadding,
              children: [
                const QoreMobileHeader(
                  title: 'Promotions',
                  subtitle: 'Manage offers, combos, and coupons',
                  icon: Icons.local_offer_rounded,
                ),
                const SizedBox(height: 8),
                for (final item in items) _PromotionHubTile(item: item),
              ],
            ),
    );
  }
}

class _PromotionHubItem {
  const _PromotionHubItem({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.screen,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final Widget screen;
}

class _PromotionHubTile extends StatelessWidget {
  const _PromotionHubTile({required this.item});

  final _PromotionHubItem item;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: colors.surface,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => item.screen),
          ),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: colors.border),
              boxShadow: colors.panelShadow(blur: 14, y: 5),
            ),
            child: Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: item.color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(item.icon, color: item.color),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        item.subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyle(color: colors.textMuted, fontSize: 12.5),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: colors.textMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
