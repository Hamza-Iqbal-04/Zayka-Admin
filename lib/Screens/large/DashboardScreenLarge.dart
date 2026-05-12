import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:syncfusion_flutter_charts/charts.dart';
import '../../Widgets/OrderService.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/TimeUtils.dart';

import '../../constants.dart';
import '../../main.dart';
import '../../services/core/dashboard_theme_service.dart';
import '../../Widgets/BusinessPerformancePanel.dart';
import '../../services/inventory/inventory_service.dart';
import '../../Models/IngredientModel.dart';
import '../../Widgets/ai/morning_briefing_card.dart';
import '../../Widgets/ai/anomaly_alerts_banner.dart';
import '../../services/analytics/profit_loss_service.dart';
import '../../services/staff/staff_service.dart';
import '../management/StaffManagementScreen.dart';
import '../analytics/AnalyticsScreen.dart';
import '../../utils/currency_formatter.dart';
import '../../theme/app_theme_tokens.dart';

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

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final themeService = context.watch<DashboardThemeService>();
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final colors = context.appColors;

    // ✅ Premium Layout Box Config
    final bool isDark = themeService.isDarkMode;
    final Color cardBg = colors.surface;
    final Color glassBorder = colors.border;
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: colors.shadow,
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    // ✅ CONSOLIDATED STREAM: Single StreamProvider for today's orders
    // This replaces 3 separate Firestore listeners with 1, cutting read costs by ~66%
    final todayOrdersStream = _getTodayOrdersStream(context);

    return StreamProvider<QuerySnapshot<Map<String, dynamic>>?>.value(
      value: todayOrdersStream,
      initialData: null,
      child: Scaffold(
        backgroundColor:
            Colors.transparent, // ✅ Let MainScreen canvas show through
        body: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(32),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1400),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 1. AI Alerts & Briefing
                        _buildPremiumWrapper(
                            const AnomalyAlertsBanner(), premiumShadow, 24),
                        const SizedBox(height: 16),
                        _buildPremiumWrapper(
                            MorningBriefingCard(
                                branchIds: branchFilter
                                    .getFilterBranchIds(userScope.branchIds)),
                            premiumShadow,
                            24),
                        const SizedBox(height: 32),

                        // 2. Live Order Flow (Moved up as requested)
                        _buildChartSection(context, primary, isDark, cardBg,
                            glassBorder, premiumShadow),
                        const SizedBox(height: 40),

                        // 3. Grouped KPIs
                        _buildSectionTitle(
                            context, 'Key Performance Indicators', isDark),
                        const SizedBox(height: 16),
                        _buildKpiCardsRow(context, primary, isDark, cardBg,
                            glassBorder, premiumShadow),
                        const SizedBox(height: 40),

                        // 4. Business Performance & Tables
                        _buildPremiumWrapper(
                            BusinessPerformancePanel(
                              branchIds: branchFilter
                                  .getFilterBranchIds(userScope.branchIds),
                              primaryColor: primary,
                              surfaceColor: cardBg,
                              textColor: theme.textTheme.bodyLarge?.color ??
                                  Colors.black,
                            ),
                            premiumShadow,
                            24),
                        const SizedBox(height: 32),

                        _buildSectionTitle(context, 'Live Operations', isDark),
                        const SizedBox(height: 16),
                        _buildRecentOrdersTable(context, primary, isDark,
                            cardBg, glassBorder, premiumShadow),
                        const SizedBox(height: 40),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ✅ Wraps external components (like AI cards) to give them matching corner radii and shadows
  Widget _buildPremiumWrapper(
      Widget child, List<BoxShadow> shadow, double radius) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: shadow,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: child,
      ),
    );
  }

  Widget _buildSectionTitle(BuildContext context, String title, bool isDark) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w900,
          letterSpacing: -0.5,
          color: colors.textPrimary,
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // KPI CARDS ROW (Streamlined & Grouped)
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildKpiCardsRow(BuildContext context, Color primary, bool isDark,
      Color cardBg, Color glassBorder, List<BoxShadow> premiumShadow) {
    final ridersStream = _getActiveRidersStream(context);
    final ingredientsStream = _getIngredientsStream(context);
    final clockedInStream = _getClockedInStaffStream(context);
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);

    final ckTransfersStream = () {
      Query<Map<String, dynamic>> ckQuery = FirebaseFirestore.instance
          .collection(AppConstants.collectionStockTransfers);
      // ✅ BRANCH FILTER: Non-SuperAdmin users should only see their own transfers
      final filterIds = branchFilter.getFilterBranchIds(userScope.branchIds);
      if (filterIds.isNotEmpty && !userScope.isSuperAdmin) {
        if (filterIds.length == 1) {
          ckQuery = ckQuery.where('branchIds', arrayContains: filterIds.first);
        } else {
          ckQuery = ckQuery.where('branchIds',
              arrayContainsAny: filterIds.take(10).toList());
        }
      }
      return ckQuery.limit(100).snapshots();
    }();

    final now = TimeUtils.nowQatar();
    final pnlFuture = ProfitLossService().getPnLSnapshot(
        branchFilter.getFilterBranchIds(userScope.branchIds),
        TimeUtils.restaurantDateTime(now.year, now.month, 1),
        now);

    // ✅ CONSOLIDATED: Use the shared StreamProvider instead of creating a new listener
    return Builder(
      builder: (context) {
        final snap = context.watch<QuerySnapshot<Map<String, dynamic>>?>();
        final docs = snap?.docs ?? [];
        final isLoading = snap == null;

        final totalOrders = docs.length;
        final revenue =
            snap != null ? OrderService.calculateRevenue(docs) : 0.0;
        final pendingCount = docs.where((d) {
          final st = d.data()['status'] as String? ?? '';
          return st == AppConstants.statusPending || st == 'pending_payment';
        }).length;

        return LayoutBuilder(
          builder: (context, constraints) {
            final isMobile = constraints.maxWidth < 900;
            final columns = isMobile ? 2 : 5;
            final gap = 16.0;
            final cardWidth =
                (constraints.maxWidth - gap * (columns - 1)) / columns;

            Widget box(Widget child) =>
                SizedBox(width: cardWidth, child: child);

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── Group 1: Sales & Revenue ──
                Padding(
                  padding: const EdgeInsets.only(left: 8, bottom: 12),
                  child: Text('SALES & REVENUE',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: primary.withOpacity(0.6),
                          letterSpacing: 1.2)),
                ),
                Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    box(_PremiumKpiCard(
                      title: "Today's Revenue",
                      value:
                          isLoading ? '...' : CurrencyFormatter.format(revenue),
                      icon: Icons.attach_money_rounded,
                      color: Colors.green,
                      badge: isLoading ? null : 'Live',
                      onTap: () => onTabChange(2),
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                    )),
                    box(_PremiumKpiCard(
                      title: "Today's Orders",
                      value: isLoading ? '...' : totalOrders.toString(),
                      icon: Icons.shopping_bag_outlined,
                      color: Colors.blueAccent,
                      badge: isLoading
                          ? null
                          : (pendingCount > 0
                              ? '$pendingCount pending'
                              : 'All handled'),
                      onTap: () => onTabChange(2),
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                    )),
                    box(_PremiumKpiCard(
                      title: 'Pending Orders',
                      value: isLoading ? '...' : pendingCount.toString(),
                      icon: Icons.pending_actions_outlined,
                      color: Colors.orange,
                      badge: isLoading
                          ? null
                          : (pendingCount > 0 ? 'Action needed' : 'Up to date'),
                      onTap: () => onTabChange(2),
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                    )),
                    box(FutureBuilder<ProfitLossSnapshot>(
                      future: pnlFuture,
                      builder: (context, snap) {
                        final isPnlLoading =
                            snap.connectionState == ConnectionState.waiting;
                        final profit =
                            snap.hasData ? snap.data!.netProfit : 0.0;
                        return _PremiumKpiCard(
                          title: 'Net Profit (MTD)',
                          value: isPnlLoading
                              ? '...'
                              : CurrencyFormatter.format(profit),
                          icon: Icons.account_balance_wallet_outlined,
                          color: profit >= 0 ? Colors.teal : Colors.red,
                          badge: isPnlLoading ? null : 'This Month',
                          subtitle: isPnlLoading
                              ? null
                              : 'After COGS + QAR ${(snap.data!.totalOperatingExpenses + snap.data!.totalLabourCost).toStringAsFixed(0)} expenses',
                          onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (context) =>
                                      const AnalyticsScreen())),
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                        );
                      },
                    )),
                    box(FutureBuilder<ProfitLossSnapshot>(
                      future: pnlFuture,
                      builder: (context, snap) {
                        final isPnlLoading =
                            snap.connectionState == ConnectionState.waiting;
                        final fcPct =
                            snap.hasData ? snap.data!.foodCostPct : 0.0;
                        // A healthy food cost is typically 25% - 35%
                        final isHealthy = fcPct > 0 && fcPct <= 35;
                        return _PremiumKpiCard(
                          title: 'Food Cost (MTD)',
                          value: isPnlLoading
                              ? '...'
                              : '${fcPct.toStringAsFixed(1)}%',
                          icon: Icons.restaurant_menu_outlined,
                          color: isPnlLoading
                              ? Colors.grey
                              : (isHealthy ? Colors.teal : Colors.orange),
                          badge: isPnlLoading ? null : 'Cost of Goods',
                          onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (context) =>
                                      const AnalyticsScreen())),
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                        );
                      },
                    )),
                  ],
                ),

                const SizedBox(height: 24),

                // ── Group 2: Operations & Logistics ──
                Padding(
                  padding: const EdgeInsets.only(left: 8, bottom: 12),
                  child: Text('OPERATIONS & LOGISTICS',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: primary.withOpacity(0.6),
                          letterSpacing: 1.2)),
                ),
                Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    box(StreamBuilder<int>(
                      stream: clockedInStream,
                      builder: (context, snap) {
                        final count = snap.hasData ? snap.data! : 0;
                        return _PremiumKpiCard(
                          title: 'Clocked-In Staff',
                          value: !snap.hasData ? '...' : count.toString(),
                          icon: Icons.badge_outlined,
                          color: Colors.indigo,
                          badge: !snap.hasData ? null : 'On shift',
                          onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (context) =>
                                      const StaffManagementScreen())),
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                        );
                      },
                    )),
                    box(StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: ridersStream,
                      builder: (context, snap) {
                        final count = snap.hasData ? snap.data!.docs.length : 0;
                        return _PremiumKpiCard(
                          title: 'Active Riders',
                          value: !snap.hasData ? '...' : count.toString(),
                          icon: Icons.delivery_dining_outlined,
                          color: primary,
                          badge: !snap.hasData ? null : 'Online',
                          onTap: () => onTabChange(4),
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                        );
                      },
                    )),
                    box(StreamBuilder<List<IngredientModel>>(
                      stream: ingredientsStream,
                      builder: (context, snap) {
                        int count = 0;
                        if (snap.hasData) {
                          final effectiveBranchIds = branchFilter
                              .getFilterBranchIds(userScope.branchIds);
                          count = snap.data!
                              .where((ing) =>
                                  ing.isLowStockInAnyBranch(
                                      effectiveBranchIds) ||
                                  ing.isOutOfStockInAnyBranch(
                                      effectiveBranchIds))
                              .length;
                        }
                        return _PremiumKpiCard(
                          title: 'Low Stock Alerts',
                          value: !snap.hasData ? '...' : count.toString(),
                          icon: Icons.warning_amber_rounded,
                          color: count > 0 ? Colors.redAccent : Colors.grey,
                          badge: !snap.hasData ? null : 'Needs refill',
                          onTap: () => onTabChange(1),
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                        );
                      },
                    )),
                    box(StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: ckTransfersStream,
                      builder: (context, snap) {
                        final count = snap.hasData
                            ? snap.data!.docs
                                .where((doc) =>
                                    doc.data()['status'] ==
                                    AppConstants.transferStatusPending)
                                .length
                            : 0;
                        return _PremiumKpiCard(
                          title: 'Pending Transfers',
                          value: !snap.hasData ? '...' : count.toString(),
                          icon: Icons.factory_outlined,
                          color: Colors.brown,
                          badge: !snap.hasData ? null : 'Action needed',
                          onTap: () {},
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                        );
                      },
                    )),
                  ],
                ),
              ],
            );
          },
        );
      },
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // CHART SECTION (Live Order Flow)
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildChartSection(BuildContext context, Color primary, bool isDark,
      Color cardBg, Color glassBorder, List<BoxShadow> premiumShadow) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      padding: const EdgeInsets.all(32),
      // ✅ CONSOLIDATED: Uses shared StreamProvider instead of separate listener
      child: Builder(
        builder: (context) {
          final snapshot =
              context.watch<QuerySnapshot<Map<String, dynamic>>?>();
          List<_HourlyOrderData> hourlyData = [];
          double totalRevenue = 0;
          int totalOrders = 0;
          Map<int, int> hourlyCount = {};

          if (snapshot != null) {
            final docs = snapshot.docs;
            totalOrders = docs.length;
            totalRevenue = OrderService.calculateRevenue(docs);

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

            for (int h = 0; h < 24; h++) {
              final label = '${h.toString().padLeft(2, '0')}:00';
              hourlyData.add(_HourlyOrderData(
                label,
                hourlyRevenue[h] ?? 0,
                hourlyCount[h] ?? 0,
              ));
            }
          } else {
            for (int h = 0; h < 24; h++) {
              hourlyData.add(
                  _HourlyOrderData('${h.toString().padLeft(2, '0')}:00', 0, 0));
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
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.5,
                            color: Theme.of(context).textTheme.bodyLarge?.color,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Revenue flow over the current business day.',
                          style: TextStyle(
                            fontSize: 14,
                            color: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.color
                                ?.withOpacity(0.6),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        snapshot != null
                            ? CurrencyFormatter.format(totalRevenue)
                            : '...',
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w900,
                          color: Theme.of(context).textTheme.bodyLarge?.color,
                          letterSpacing: -0.5,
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
                            color: totalOrders > 0 ? primary : Colors.grey,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '$totalOrders orders today',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: totalOrders > 0 ? primary : Colors.grey,
                            ),
                          ),
                        ],
                      ),
                      if (totalOrders > 0 && peakHourCount > 0) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.orange.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: Colors.orange.withOpacity(0.3)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.local_fire_department_rounded,
                                  size: 14, color: Colors.orange[800]),
                              const SizedBox(width: 6),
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
              const SizedBox(height: 32),
              SizedBox(
                height: 240,
                child: SfCartesianChart(
                  plotAreaBorderWidth: 0,
                  margin: EdgeInsets.zero,
                  primaryXAxis: CategoryAxis(
                    labelStyle: TextStyle(
                      color: isDark ? Colors.white54 : Colors.black54,
                      fontSize: 11,
                    ),
                    majorGridLines: const MajorGridLines(width: 0),
                    axisLine: const AxisLine(width: 0),
                    majorTickLines: const MajorTickLines(size: 0),
                    interval: 4,
                  ),
                  primaryYAxis: NumericAxis(
                    labelStyle: TextStyle(
                      color: isDark ? Colors.white54 : Colors.black54,
                      fontSize: 11,
                    ),
                    majorGridLines: MajorGridLines(
                      width: 0.5,
                      color: isDark ? Colors.white10 : Colors.black12,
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
                    color: isDark ? const Color(0xFF2A2A2A) : Colors.black87,
                    textStyle: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.bold),
                    format: 'point.x\nQAR point.y',
                  ),
                  series: <CartesianSeries>[
                    SplineAreaSeries<_HourlyOrderData, String>(
                      dataSource: hourlyData,
                      xValueMapper: (data, _) => data.hour,
                      yValueMapper: (data, _) => data.revenue,
                      splineType: SplineType.monotonic,
                      color: primary.withOpacity(0.4),
                      borderColor: primary,
                      borderWidth: 3,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          primary.withOpacity(0.3),
                          primary.withOpacity(0.0),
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
  Widget _buildRecentOrdersTable(
      BuildContext context,
      Color primary,
      bool isDark,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      clipBehavior: Clip.antiAlias,
      // ✅ CONSOLIDATED: Uses shared StreamProvider instead of separate listener
      child: Builder(
        builder: (context) {
          final snapshot =
              context.watch<QuerySnapshot<Map<String, dynamic>>?>();
          if (snapshot == null) {
            return Padding(
              padding: const EdgeInsets.all(48),
              child: Center(
                child: CircularProgressIndicator(
                  valueColor: AlwaysStoppedAnimation(primary),
                ),
              ),
            );
          }

          final orders = snapshot.docs.take(8).toList();
          if (orders.isEmpty) {
            return Padding(
              padding: const EdgeInsets.all(48),
              child: Center(
                child: Column(
                  children: [
                    Icon(Icons.receipt_long_outlined,
                        size: 48, color: Theme.of(context).dividerColor),
                    const SizedBox(height: 12),
                    Text(
                      'No orders yet today',
                      style: TextStyle(
                        color: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.color
                            ?.withOpacity(0.6),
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
                  color: isDark
                      ? primary.withOpacity(0.05)
                      : const Color(0xFFF9FAFB),
                  border: Border(bottom: BorderSide(color: glassBorder)),
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                child: Row(
                  children: [
                    _tableHeader('ORDER', flex: 3, isDark: isDark),
                    _tableHeader('TYPE', flex: 2, isDark: isDark),
                    _tableHeader('STATUS', flex: 2, isDark: isDark),
                    _tableHeader('AMOUNT',
                        flex: 2, align: TextAlign.right, isDark: isDark),
                    _tableHeader('ACTION',
                        flex: 1, align: TextAlign.center, isDark: isDark),
                  ],
                ),
              ),
              // Table rows
              ...orders.map((doc) =>
                  _buildOrderRow(context, doc, primary, isDark, glassBorder)),
              // Footer
              Container(
                decoration: BoxDecoration(
                  color: isDark
                      ? primary.withOpacity(0.02)
                      : const Color(0xFFF9FAFB),
                  border: Border(top: BorderSide(color: glassBorder)),
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Showing ${orders.length} of ${snapshot.docs.length} orders',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.color
                            ?.withOpacity(0.6),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => onTabChange(2),
                      icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                      label: const Text('View All',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      style: TextButton.styleFrom(
                        foregroundColor: primary,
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

  Widget _tableHeader(String label,
      {int flex = 1, TextAlign align = TextAlign.left, required bool isDark}) {
    return Expanded(
      flex: flex,
      child: Text(
        label,
        textAlign: align,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: isDark ? Colors.white54 : Colors.black54,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  Widget _buildOrderRow(
      BuildContext context,
      QueryDocumentSnapshot<Map<String, dynamic>> doc,
      Color primary,
      bool isDark,
      Color glassBorder) {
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
        border: Border(bottom: BorderSide(color: glassBorder, width: 1)),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => onTabChange(2),
          hoverColor: primary.withOpacity(0.05),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Row(
                    children: [
                      Container(
                        height: 40,
                        width: 40,
                        decoration: BoxDecoration(
                          color: primary.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.receipt_long_rounded,
                          size: 20,
                          color: primary,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              displayNumber,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodyLarge
                                    ?.color,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              customer,
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.color
                                    ?.withOpacity(0.7),
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Row(
                    children: [
                      Icon(typeIcon,
                          size: 16,
                          color: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.color
                              ?.withOpacity(0.6)),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          _formatOrderType(orderType),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: Theme.of(context).textTheme.bodyLarge?.color,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: statusColor.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        AppConstants.getStatusDisplayText(status).toUpperCase(),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: statusColor,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    CurrencyFormatter.format(amount),
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: Theme.of(context).textTheme.bodyLarge?.color,
                    ),
                  ),
                ),
                Expanded(
                  flex: 1,
                  child: Center(
                    child: IconButton(
                      onPressed: () => onTabChange(2),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        color: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.color
                            ?.withOpacity(0.6),
                        size: 22,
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
// PREMIUM KPI CARD WIDGET (Clean White Box Style)
// ═══════════════════════════════════════════════════════════════════════════════
class _PremiumKpiCard extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;
  final Color color;
  final String? badge;
  final String? subtitle;
  final VoidCallback onTap;
  final bool isDark;
  final Color cardBg;
  final Color glassBorder;
  final List<BoxShadow> premiumShadow;

  const _PremiumKpiCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
    this.badge,
    this.subtitle,
    required this.onTap,
    required this.isDark,
    required this.cardBg,
    required this.glassBorder,
    required this.premiumShadow,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(24),
      child: Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: isDark
                ? const Color(0xFF3C4043).withOpacity(0.15)
                : color.withOpacity(0.15),
            width: 1,
          ),
          boxShadow: premiumShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    title.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                      color: isDark ? Colors.white70 : Colors.black54,
                    ),
                  ),
                ),
                Icon(
                  icon,
                  color: color.withOpacity(isDark ? 0.8 : 0.6),
                  size: 20,
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (subtitle != null) ...[
              Text(
                subtitle!,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white54 : Colors.black45,
                ),
              ),
              const SizedBox(height: 4),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w900,
                      color: isDark ? Colors.white : Colors.black87,
                      letterSpacing: -1.0,
                    ),
                  ),
                ),
                if (badge != null)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: color.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      badge!.toUpperCase(),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: color,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
