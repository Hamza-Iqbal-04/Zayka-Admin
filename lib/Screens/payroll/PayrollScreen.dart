// ignore_for_file: file_names
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/BranchFilterService.dart';
import 'tabs/run_payroll_tab.dart';
import 'tabs/payroll_history_tab.dart';
import 'tabs/payroll_settings_tab.dart';
import '../../utils/responsive_helper.dart';
import '../../theme/app_theme_tokens.dart';
import '../../Widgets/large_segmented_tabs.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';

class PayrollScreen extends StatefulWidget {
  const PayrollScreen({super.key});

  @override
  State<PayrollScreen> createState() => _PayrollScreenState();
}

class _PayrollScreenState extends State<PayrollScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _showPayrollHelp(BuildContext context) {
    final colors = context.appColors;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(children: [
          Icon(Icons.payments_rounded, color: colors.primary),
          const SizedBox(width: 8),
          Text('Payroll Guide',
              style: TextStyle(
                  fontWeight: FontWeight.bold, color: colors.textPrimary)),
        ]),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _HelpRow(
                  icon: Icons.play_circle_fill,
                  color: colors.success,
                  title: 'Run Payroll',
                  desc:
                      'Select a month, click "Run Payroll" to preview, then "Approve & Lock" to save.'),
              const SizedBox(height: 12),
              _HelpRow(
                  icon: Icons.history,
                  color: colors.info,
                  title: 'History & Payslips',
                  desc:
                      'Browse past runs, download individual payslips, or add manual bonuses / deductions.'),
              const SizedBox(height: 12),
              _HelpRow(
                  icon: Icons.settings,
                  color: colors.warning,
                  title: 'Rules & Settings',
                  desc:
                      'Configure working days, overtime rate, deduction policies, and minimum wage floor.'),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Got it')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final screenWidth = ResponsiveHelper.viewportSizeOf(context).width;
    final isCompact = screenWidth < 1100;
    final horizontalPadding = isCompact ? 16.0 : 32.0;
    final largeWorkspace = ResponsiveHelper.isLargeWorkspace(context);
    final branchFilter = context.watch<BranchFilterService>();

    return Container(
      color: colors.pageBackground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (largeWorkspace)
            _PayrollLargeTabStrip(
              controller: _tabController,
              onHelp: () => _showPayrollHelp(context),
              horizontalPadding: horizontalPadding,
            )
          else
            QoreMobileActionBar(
              actions: [
                OutlinedButton(
                  onPressed: () => _showPayrollHelp(context),
                  child: const Text('Payroll Guide'),
                ),
              ],
            ),

          if (!largeWorkspace)
            QoreMobileTabBar(
              controller: _tabController,
              isScrollable: true,
              margin: EdgeInsets.fromLTRB(
                horizontalPadding,
                isCompact ? 8 : 24,
                horizontalPadding,
                16,
              ),
              tabs: const [
                Tab(text: 'Run'),
                Tab(text: 'History'),
                Tab(text: 'Rules'),
              ],
            ),

          if (branchFilter.selectedBranchId == null)
            _buildAllBranchesAlert(context),

          // ── Tab Views ────────────────────────────────────────────────────
          Expanded(
            child: TabBarView(
              controller: _tabController,
              physics: largeWorkspace ? const NeverScrollableScrollPhysics() : null,
              children: const [
                RunPayrollTab(),
                PayrollHistoryTab(),
                PayrollSettingsTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAllBranchesAlert(BuildContext context) {
    final colors = context.appColors;
    final screenWidth = ResponsiveHelper.viewportSizeOf(context).width;
    final isCompact = screenWidth < 1100;
    final horizontalPadding = isCompact ? 16.0 : 32.0;
    return Container(
      width: double.infinity,
      margin: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: colors.warning.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: colors.warning, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'All Branches Selected. Operations and modifications are restricted; select a specific branch to make changes.',
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PayrollLargeTabStrip extends StatelessWidget {
  const _PayrollLargeTabStrip({
    required this.controller,
    required this.onHelp,
    required this.horizontalPadding,
  });

  final TabController controller;
  final VoidCallback onHelp;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final compact = ResponsiveHelper.viewportSizeOf(context).width < 1100;

    return Padding(
      padding:
          EdgeInsets.fromLTRB(horizontalPadding, 16, horizontalPadding, 12),
      child: Row(
        children: [
          Expanded(
            child: QoreLargeTabControllerBar(
              controller: controller,
              labels: const ['Run', 'History', 'Rules'],
              compact: compact,
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton(
            onPressed: onHelp,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              side: BorderSide(color: colors.border),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: Text(
              'Payroll Guide',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HelpRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String desc;

  const _HelpRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.desc,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 24),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: TextStyle(
                      fontWeight: FontWeight.bold, color: colors.textPrimary)),
              const SizedBox(height: 2),
              Text(desc,
                  style: TextStyle(fontSize: 13, color: colors.textMuted)),
            ],
          ),
        ),
      ],
    );
  }
}
