import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AccessDeniedWidget.dart';
import '../../Widgets/Permissions.dart';
import '../../main.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import 'CouponsScreen.dart';
import 'ComboMealsScreen.dart';
import 'PromoSalesScreen.dart';

class PromoSettingsScreen extends StatelessWidget {
  const PromoSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final userScope = context.watch<UserScopeService>();
    final features = context.watch<AppFeatureService>();
    final isDevAdmin = userScope.isDevAdmin;

    final canAccess = userScope.can(Permissions.canManagePromotions) ||
        userScope.can(Permissions.canManageCoupons);

    if (!canAccess) {
      return Scaffold(
        appBar: AppBar(title: const Text('Promotions & Deals')),
        body: const AccessDeniedWidget(
          permission: Permissions.canManagePromotions,
        ),
      );
    }

    final showCombos = const FeatureAccessRequirement(
      label: 'Combo Deals',
      anyOf: [FeatureKey('promotions', 'combo_meals')],
    ).allows(features, isDevAdmin: isDevAdmin);

    final showSales = const FeatureAccessRequirement(
      label: 'Promo Sales',
      anyOf: [FeatureKey('promotions', 'promo_sales')],
    ).allows(features, isDevAdmin: isDevAdmin);

    final showCoupons = const FeatureAccessRequirement(
      label: 'Coupons',
      anyOf: [FeatureKey('promotions', 'coupons')],
    ).allows(features, isDevAdmin: isDevAdmin);

    final cards = <Widget>[
      if (showCombos)
        _buildPromoOptionCard(
          context,
          icon: Icons.fastfood_rounded,
          iconColor: Colors.orange,
          title: 'Combo Meals',
          subtitle: 'Group items together for a discounted price.',
          destination: const ComboMealsScreen(),
        ),
      if (showSales)
        _buildPromoOptionCard(
          context,
          icon: Icons.campaign_rounded,
          iconColor: Colors.pink,
          title: 'Promo Sales',
          subtitle:
              'Run percentage or fixed amount discounts on items or categories.',
          destination: const PromoSalesScreen(),
        ),
      if (showCoupons)
        _buildPromoOptionCard(
          context,
          icon: Icons.card_giftcard_rounded,
          iconColor: Colors.teal,
          title: 'Coupon Codes',
          subtitle:
              'Create manual discount codes for customers to apply at checkout.',
          destination: const CouponManagementScreen(),
        ),
    ];

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: colorScheme.surface,
        centerTitle: true,
        iconTheme: IconThemeData(color: colorScheme.primary),
        title: Text(
          'Promotions & Deals',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: colorScheme.primary,
            fontSize: 24,
          ),
        ),
      ),
      body: cards.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.local_offer_outlined,
                      size: 48,
                      color: theme.hintColor,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'No promotion features enabled',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Enable promotion modules in Feature Control to manage offers here.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.hintColor,
                      ),
                    ),
                  ],
                ),
              ),
            )
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 800),
                child: ListView.separated(
                  padding: const EdgeInsets.all(24),
                  itemCount: cards.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 16),
                  itemBuilder: (_, index) => cards[index],
                ),
              ),
            ),
    );
  }

  Widget _buildPromoOptionCard(
    BuildContext context, {
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required Widget destination,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.dividerColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (context) => destination),
            );
          },
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Row(
              children: [
                Container(
                  width: 60,
                  height: 60,
                  decoration: BoxDecoration(
                    color: iconColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(icon, color: iconColor, size: 30),
                ),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: theme.textTheme.bodyLarge?.color,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 14,
                          color: theme.hintColor,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.arrow_forward_ios_rounded,
                    size: 16,
                    color: theme.hintColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
