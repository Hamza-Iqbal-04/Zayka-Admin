import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'AppErrorDialog.dart';
import 'BugReportDialog.dart';
import '../theme/app_theme_tokens.dart';
import '../utils/responsive_helper.dart';

/// An industry-grade Help Center dialog providing support contacts,
/// quick FAQs, system status, and a gateway to bug reporting.
class HelpCenterDialog extends StatelessWidget {
  final ScrollController? scrollController;

  const HelpCenterDialog({super.key, this.scrollController});

  /// Shows the dialog responsively (modal bottom sheet on mobile, dialog on desktop).
  static Future<void> show(BuildContext context) {
    final screenWidth = ResponsiveHelper.viewportSizeOf(context).width;
    if (screenWidth >= 800) {
      const dialogInset = EdgeInsets.symmetric(horizontal: 32, vertical: 20);
      return showDialog<void>(
        context: context,
        builder: (dialogContext) => Dialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          insetPadding: dialogInset,
          child: ConstrainedBox(
            constraints: ResponsiveHelper.dialogConstraints(
              dialogContext,
              maxWidth: 600,
              maxHeight: 800,
              insetPadding: dialogInset,
            ),
            child: const HelpCenterDialog(),
          ),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.9,
        maxChildSize: 0.95,
        minChildSize: 0.5,
        builder: (_, scrollController) => Container(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: HelpCenterDialog(scrollController: scrollController),
        ),
      ),
    );
  }

