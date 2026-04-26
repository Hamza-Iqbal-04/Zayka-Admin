import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:syncfusion_flutter_charts/charts.dart';
import '../../Widgets/OrderService.dart';
import '../../Widgets/BranchFilterService.dart';

import '../../constants.dart';
import '../../main.dart';
import '../../services/DashboardThemeService.dart'; // ✅ Added for Dark/Light Theme
import '../../Widgets/ExportReportDialog.dart';
import '../../Widgets/BusinessPerformancePanel.dart';
import '../../services/inventory/InventoryService.dart';
import '../../Models/IngredientModel.dart';
import '../../services/pos/pos_register_service.dart';
import '../../Widgets/ai/morning_briefing_card.dart';
import '../../Widgets/ai/anomaly_alerts_banner.dart';
import '../../services/analytics/ProfitLossService.dart';
import '../../services/staff/staff_service.dart';
import '../management/StaffManagementScreen.dart';
import '../analytics/AnalyticsScreen.dart';
import '../../utils/currency_formatter.dart';

// ─── Theme Colors ───────────────────────────────────────────────────────────
class _DashColors {
  final bool isDark;
  final Color primaryColor;

  const _DashColors({required this.isDark, required this.primaryColor});

  Color get background =>
      isDark ? const Color(0xFF0A0A0A) : const Color(0xFFF5F4F8);
  Color get backgroundDark => background;
  Color get surfaceDark => isDark ? const Color(0xFF101010) : Colors.white;
  Color get surfaceElevated =>
      isDark ? const Color(0xFF181818) : const Color(0xFFF0EEF8);
  Color get primary => primaryColor;
  Color get primaryLight => primaryColor;
  Color get primarySubtle => primaryColor.withOpacity(isDark ? 0.18 : 0.10);
  Color get textPrimary =>
      isDark ? const Color(0xFFE8E6F0) : const Color(0xFF1A1A2E);
  Color get textSecondary =>
      isDark ? const Color(0xFF9E97AE) : const Color(0xFF6B7280);
  Color get borderSubtle =>
      isDark ? Colors.white.withOpacity(0.08) : Colors.black.withOpacity(0.07);
}

// ─── Chart Data Model ───────────────────────────────────────────────────────
class _HourlyOrderData {
  final String hour;
  final double revenue;
  final int orderCount;
  _HourlyOrderData(this.hour, this.revenue, this.orderCount);
}

class DashboardScreenLarge extends StatelessWidget {
  final Function(int) onTabChange;

  const DashboardScreenLarge({super.key, required this.onTabChange});

