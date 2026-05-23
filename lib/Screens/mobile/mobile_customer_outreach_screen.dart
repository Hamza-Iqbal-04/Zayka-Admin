import 'package:flutter/material.dart';

import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../theme/app_theme_tokens.dart';

class MobileCustomerOutreachScreen extends StatelessWidget {
  const MobileCustomerOutreachScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return QoreMobileScaffold(
      child: ListView(
        padding: qoreMobileContentPadding,
        children: [
          const QoreMobileHeader(
            title: 'Customer Outreach',
            subtitle: 'Campaign setup is protected for phone-sized screens',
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
                  child: Icon(Icons.phone_iphone_rounded,
                      color: colors.primary, size: 28),
                ),
                const SizedBox(height: 16),
                Text(
                  'Audience review is phone-safe. Campaign building needs more room.',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Use an iPad, touch laptop, or desktop to build and send campaign messages. This prevents clipped media pickers, hidden recipient controls, and accidental bulk sends on small screens.',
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
