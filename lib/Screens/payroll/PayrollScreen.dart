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
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = screenWidth < 720;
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
                OutlinedButton.icon(
                  onPressed: () => _showPayrollHelp(context),
                  icon: const Icon(Icons.help_outline_rounded),
                  label: const Text('Payroll Guide'),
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
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = screenWidth < 720;
    final horizontalPadding = isCompact ? 16.0 : 32.0;
    return Container(
      width: double.infinity,
      margin: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF59E0B).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.3)),
      ),
      child: const Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: Color(0xFFD97706), size: 18),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'All Branches Selected. Operations and modifications are restricted; select a specific branch to make changes.',
              style: TextStyle(
                color: Color(0xFFB45309),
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
    final compact = MediaQuery.sizeOf(context).width < 720;

    return Padding(
      padding:
          EdgeInsets.fromLTRB(horizontalPadding, 16, horizontalPadding, 12),
      child: Row(
        children: [
          Expanded(
            child: QoreLargeTabControllerBar(
              controller: controller,
              labels: const ['Run', 'History', 'Rules'],
              icons: const [
                Icons.play_circle_outline_rounded,
                Icons.history_rounded,
                Icons.tune_rounded,
              ],
              compact: compact,
            ),
          ),
          const SizedBox(width: 12),
          Tooltip(
            message: 'Payroll guide',
            child: IconButton.filledTonal(
              onPressed: onHelp,
              icon: const Icon(Icons.help_outline_rounded),
              style: IconButton.styleFrom(
                backgroundColor: colors.primary.withValues(alpha: 0.10),
                foregroundColor: colors.primary,
                fixedSize: const Size(48, 48),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: colors.border),
                ),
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