  // ─── Data Streams ───────────────────────────────────────────────────────
  Stream<QuerySnapshot<Map<String, dynamic>>> _getTodayOrdersStream(
      BuildContext context) {
    final userScope = Provider.of<UserScopeService>(context, listen: true);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: true);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    return OrderService().getTodayOrdersStream(
        userScope: userScope, filterBranchIds: filterBranchIds);
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> _getActiveRidersStream(
      BuildContext context) {
    final userScope = Provider.of<UserScopeService>(context, listen: true);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: true);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    return OrderService().getActiveRidersStream(
        userScope: userScope, filterBranchIds: filterBranchIds);
  }

  Stream<List<IngredientModel>> _getIngredientsStream(BuildContext context) {
    final userScope = Provider.of<UserScopeService>(context, listen: true);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: true);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    return InventoryService().streamIngredients(
      filterBranchIds.isEmpty ? userScope.branchIds : filterBranchIds,
      isSuperAdmin: userScope.isSuperAdmin,
    );
  }

  Stream<int> _getOpenRegistersStream(BuildContext context) {
    final userScope = Provider.of<UserScopeService>(context, listen: true);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: true);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    return PosRegisterService().streamOpenRegisterCount(
      filterBranchIds.isEmpty ? userScope.branchIds : filterBranchIds,
    );
  }

  Stream<int> _getClockedInStaffStream(BuildContext context) {
    final userScope = Provider.of<UserScopeService>(context, listen: true);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: true);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final selectedBranchId =
        branchFilter.selectedBranchId == BranchFilterService.allBranchesValue
            ? null
            : branchFilter.selectedBranchId;
    return StaffService().getClockedInTodayCount(
      selectedBranchId: selectedBranchId,
      branchIds:
          filterBranchIds.isEmpty ? userScope.branchIds : filterBranchIds,
    );
  }

  Stream<int> _getTodayShiftCountStream(BuildContext context) {
    final userScope = Provider.of<UserScopeService>(context, listen: true);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: true);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final selectedBranchId =
        branchFilter.selectedBranchId == BranchFilterService.allBranchesValue
            ? null
            : branchFilter.selectedBranchId;
    return StaffService().getTodayShiftCount(
      selectedBranchId: selectedBranchId,
      branchIds:
          filterBranchIds.isEmpty ? userScope.branchIds : filterBranchIds,
    );
  }

  /// Total staff who came in today (clocked in), including those who already
  /// clocked out — differs from [_getClockedInStaffStream].
  Stream<int> _getTotalAttendanceStream(BuildContext context) {
    final userScope = Provider.of<UserScopeService>(context, listen: true);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: true);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final selectedBranchId =
        branchFilter.selectedBranchId == BranchFilterService.allBranchesValue
            ? null
            : branchFilter.selectedBranchId;
    return StaffService().getTotalAttendanceToday(
      selectedBranchId: selectedBranchId,
      branchIds:
          filterBranchIds.isEmpty ? userScope.branchIds : filterBranchIds,
    );
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final themeService = context.watch<DashboardThemeService>();
    final isDark = themeService.isDarkMode;
    final primaryColor = Theme.of(context).colorScheme.primary;
    final dashColors = _DashColors(isDark: isDark, primaryColor: primaryColor);

    return Scaffold(
      backgroundColor: dashColors.background,
      body: Column(
        children: [
          // ─── Sticky Header ─────────────────────────────────────────
          _buildHeader(context, userScope, branchFilter, dashColors),
          // ─── Scrollable Content ────────────────────────────────────
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1400),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const AnomalyAlertsBanner(),
                      MorningBriefingCard(
                        branchIds: branchFilter
                            .getFilterBranchIds(userScope.branchIds),
                      ),
                      const SizedBox(height: 24),
                      _buildKpiCardsRow(context, dashColors),
                      const SizedBox(height: 32),
                      BusinessPerformancePanel(
                        branchIds: branchFilter
                            .getFilterBranchIds(userScope.branchIds),
                        primaryColor: dashColors.primary,
                        surfaceColor: dashColors.surfaceDark,
                        textColor: dashColors.textPrimary,
                      ),
                      const SizedBox(height: 32),
                      _buildChartSection(context, dashColors),
                      const SizedBox(height: 32),
                      _buildRecentOrdersTable(context, dashColors),
                      const SizedBox(height: 40),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // HEADER
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildHeader(BuildContext context, UserScopeService userScope,
      BranchFilterService branchFilter, _DashColors dashColors) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 20),
      decoration: BoxDecoration(
        color: dashColors.surfaceDark,
        border: Border(
          bottom: BorderSide(color: dashColors.borderSubtle, width: 1),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(dashColors.isDark ? 0.3 : 0.06),
            blurRadius: 12,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Left: Title
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Container(
                      width: 4,
                      height: 28,
                      decoration: BoxDecoration(
                        color: dashColors.primary,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      'Dashboard Overview',
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        color: dashColors.textPrimary,
                        letterSpacing: -0.5,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.only(left: 16),
                  child: Text(
                    'Track orders, riders, and revenue in real-time.',
                    style: TextStyle(
                      fontSize: 13,
                      color: dashColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // Export button
          _buildHeaderButton(
            icon: Icons.download_rounded,
            label: 'Export Report',
            onTap: () => ExportReportDialog.show(context),
            dashColors: dashColors,
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    required _DashColors dashColors,
  }) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: dashColors.surfaceElevated,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: dashColors.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: dashColors.primary),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  color: dashColors.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBranchChip(
      BuildContext context,
      BranchFilterService branchFilter,
      UserScopeService userScope,
      _DashColors dashColors) {
    return Container(
      height: 44, // Match sibling button heights
      decoration: BoxDecoration(
        color: dashColors.surfaceDark,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: dashColors.borderSubtle),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: branchFilter.selectedBranchId ??
              BranchFilterService.allBranchesValue,
          icon: Icon(Icons.storefront_outlined,
              size: 18, color: dashColors.textPrimary),
          dropdownColor: dashColors.surfaceDark,
          style: TextStyle(
            color: dashColors.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
          onChanged: (String? newValue) {
            if (newValue != null) {
              branchFilter.selectBranch(
                  newValue == BranchFilterService.allBranchesValue
                      ? null
                      : newValue);
            }
          },
          items: [
            DropdownMenuItem<String>(
              value: BranchFilterService.allBranchesValue,
              child: Text('All Branches',
                  style: TextStyle(color: dashColors.textPrimary)),
            ),
            ...userScope.branchIds
                .where((id) => id != BranchFilterService.allBranchesValue)
                .toSet()
                .map((id) {
              return DropdownMenuItem<String>(
                value: id,
                child: Text(branchFilter.getBranchName(id),
                    style: TextStyle(color: dashColors.textPrimary)),
              );
            }),
          ],
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // KPI CARDS ROW
  // ═══════════════════════════════════════════════════════════════════════════
  /// Builds exactly 12 KPI cards in a clean 3-row × 4-column grid.
  /// One StreamBuilder for today's orders feeds all 6 order-derived cards,
  /// and one FutureBuilder feeds both P&L cards — zero redundant listeners.
  Widget _buildKpiCardsRow(BuildContext context, _DashColors dashColors) {
    // ── Pre-initialize streams so they aren't recreated on every order update ──
    final ridersStream = _getActiveRidersStream(context);
    final registersStream = _getOpenRegistersStream(context);
    final ingredientsStream = _getIngredientsStream(context);
    final clockedInStream = _getClockedInStaffStream(context);
    final ckTransfersStream = FirebaseFirestore.instance
        .collection(AppConstants.collectionStockTransfers)
        .where('status', isEqualTo: AppConstants.transferStatusPending)
        .snapshots();

    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final pnlFuture = ProfitLossService().getPnLSnapshot(
        branchFilter.getFilterBranchIds(userScope.branchIds),
        DateTime(DateTime.now().year, DateTime.now().month, 1),
        DateTime.now());

    return StreamProvider<QuerySnapshot<Map<String, dynamic>>?>.value(
      value: _getTodayOrdersStream(context),
      initialData: null,
      child: Builder(
        builder: (context) {
          final snap = context.watch<QuerySnapshot<Map<String, dynamic>>?>();

          // Computed once, reused by all order-derived child cards
          final docs = snap?.docs ?? [];
          final isLoading = snap == null;

          final totalOrders = docs.length;
          final revenue =
              snap != null ? OrderService.calculateRevenue(docs) : 0.0;
          final avg = totalOrders > 0 ? revenue / totalOrders : 0.0;

          final pendingCount = docs.where((d) {
            final st = d.data()['status'] as String? ?? '';
            return st == AppConstants.statusPending || st == 'pending_payment';
          }).length;

          final kitchenCount = docs.where((d) {
            final st = d.data()['status'] as String? ?? '';
            return st.toLowerCase() ==
                AppConstants.statusPreparing.toLowerCase();
          }).length;

          final dineInCount = docs.where((d) {
            final data = d.data();
            final st = data['status'] as String? ?? '';
            final tp = data['Order_type'] as String? ?? '';
            final active = [
              AppConstants.statusPending,
              AppConstants.statusPreparing,
              AppConstants.statusPrepared,
              AppConstants.statusServed,
            ].contains(st);
            return tp.toLowerCase() == 'dine_in' && active;
          }).length;

          return LayoutBuilder(
            builder: (context, constraints) {
              final isMobile = constraints.maxWidth < 900;
              final columns = isMobile ? 2 : 4;
              final gap = 16.0;
              final cardWidth =
                  (constraints.maxWidth - gap * (columns - 1)) / columns;

              Widget box(Widget child) =>
                  SizedBox(width: cardWidth, child: child);

              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  // Card 1 — Today's Revenue
                  box(_KpiCard(
                    title: "Today's Revenue",
                    value:
                        isLoading ? '...' : CurrencyFormatter.format(revenue),
                    icon: Icons.attach_money_rounded,
                    iconColor: Colors.orangeAccent,
                    badge: isLoading ? null : 'Live',
                    badgeColor: Colors.orangeAccent,
                    onTap: () => onTabChange(2),
                    dashColors: dashColors,
                  )),
                  // Card 2 — Today's Orders
                  box(_KpiCard(
                    title: "Today's Orders",
                    value: isLoading ? '...' : totalOrders.toString(),
                    icon: Icons.shopping_bag_outlined,
                    iconColor: Colors.blueAccent,
                    badge: isLoading
                        ? null
                        : pendingCount > 0
                            ? '$pendingCount pending'
                            : 'All handled',
                    badgeColor:
                        pendingCount > 0 ? Colors.orange : Colors.blueAccent,
                    onTap: () => onTabChange(2),
                    dashColors: dashColors,
                  )),
                  // Card 3 — Avg. Order Value
                  box(_KpiCard(
                    title: 'Avg. Order Value',
                    value: isLoading ? '...' : CurrencyFormatter.format(avg),
                    icon: Icons.bar_chart_rounded,
                    iconColor: Colors.deepOrange,
                    badge: isLoading ? null : 'Today',
                    badgeColor: Colors.deepOrange,
                    onTap: () => onTabChange(2),
                    dashColors: dashColors,
                  )),
                  // Card 4 — Kitchen Orders
                  box(_KpiCard(
                    title: 'POS Orders',
                    value: isLoading ? '...' : kitchenCount.toString(),
                    icon: Icons.point_of_sale_outlined,
                    iconColor: Colors.deepOrange,
                    badge: isLoading ? null : 'Preparing',
                    badgeColor:
                        kitchenCount > 0 ? Colors.deepOrange : Colors.grey,
                    onTap: () => onTabChange(2),
                    dashColors: dashColors,
                  )),
                  // Card 5 — Active Dine-in
                  box(_KpiCard(
                    title: 'Active Dine-in',
                    value: isLoading ? '...' : dineInCount.toString(),
                    icon: Icons.table_restaurant_outlined,
                    iconColor: Colors.teal,
                    badge: isLoading ? null : 'Tables occupied',
                    badgeColor: dineInCount > 0 ? Colors.teal : Colors.grey,
                    onTap: () => onTabChange(2),
                    dashColors: dashColors,
                  )),
                  // Card 6 — Pending Orders
                  box(_KpiCard(
                    title: 'Pending Orders',
                    value: isLoading ? '...' : pendingCount.toString(),
                    icon: Icons.pending_actions_outlined,
                    iconColor: Colors.amber,
                    badge: isLoading
                        ? null
                        : pendingCount > 0
                            ? 'Action needed'
                            : 'Up to date',
                    badgeColor: pendingCount > 0 ? Colors.amber : Colors.green,
                    onTap: () => onTabChange(2),
                    dashColors: dashColors,
                  )),
                  // Card 7 — Active Riders
                  box(StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                    stream: ridersStream,
                    builder: (context, snap) {
                      final count = snap.hasData ? snap.data!.docs.length : 0;
                      final isRiderLoading = !snap.hasData;
                      return _KpiCard(
                        title: 'Active Riders',
                        value: isRiderLoading ? '...' : count.toString(),
                        icon: Icons.delivery_dining_outlined,
                        iconColor: Colors.green,
                        badge: isRiderLoading
                            ? null
                            : count > 0
                                ? 'Online'
                                : 'None active',
                        badgeColor: count > 0 ? Colors.green : Colors.orange,
                        onTap: () => onTabChange(4),
                        dashColors: dashColors,
                      );
                    },
                  )),
                  // Card 8 — Active Registers
                  box(StreamBuilder<int>(
                    stream: registersStream,
                    builder: (context, snap) {
                      final count = snap.hasData ? snap.data! : 0;
                      final isRegLoading = !snap.hasData;
                      return _KpiCard(
                        title: 'Active Registers',
                        value: isRegLoading ? '...' : count.toString(),
                        icon: Icons.point_of_sale_outlined,
                        iconColor: Colors.deepPurpleAccent,
                        badge: isRegLoading ? null : 'Open sessions',
                        badgeColor: count > 0 ? Colors.green : Colors.grey,
                        onTap: () {},
                        dashColors: dashColors,
                      );
                    },
                  )),
                  // Card 9 — Low Stock Alerts
                  box(StreamBuilder<List<IngredientModel>>(
                    stream: ingredientsStream,
                    builder: (context, snap) {
                      int count = 0;
                      if (snap.hasData) {
                        final uScope = context.read<UserScopeService>();
                        final bFilter = context.read<BranchFilterService>();
                        final effectiveBranchIds =
                            bFilter.getFilterBranchIds(uScope.branchIds);
                        count = snap.data!
                            .where((ing) =>
                                ing.isLowStockInAnyBranch(effectiveBranchIds) ||
                                ing.isOutOfStockInAnyBranch(effectiveBranchIds))
                            .length;
                      }
                      final isIngLoading = !snap.hasData;
                      return _KpiCard(
                        title: 'Low Stock Alerts',
                        value: isIngLoading ? '...' : count.toString(),
                        icon: Icons.warning_amber_rounded,
                        iconColor: Colors.redAccent,
                        badge: isIngLoading ? null : 'Needs refill',
                        badgeColor: count > 0 ? Colors.redAccent : Colors.grey,
                        onTap: () => onTabChange(1),
                        dashColors: dashColors,
                      );
                    },
                  )),
                  // Card 10 — Clocked In Staff
                  box(StreamBuilder<int>(
                    stream: clockedInStream,
                    builder: (context, snap) {
                      final count = snap.hasData ? snap.data! : 0;
                      final isStaffLoading = !snap.hasData;
                      return _KpiCard(
                        title: 'Clocked In Staff',
                        value: isStaffLoading ? '...' : count.toString(),
                        icon: Icons.badge_outlined,
                        iconColor: Colors.indigo,
                        badge: isStaffLoading ? null : 'On shift now',
                        badgeColor: count > 0 ? Colors.green : Colors.grey,
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) =>
                                  const StaffManagementScreen(),
                            ),
                          );
                        },
                        dashColors: dashColors,
                      );
                    },
                  )),
                  // Card 11 — Pending CK Transfers
                  box(StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                    stream: ckTransfersStream,
                    builder: (context, snap) {
                      final count = snap.hasData ? snap.data!.docs.length : 0;
                      final isCkLoading = !snap.hasData;
                      return _KpiCard(
                        title: 'Pending Transfers',
                        value: isCkLoading ? '...' : count.toString(),
                        icon: Icons.factory_outlined,
                        iconColor: Colors.deepPurpleAccent,
                        badge: isCkLoading
                            ? null
                            : count > 0
                                ? 'Needs action'
                                : 'All clear',
                        badgeColor: count > 0 ? Colors.orange : Colors.green,
                        onTap: () {},
                        dashColors: dashColors,
                      );
                    },
                  )),
                  // Card 12 — Net Profit (MTD)
                  box(FutureBuilder<ProfitLossSnapshot>(
                    future: pnlFuture,
                    builder: (context, snap) {
                      final isPnlLoading =
                          snap.connectionState == ConnectionState.waiting;
                      final profit = snap.hasData ? snap.data!.netProfit : 0.0;
                      return _KpiCard(
                        title: 'Net Profit',
                        value: isPnlLoading
                            ? '...'
                            : CurrencyFormatter.format(profit),
                        icon: Icons.account_balance_wallet_outlined,
                        iconColor: profit >= 0 ? Colors.green : Colors.red,
                        badge: isPnlLoading ? null : 'MTD',
                        badgeColor: profit >= 0 ? Colors.green : Colors.red,
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => const AnalyticsScreen(),
                            ),
                          );
                        },
                        dashColors: dashColors,
                      );
                    },
                  )),
                ],
              );
            },
          );
        },
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // CHART SECTION
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildChartSection(BuildContext context, _DashColors dashColors) {
    return Container(
      decoration: BoxDecoration(
        color: dashColors.surfaceDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: dashColors.borderSubtle),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.all(24),
      child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _getTodayOrdersStream(context),
        builder: (context, snapshot) {
          // Compute hourly data
          List<_HourlyOrderData> hourlyData = [];
          double totalRevenue = 0;
          int totalOrders = 0;
          Map<int, int> hourlyCount = {};

          if (snapshot.hasData) {
            final docs = snapshot.data!.docs;
            totalOrders = docs.length;
            totalRevenue = OrderService.calculateRevenue(docs);

            // Group by hour
            Map<int, double> hourlyRevenue = {};
            for (final doc in docs) {
              final data = doc.data();
              final timestamp = data['timestamp'] as Timestamp?;
              if (timestamp != null) {
                final hour = timestamp.toDate().hour;
                final amount = (data['totalAmount'] as num?)?.toDouble() ?? 0.0;
                hourlyRevenue[hour] = (hourlyRevenue[hour] ?? 0) + amount;
                hourlyCount[hour] = (hourlyCount[hour] ?? 0) + 1;
              }
            }

            // Fill 24 hours
            for (int h = 0; h < 24; h++) {
              final label = '${h.toString().padLeft(2, '0')}:00';
              hourlyData.add(_HourlyOrderData(
                label,
                hourlyRevenue[h] ?? 0,
                hourlyCount[h] ?? 0,
              ));
            }
          } else {
            // Empty chart placeholder
            for (int h = 0; h < 24; h++) {
              hourlyData.add(_HourlyOrderData(
                '${h.toString().padLeft(2, '0')}:00',
                0,
                0,
              ));
            }
          }

          int peakHour = 0;
          int peakHourCount = 0;
          for (int h = 0; h < 24; h++) {
            if ((hourlyCount[h] ?? 0) > peakHourCount) {
              peakHourCount = hourlyCount[h] ?? 0;
              peakHour = h;
            }
          }
          double peakPercentage =
              totalOrders > 0 ? (peakHourCount / totalOrders) * 100 : 0;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Chart header
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Live Order Flow',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: dashColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Revenue flow over the current business day.',
                          style: TextStyle(
                            fontSize: 13,
                            color: dashColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        snapshot.hasData
                            ? CurrencyFormatter.format(totalRevenue)
                            : '...',
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                          color: dashColors.textPrimary,
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            totalOrders > 0
                                ? Icons.trending_up_rounded
                                : Icons.trending_flat_rounded,
                            size: 16,
                            color: totalOrders > 0
                                ? dashColors.primaryLight
                                : dashColors.textSecondary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '$totalOrders orders today',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: totalOrders > 0
                                  ? dashColors.primaryLight
                                  : dashColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                      if (totalOrders > 0 && peakHourCount > 0) ...[
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                                color: Colors.orange.withValues(alpha: 0.3)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.local_fire_department_rounded,
                                  size: 14, color: Colors.orange[800]),
                              const SizedBox(width: 4),
                              Text(
                                'Peak: ${peakHour.toString().padLeft(2, '0')}:00 - ${(peakHour + 1).toString().padLeft(2, '0')}:00 (${peakPercentage.toStringAsFixed(1)}%)',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.orange[800],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 24),
              // Syncfusion Area Chart
              SizedBox(
                height: 220,
                child: SfCartesianChart(
                  plotAreaBorderWidth: 0,
                  margin: EdgeInsets.zero,
                  primaryXAxis: CategoryAxis(
                    labelStyle: TextStyle(
                      color: dashColors.textSecondary.withOpacity(0.6),
                      fontSize: 11,
                    ),
                    majorGridLines: const MajorGridLines(width: 0),
                    axisLine: const AxisLine(width: 0),
                    majorTickLines: const MajorTickLines(size: 0),
                    interval: 4, // Show every 4th label
                  ),
                  primaryYAxis: NumericAxis(
                    labelStyle: TextStyle(
                      color: dashColors.textSecondary.withOpacity(0.5),
                      fontSize: 10,
                    ),
                    majorGridLines: MajorGridLines(
                      width: 0.5,
                      color: Colors.white.withOpacity(0.05),
                      dashArray: const <double>[4, 4],
                    ),
                    axisLine: const AxisLine(width: 0),
                    majorTickLines: const MajorTickLines(size: 0),
                    numberFormat: NumberFormat.compactCurrency(
                      symbol: '',
                      decimalDigits: 0,
                    ),
                  ),
                  tooltipBehavior: TooltipBehavior(
                    enable: true,
                    color: dashColors.surfaceDark,
                    textStyle:
                        TextStyle(color: dashColors.textPrimary, fontSize: 12),
                    format: 'point.x\nQAR point.y',
                  ),
                  series: <CartesianSeries>[
                    SplineAreaSeries<_HourlyOrderData, String>(
                      dataSource: hourlyData,
                      xValueMapper: (data, _) => data.hour,
                      yValueMapper: (data, _) => data.revenue,
                      splineType: SplineType.monotonic,
                      color: dashColors.primary.withOpacity(0.6),
                      borderColor: dashColors.primaryLight,
                      borderWidth: 2.5,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          dashColors.primary.withOpacity(0.25),
                          dashColors.primary.withOpacity(0.0),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // RECENT ORDERS TABLE
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildRecentOrdersTable(BuildContext context, _DashColors dashColors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 16),
          child: Text(
            'Recent Orders',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: dashColors.textPrimary,
            ),
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: dashColors.surfaceDark,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: dashColors.borderSubtle),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.06),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _getTodayOrdersStream(context),
            builder: (context, snapshot) {
              if (!snapshot.hasData) {
                return Padding(
                  padding: const EdgeInsets.all(48),
                  child: Center(
                    child: CircularProgressIndicator(
                      valueColor:
                          AlwaysStoppedAnimation(dashColors.primaryLight),
                    ),
                  ),
                );
              }

              final orders = snapshot.data!.docs.take(8).toList();
              if (orders.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(48),
                  child: Center(
                    child: Column(
                      children: [
                        Icon(Icons.receipt_long_outlined,
                            size: 48,
                            color: dashColors.textSecondary.withOpacity(0.4)),
                        const SizedBox(height: 12),
                        Text(
                          'No orders yet today',
                          style: TextStyle(
                            color: dashColors.textSecondary,
                            fontSize: 15,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              return Column(
                children: [
                  // Table header
                  Container(
                    decoration: BoxDecoration(
                      color: dashColors.surfaceElevated,
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(16),
                        topRight: Radius.circular(16),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 14),
                    child: Row(
                      children: [
                        _tableHeader('ORDER', flex: 3, dashColors: dashColors),
                        _tableHeader('TYPE', flex: 2, dashColors: dashColors),
                        _tableHeader('STATUS', flex: 2, dashColors: dashColors),
                        _tableHeader('AMOUNT',
                            flex: 2,
                            align: TextAlign.right,
                            dashColors: dashColors),
                        _tableHeader('ACTION',
                            flex: 1,
                            align: TextAlign.center,
                            dashColors: dashColors),
                      ],
                    ),
                  ),
                  // Table rows
                  ...orders.map((doc) => _buildOrderRow(doc, dashColors)),
                  // Footer
                  Container(
                    decoration: BoxDecoration(
                      color: dashColors.surfaceElevated,
                      borderRadius: const BorderRadius.only(
                        bottomLeft: Radius.circular(16),
                        bottomRight: Radius.circular(16),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 14),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Showing ${orders.length} of ${snapshot.data!.docs.length} orders',
                          style: TextStyle(
                            fontSize: 13,
                            color: dashColors.textSecondary,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => onTabChange(2),
                          icon:
                              const Icon(Icons.arrow_forward_rounded, size: 16),
                          label: const Text('View All'),
                          style: TextButton.styleFrom(
                            foregroundColor: dashColors.primaryLight,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _tableHeader(String label,
      {int flex = 1,
      TextAlign align = TextAlign.left,
      required _DashColors dashColors}) {
    return Expanded(
      flex: flex,
      child: Text(
        label,
        textAlign: align,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: dashColors.textSecondary,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  Widget _buildOrderRow(
      QueryDocumentSnapshot<Map<String, dynamic>> doc, _DashColors dashColors) {
    final data = doc.data();
    final orderId = doc.id;
    final displayNumber =
        OrderNumberHelper.getDisplayNumber(data, orderId: orderId);
    final customer = data['customerName'] as String? ?? 'Guest';
    final status = data['status'] as String? ?? 'pending';
    final orderType = data['Order_type'] as String? ?? 'delivery';
    final amount = (data['totalAmount'] as num?)?.toDouble() ?? 0;

    final statusColor = _getStatusColor(status);
    final typeIcon = _getOrderTypeIcon(orderType);

    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: dashColors.borderSubtle, width: 1),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => onTabChange(2),
          hoverColor: dashColors.primarySubtle,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
            child: Row(
              children: [
                // Order info
                Expanded(
                  flex: 3,
                  child: Row(
                    children: [
                      Container(
                        height: 36,
                        width: 36,
                        decoration: BoxDecoration(
                          color: dashColors.primary.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.receipt_long_rounded,
                          size: 18,
                          color: dashColors.primaryLight,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              displayNumber,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                                color: dashColors.textPrimary,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              customer,
                              style: TextStyle(
                                fontSize: 12,
                                color: dashColors.textSecondary,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                // Type
                Expanded(
                  flex: 2,
                  child: Row(
                    children: [
                      Icon(typeIcon, size: 16, color: dashColors.textSecondary),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _formatOrderType(orderType),
                          style: TextStyle(
                            fontSize: 13,
                            color: dashColors.textSecondary,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                // Status
                Expanded(
                  flex: 2,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: statusColor.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: statusColor.withOpacity(0.25),
                        ),
                      ),
                      child: Text(
                        AppConstants.getStatusDisplayText(status),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ),
                ),
                // Amount
                Expanded(
                  flex: 2,
                  child: Text(
                    CurrencyFormatter.format(amount),
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                      color: dashColors.textPrimary,
                    ),
                  ),
                ),
                // Action
                Expanded(
                  flex: 1,
                  child: Center(
                    child: IconButton(
                      onPressed: () => onTabChange(2),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        color: dashColors.textSecondary,
                        size: 20,
                      ),
                      splashRadius: 20,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ─── Helpers ─────────────────────────────────────────────────────────────
  String _formatOrderType(String type) {
    switch (AppConstants.normalizeOrderType(type)) {
      case AppConstants.orderTypeDelivery:
        return 'Delivery';
      case AppConstants.orderTypeTakeaway:
        return 'Takeaway';
      case AppConstants.orderTypePickup:
        return 'Pick Up';
      case AppConstants.orderTypeDineIn:
        return 'Dine-in';
      default:
        return type.capitalize();
    }
  }

  IconData _getOrderTypeIcon(String type) {
    switch (AppConstants.normalizeOrderType(type)) {
      case AppConstants.orderTypeDelivery:
        return Icons.delivery_dining;
      case AppConstants.orderTypeTakeaway:
        return Icons.takeout_dining;
      case AppConstants.orderTypePickup:
        return Icons.store;
      case AppConstants.orderTypeDineIn:
        return Icons.restaurant;
      default:
        return Icons.receipt;
    }
  }

  Color _getStatusColor(String status) {
    switch (status.toLowerCase()) {
      case 'delivered':
      case 'completed':
      case 'paid':
      case 'collected':
        return Colors.green;
      case 'pending':
        return Colors.orange;
      case 'preparing':
        return Colors.blue;
      case 'prepared':
      case 'served':
        return Colors.teal;
      case 'cancelled':
      case 'refunded':
        return Colors.red;
      case 'needs_rider_assignment':
      case 'rider_assigned':
        return Colors.amber;
      case 'pickedup':
        return Colors.cyan;
      default:
        return Colors.grey;
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════════
// KPI CARD WIDGET
// ═══════════════════════════════════════════════════════════════════════════════
class _KpiCard extends StatefulWidget {
  final String title;
  final String value;
  final IconData icon;
  final Color iconColor;
  final String? badge;
  final Color badgeColor;
  final VoidCallback onTap;
  final _DashColors dashColors;

  const _KpiCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.iconColor,
    this.badge,
    required this.badgeColor,
    required this.onTap,
    required this.dashColors,
  });

  @override
  State<_KpiCard> createState() => _KpiCardState();
}

class _KpiCardState extends State<_KpiCard> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            color: widget.dashColors.surfaceDark,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _isHovered
                  ? widget.iconColor.withOpacity(0.35)
                  : widget.dashColors.borderSubtle,
            ),
            boxShadow: _isHovered
                ? [
                    BoxShadow(
                      color: widget.iconColor.withOpacity(0.12),
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ]
                : [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.05),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Stack(
              children: [
                // Left accent bar via Positioned (avoids stretch constraint crash)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: 4,
                    color: _isHovered
                        ? widget.iconColor
                        : widget.iconColor.withOpacity(0.5),
                  ),
                ),
                // Card content padded away from accent bar
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: widget.iconColor.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              widget.icon,
                              size: 19,
                              color: widget.iconColor,
                            ),
                          ),
                          const Spacer(),
                          if (widget.badge != null)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: widget.badgeColor.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: widget.badgeColor.withOpacity(0.2),
                                  width: 1,
                                ),
                              ),
                              child: Text(
                                widget.badge!,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: widget.badgeColor,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          widget.value,
                          style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            color: widget.dashColors.textPrimary,
                            letterSpacing: -0.5,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        widget.title,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: widget.dashColors.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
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
