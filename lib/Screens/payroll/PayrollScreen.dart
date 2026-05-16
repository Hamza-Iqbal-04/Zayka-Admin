import 'package:flutter/material.dart';
import 'tabs/run_payroll_tab.dart';
import 'tabs/payroll_history_tab.dart';
import 'tabs/payroll_settings_tab.dart';
import '../../utils/responsive_helper.dart';
import '../../theme/app_theme_tokens.dart';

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
        content: Column(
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
    final primaryColor = colors.primary;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = screenWidth < 720;
    final horizontalPadding = isCompact ? 16.0 : 32.0;

    return Container(
      color: colors.pageBackground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header (Hidden on Desktop because MainScreen has its own AppBar) ──
          if (!ResponsiveHelper.isLargeWorkspace(context))
            _buildHeader(context, primaryColor),

          // ── Tab Bar ──────────────────────────────────────────────────────
          Container(
            margin: EdgeInsets.fromLTRB(
              horizontalPadding,
              isCompact ? 16 : 32,
              horizontalPadding,
              16,
            ),
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TabBar(
                    controller: _tabController,
                    isScrollable: isCompact,
                    indicator: BoxDecoration(
                      color: primaryColor,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    indicatorSize: TabBarIndicatorSize.tab,
                    labelColor: Colors.white,
                    unselectedLabelColor: colors.textMuted,
                    labelStyle: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        letterSpacing: 0),
                    unselectedLabelStyle: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        letterSpacing: 0),
                    dividerColor: Colors.transparent,
                    padding: const EdgeInsets.all(4),
                    tabs: const [
                      Tab(text: 'RUN PAYROLL'),
                      Tab(text: 'HISTORY & PAYSLIPS'),
                      Tab(text: 'RULES & SETTINGS'),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.help_outline, color: colors.textSecondary),
                  tooltip: 'Payroll Guide',
                  onPressed: () => _showPayrollHelp(context),
                ),
                const SizedBox(width: 8),
              ],
            ),
          ),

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

  Widget _buildHeader(BuildContext context, Color primaryColor) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = screenWidth < 720;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isCompact ? 16 : 32,
        isCompact ? 20 : 32,
        isCompact ? 16 : 32,
        isCompact ? 16 : 24,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'PAYROLL',
                  style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0,
                        fontSize: isCompact ? 28 : 36,
                        color: context.appColors.primary,
                      ),
                ),
                Text(
                  'Automated salary computation & history.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: context.appColors.textMuted,
                      fontWeight: FontWeight.w500),
                ),
              ],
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
