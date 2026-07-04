import 'package:flutter/material.dart';
import '../../theme/app_theme_tokens.dart';

class TermsAndConditionsScreen extends StatelessWidget {
  const TermsAndConditionsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return Scaffold(
      backgroundColor: colors.pageBackground,
      appBar: AppBar(
        backgroundColor: colors.surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: colors.primary),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Terms & Conditions',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            color: colors.primary,
            fontSize: 21,
          ),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: colors.border),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
            child: Container(
              padding: const EdgeInsets.all(36),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: colors.border),
                boxShadow: colors.panelShadow(blur: 24),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: colors.primary.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(Icons.gavel_rounded,
                            color: colors.primary, size: 28),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Platform Agreement',
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontSize: 26,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Last updated: October 2023',
                              style: TextStyle(color: colors.textSecondary),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),
                  const Divider(),
                  const SizedBox(height: 24),
                  Text(
                    'ZAYKA PLATFORM AGREEMENT',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Welcome to Zayka Admin Console. By accessing or using our SaaS services, POS systems, KDS panels, and core database endpoints, you agree to be bound by these Terms of Service.\n\n'
                    '1. LICENSE GRANT & ACCESS\n'
                    'Subject to your compliance with these terms, IngridTech grants you a non-exclusive, non-transferable, revocable license to access and use the Zayka platform solely for managing restaurant operations, inventory, and sales billing. Any unauthorized reverse engineering, sharing of credentials, or scraping of system APIs is strictly prohibited.\n\n'
                    '2. DATA PRIVACY & ISOLATION\n'
                    'Zayka utilizes a hybrid tenant-isolation architecture. Each client database is sandbox-configured to enforce data security. You agree to maintain confidential access credentials. Zayka is not responsible for data leakages occurring due to credential theft on your localized POS/KDS devices.\n\n'
                    '3. ACCEPTABLE USE & LIMITATIONS\n'
                    'You agree not to bypass feature gates, inject malicious scripts into branch timing controls, or automate spam onboarding requests. Violation of this clause will lead to immediate cancellation of your SaaS subscription and suspension of project indexes.\n\n'
                    '4. INTELLECTUAL PROPERTY\n'
                    'All codebases, design systems, vector assets, and AI insights (Ask Qore) remain the exclusive intellectual property of IngridTech. Any modifications made by developers on the developer console remain subject to repository-level license constraints.\n\n'
                    '5. AMENDMENTS & NOTIFICATION\n'
                    'IngridTech reserves the right to modify these Terms at any time. Your continued use of the platform after updates have been pushed constitutes implicit acceptance of the revised conditions.',
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 15,
                      height: 1.6,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