  Future<void> _launchUrl(String urlString, BuildContext context) async {
    final Uri url = Uri.parse(urlString);
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } else {
      if (context.mounted) {
        showAppErrorDialog(
          context,
          Exception('Could not launch $urlString'),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Column(
      children: [
        _buildHeader(theme, context),
        Expanded(
          child: ListView(
            controller: scrollController,
            padding: const EdgeInsets.all(24),
            children: [
              // Support Contacts
              _buildSectionTitle('Contact Support', theme),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: _buildContactCard(
                      context: context,
                      title: 'WhatsApp',
                      subtitle: 'Fastest response',
                      icon: Icons.chat_outlined,
                      color: const Color(0xFF25D366),
                      onTap: () =>
                          _launchUrl('https://wa.me/97400000000', context),
                      isDark: isDark,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _buildContactCard(
                      context: context,
                      title: 'Call Us',
                      subtitle: '+974 0000 0000',
                      icon: Icons.phone_outlined,
                      color: Theme.of(context).colorScheme.primary,
                      onTap: () => _launchUrl('tel:+97400000000', context),
                      isDark: isDark,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _buildContactCard(
                context: context,
                title: 'Email Support',
                subtitle: 'support@qore.app',
                icon: Icons.email_outlined,
                color: const Color(0xFFFFA726),
                onTap: () => _launchUrl('mailto:support@qore.app', context),
                isDark: isDark,
                isFullWidth: true,
              ),

              const SizedBox(height: 32),

              // Bug Reporting
              _buildSectionTitle('Having Issues?', theme),
              const SizedBox(height: 16),
              InkWell(
                onTap: () {
                  Navigator.pop(context); // Close help center
                  BugReportDialog.show(context); // Open bug report
                },
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFFEF5350), Color(0xFFD32F2F)],
                    ),
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFFD32F2F).withOpacity(0.3),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.2),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.bug_report_rounded,
                            color: Colors.white, size: 28),
                      ),
                      const SizedBox(width: 16),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Report a Bug',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            SizedBox(height: 4),
                            Text(
                              'Found a glitch? Let us know so we can fix it immediately.',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.arrow_forward_ios_rounded,
                          color: Colors.white70, size: 16),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 32),

              // FAQs
              _buildSectionTitle('Quick FAQs', theme),
              const SizedBox(height: 16),
              _buildFaqItem(
                context: context,
                question: 'How do I add new ingredients?',
                answer:
                    'Go to the Inventory dashboard and click "Stock-In". You can also create a Purchase Order from Procurement to track incoming stock from suppliers.',
                isDark: isDark,
              ),
              _buildFaqItem(
                context: context,
                question: 'How does Central Kitchen work?',
                answer:
                    'The Central Kitchen tab allows you to manage bulk recipes, fulfill supply requests from branches, and track large-scale production yields.',
                isDark: isDark,
              ),
              _buildFaqItem(
                context: context,
                question: 'Can I export my data?',
                answer:
                    'Yes! Look for the "Export Report" button at the top right of the Dashboard, Orders, or Inventory screens to download a PDF report.',
                isDark: isDark,
              ),

              const SizedBox(height: 32),

              // System Status & App Info
              _buildSectionTitle('System Info', theme),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.white.withOpacity(0.03)
                      : Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: isDark ? Colors.white12 : Colors.grey.shade200,
                  ),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.cloud_done_rounded,
                            color: Colors.green, size: 20),
                        const SizedBox(width: 12),
                        const Text('System Status'),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.green.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: const Text(
                            'All Operational',
                            style: TextStyle(
                                color: Colors.green,
                                fontSize: 12,
                                fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                    const Divider(height: 24),
                    Row(
                      children: [
                        Icon(Icons.info_outline_rounded,
                            color: theme.iconTheme.color, size: 20),
                        const SizedBox(width: 12),
                        const Text('App Version'),
                        const Spacer(),
                        Text(
                          'v1.0.0 (Production)',
                          style: TextStyle(
                              color: theme.textTheme.bodySmall?.color,
                              fontSize: 13),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildHeader(ThemeData theme, BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 20, 16, 16),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: theme.dividerColor),
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.help_center_rounded,
                color: colors.primary, size: 24),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Help Center',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: theme.textTheme.bodyLarge?.color,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'How can we help you today?',
                  style: TextStyle(
                    fontSize: 14,
                    color: theme.textTheme.bodySmall?.color,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(Icons.close_rounded, color: theme.iconTheme.color),
            style: IconButton.styleFrom(
              backgroundColor: theme.brightness == Brightness.dark
                  ? Colors.white.withOpacity(0.05)
                  : Colors.grey.shade100,
            ),
            tooltip: 'Close',
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String title, ThemeData theme) {
    return Text(
      title,
      style: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: theme.textTheme.bodyLarge?.color,
        letterSpacing: -0.5,
      ),
    );
  }

  Widget _buildContactCard({
    required BuildContext context,
    required String title,
    required String subtitle,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
    required bool isDark,
    bool isFullWidth = false,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color:
              isDark ? Colors.white.withOpacity(0.03) : color.withOpacity(0.05),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isDark ? Colors.white12 : color.withOpacity(0.2),
          ),
        ),
        child: isFullWidth
            ? Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: color.withOpacity(0.15),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(icon, color: color, size: 24),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 16),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: TextStyle(
                              color: isDark
                                  ? Colors.grey.shade400
                                  : Colors.grey.shade600,
                              fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.open_in_new_rounded,
                      color:
                          isDark ? Colors.grey.shade600 : Colors.grey.shade400,
                      size: 18),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: color.withOpacity(0.15),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(icon, color: color, size: 22),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    title,
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                        color: isDark
                            ? Colors.grey.shade400
                            : Colors.grey.shade600,
                        fontSize: 12),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildFaqItem({
    required BuildContext context,
    required String question,
    required String answer,
    required bool isDark,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withOpacity(0.03) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark ? Colors.white12 : Colors.grey.shade200,
        ),
      ),
      child: ExpansionTile(
        title: Text(
          question,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
        iconColor: Theme.of(context).colorScheme.primary,
        collapsedIconColor:
            isDark ? Colors.grey.shade500 : Colors.grey.shade400,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        collapsedShape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            answer,
            style: TextStyle(
              color: isDark ? Colors.grey.shade300 : Colors.grey.shade700,
              fontSize: 13,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}
