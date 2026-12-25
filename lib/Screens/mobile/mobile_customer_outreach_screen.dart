import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/Permissions.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../main.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../theme/app_theme_tokens.dart';

class MobileCustomerOutreachScreen extends StatelessWidget {
  const MobileCustomerOutreachScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final userScope = context.watch<UserScopeService>();
    final features = context.watch<AppFeatureService>();

    final canOutreach = userScope.isSuperAdmin ||
        userScope.isDevAdmin ||
        userScope.can(Permissions.canManageCustomerOutreach) ||
        userScope.can(Permissions.canManagePromotions);
    final featureEnabled = const FeatureAccessRequirement(
      label: 'Customer Outreach',
      anyOf: [FeatureKey('promotions', 'customer_outreach')],
    ).allowsOperational(features);

    if (!canOutreach || !featureEnabled) {
      return QoreMobileScaffold(
        child: ListView(
          padding: qoreMobileContentPadding,
          children: [
            const QoreMobileHeader(
              title: 'Customer Outreach',
              subtitle: 'Access restricted',
              icon: Icons.lock_person_outlined,
            ),
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: colors.border),
                boxShadow: colors.panelShadow(blur: 14, y: 5),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: colors.warning.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Icon(
                      Icons.lock_outline_rounded,
                      color: colors.warning,
                      size: 28,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    !featureEnabled
                        ? 'Customer Outreach is disabled'
                        : 'Permission required',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    !featureEnabled
                        ? 'This module is not enabled for your current workspace. Contact an administrator to enable Customer Outreach.'
                        : 'You do not have permission to access Customer Outreach or customer contact information. Contact an administrator to request access.',
                    style: TextStyle(
                      color: colors.textMuted,
                      fontSize: 13.5,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return QoreMobileScaffold(
      child: ListView(
        padding: qoreMobileContentPadding,
        children: [
          const QoreMobileHeader(
            title: 'Customer Outreach',
            subtitle: 'Use a tablet or desktop screen for outreach',
            icon: Icons.mark_email_unread_rounded,
          ),
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: colors.border),
              boxShadow: colors.panelShadow(blur: 14, y: 5),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Icon(Icons.tablet_mac_rounded,
                      color: colors.primary, size: 28),
                ),
                const SizedBox(height: 16),
                Text(
                  'Audience review and campaign sending are unavailable on phones.',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Open Customer Outreach on an iPad, tablet, laptop, or desktop to review customer audiences, inspect opt-out status, manage wallet points, and send campaigns safely without clipped controls or accidental bulk sends.',
                  style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 13.5,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
