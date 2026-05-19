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
import '../../Widgets/AppErrorDialog.dart';
import '../../services/analytics/profit_loss_service.dart';
import '../../services/staff/staff_service.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../Widgets/Permissions.dart';
import '../../utils/currency_formatter.dart';
import '../../theme/app_theme_tokens.dart';

// ─── Chart Data Model ───────────────────────────────────────────────────────
class _HourlyOrderData {
  final String hour;
  final double revenue;
  final int orderCount;
  _HourlyOrderData(this.hour, this.revenue, this.orderCount);
}

class _DashboardOrderState {
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;
  final bool isLoading;
  final Object? error;

  const _DashboardOrderState({
    required this.docs,
    required this.isLoading,
    this.error,
  });

  factory _DashboardOrderState.fromSnapshot(
    AsyncSnapshot<List<QueryDocumentSnapshot<Map<String, dynamic>>>> snapshot,
  ) {
    if (snapshot.hasError) {
      return _DashboardOrderState(
        docs: const [],
        isLoading: false,
        error: snapshot.error,
      );
    }
    final data = snapshot.data;
    if (data == null) {
      return const _DashboardOrderState(docs: [], isLoading: true);
    }
    return _DashboardOrderState(docs: data, isLoading: false);
  }

  bool get hasError => error != null;
}

class _DashboardAccess {
  final bool aiInsights;
  final bool salesReport;
  final bool financeReport;
  final bool operationsReport;
  final bool attendance;
  final bool riders;
  final bool stockManagement;
  final bool centralKitchen;
  final bool orderHistory;

  const _DashboardAccess({
    required this.aiInsights,
    required this.salesReport,
    required this.financeReport,
    required this.operationsReport,
    required this.attendance,
    required this.riders,
    required this.stockManagement,
    required this.centralKitchen,
    required this.orderHistory,
  });

  factory _DashboardAccess.from(AppFeatureService features) {
    return _DashboardAccess(
      aiInsights: const FeatureAccessRequirement(
        label: 'AI Insights',
        anyOf: [FeatureKey('ai', 'ai_insights')],
      ).allowsOperational(features),
      salesReport: FeatureAccessMatrix.forTab(AppTab.reportSales)
          .allowsOperational(features),
      financeReport: FeatureAccessMatrix.forTab(AppTab.reportFinance)
          .allowsOperational(features),
      operationsReport: FeatureAccessMatrix.forTab(AppTab.reportOperations)
          .allowsOperational(features),
      attendance:
          FeatureAccessMatrix.forTab(AppTab.attendance).allowsOperational(features),
      riders: FeatureAccessMatrix.forTab(AppTab.riders).allowsOperational(features),
      stockManagement: FeatureAccessMatrix.requirementForRouteKey(
        'stock_management',
      ).allowsOperational(features),
      centralKitchen: FeatureAccessMatrix.forTab(AppTab.centralKitchen)
          .allowsOperational(features),
      orderHistory:
          FeatureAccessMatrix.forTab(AppTab.orders).allowsOperational(features),
    );
  }

  bool get hasKpis =>
      salesReport ||
      financeReport ||
      attendance ||
      riders ||
      stockManagement ||
      centralKitchen;

  bool get showBusinessPerformance =>
      salesReport || financeReport || operationsReport || stockManagement;

  bool get needsOrderStream =>
      salesReport || orderHistory || showBusinessPerformance;

  bool get hasAnyContent =>
      aiInsights || hasKpis || showBusinessPerformance || orderHistory;

  @override
  bool operator ==(Object other) {
    return other is _DashboardAccess &&
        other.aiInsights == aiInsights &&
        other.salesReport == salesReport &&
        other.financeReport == financeReport &&
        other.operationsReport == operationsReport &&
        other.attendance == attendance &&
        other.riders == riders &&
        other.stockManagement == stockManagement &&
        other.centralKitchen == centralKitchen &&
        other.orderHistory == orderHistory;
  }

  @override
  int get hashCode => Object.hash(
        aiInsights,
        salesReport,
        financeReport,
        operationsReport,
        attendance,
        riders,
        stockManagement,
        centralKitchen,
        orderHistory,
      );
}

class DashboardScreenLarge extends StatelessWidget {
  final AppTabNavigator onTabChange;

  const DashboardScreenLarge({super.key, required this.onTabChange});

  void _openDashboardTarget(BuildContext context, AppTab tab) {
    final features = context.read<AppFeatureService>();
    final requirement = FeatureAccessMatrix.requirementForDashboardTarget(tab);
    if (!requirement.allows(features, isDevAdmin: false)) {
      showAppErrorDialog(
        context,
        Exception(FeatureAccessMatrix.unavailableMessage(requirement)),
        title: 'Notice',
      );
      return;
    }
    onTabChange(tab, rememberDashboardReturn: true);
  }

  void _openClockedInStaff(BuildContext context, UserScopeService userScope) {
    final target = userScope.can(Permissions.canManageAttendance)
        ? AppTab.attendance
        : AppTab.staffManagement;
    _openDashboardTarget(context, target);
  }

  // ─── Data Streams ───────────────────────────────────────────────────────
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _getTodayOrdersStream(BuildContext context) {
    final userScope = Provider.of<UserScopeService>(context, listen: true);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: true);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    return OrderService().getTodayOrderDocsStream(
        userScope: userScope, filterBranchIds: filterBranchIds);
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _getActiveRidersStream(BuildContext context) {
    final userScope = Provider.of<UserScopeService>(context, listen: true);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: true);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    return OrderService().getActiveRiderDocsStream(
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

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _getPendingTransferDocsStream(
    List<String> branchIds,
    bool isSuperAdmin,
  ) {
    final base = FirebaseFirestore.instance
        .collection(AppConstants.collectionStockTransfers)
        .limit(100);
    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: base,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      operation: 'Dashboard pending stock transfers',
    ).map((snapshot) => snapshot.docs);
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final themeService = context.watch<DashboardThemeService>();
    final access = context.select<AppFeatureService, _DashboardAccess>(
      _DashboardAccess.from,
    );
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

    Widget buildScaffold(_DashboardOrderState orderState) {
        return Scaffold(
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
                          if (!access.hasAnyContent)
                            _buildTierEmptyState(context, primary, cardBg,
                                glassBorder, premiumShadow),
                          // 1. AI Alerts & Briefing
                          if (access.aiInsights) ...[
                            _buildPremiumWrapper(
                                const AnomalyAlertsBanner(), premiumShadow, 24),
                            const SizedBox(height: 16),
                            _buildPremiumWrapper(
                                MorningBriefingCard(
                                    branchIds: branchFilter.getFilterBranchIds(
                                        userScope.branchIds)),
                                premiumShadow,
                                24),
                            const SizedBox(height: 32),
                          ],

                          // 2. Live Order Flow (Moved up as requested)
                          if (access.salesReport) ...[
                            _buildChartSection(context, primary, isDark, cardBg,
                                glassBorder, premiumShadow, orderState),
                            const SizedBox(height: 40),
                          ],

                          // 3. Grouped KPIs
                          if (access.hasKpis) ...[
                            _buildSectionTitle(
                                context, 'Key Performance Indicators', isDark),
                            const SizedBox(height: 16),
                            _buildKpiCardsRow(
                                context,
                                primary,
                                isDark,
                                cardBg,
                                glassBorder,
                                premiumShadow,
                                orderState,
                                access),
                            const SizedBox(height: 40),
                          ],

                          // 4. Business Performance & Tables
                          if (access.showBusinessPerformance) ...[
                            _buildPremiumWrapper(
                              BusinessPerformancePanel(
                                branchIds: branchFilter
                                    .getFilterBranchIds(userScope.branchIds),
                                primaryColor: primary,
                                surfaceColor: cardBg,
                                textColor: theme.textTheme.bodyLarge?.color ??
                                    Colors.black,
                                ordersOverride: orderState.docs,
                                isOrdersLoading: orderState.isLoading,
                                ordersError: orderState.error,
                                showSalesStats: access.salesReport,
                                showInventoryAlerts:
                                    access.operationsReport ||
                                        access.stockManagement,
                                showMarginStats: access.financeReport,
                              ),
                              premiumShadow,
                              24,
                            ),
                            const SizedBox(height: 32),
                          ],

                          if (access.orderHistory) ...[
                            _buildSectionTitle(
                                context, 'Live Operations', isDark),
                            const SizedBox(height: 16),
                            _buildRecentOrdersTable(context, primary, isDark,
                                cardBg, glassBorder, premiumShadow, orderState),
                            const SizedBox(height: 40),
                          ],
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

    if (!access.needsOrderStream) {
      return buildScaffold(
        const _DashboardOrderState(docs: [], isLoading: false),
      );
    }

    final todayOrdersStream = _getTodayOrdersStream(context);

    return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
      stream: todayOrdersStream,
      builder: (context, orderSnapshot) {
        return buildScaffold(
          _DashboardOrderState.fromSnapshot(orderSnapshot),
        );
      },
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

  Widget _buildTierEmptyState(
    BuildContext context,
    Color primary,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(40),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: primary.withOpacity(0.1),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Icon(
              Icons.dashboard_customize_outlined,
              color: primary,
              size: 34,
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'Dashboard insights are not enabled for this tier',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
          ),
          const SizedBox(height: 8),
          Text(
            'Enable Sales, Finance, Operations, Attendance, Delivery, or Inventory reporting in App Control to show dashboard cards.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).hintColor,
                  height: 1.4,
                ),
          ),
        ],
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
  Widget _buildKpiCardsRow(
      BuildContext context,
      Color primary,
      bool isDark,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      _DashboardOrderState orderState,
      _DashboardAccess access) {
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final effectiveBranchIds = branchFilter.getFilterBranchIds(
      userScope.branchIds,
    );

    final ridersStream =
        access.riders ? _getActiveRidersStream(context) : null;
    final ingredientsStream =
        access.stockManagement ? _getIngredientsStream(context) : null;
    final clockedInStream =
        access.attendance ? _getClockedInStaffStream(context) : null;
    final ckTransfersStream = access.centralKitchen
        ? _getPendingTransferDocsStream(
            effectiveBranchIds,
            userScope.isSuperAdmin,
          )
        : null;

    final now = TimeUtils.nowQatar();
    final pnlFuture = access.financeReport
        ? ProfitLossService().getPnLSnapshot(
            effectiveBranchIds,
            TimeUtils.restaurantDateTime(now.year, now.month, 1),
            now,
          )
        : null;

    final docs = orderState.docs;
    final isLoading = orderState.isLoading;
    final hasOrderError = orderState.hasError;
    final totalOrders = docs.length;
    final revenue = hasOrderError ? 0.0 : _safeRevenue(docs);
    final pendingCount = hasOrderError
        ? 0
        : docs.where((d) {
            final st = (d.data()['status'] ?? '').toString();
            return st == AppConstants.statusPending || st == 'pending_payment';
          }).length;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isMobile = constraints.maxWidth < 900;
        final columns = isMobile ? 2 : 5;
        final gap = 16.0;
        final cardWidth =
            (constraints.maxWidth - gap * (columns - 1)) / columns;

        Widget box(Widget child) => SizedBox(width: cardWidth, child: child);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (access.salesReport || pnlFuture != null) ...[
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
                  if (access.salesReport) ...[
                    box(_PremiumKpiCard(
                      title: "Today's Revenue",
                      value: hasOrderError
                          ? '--'
                          : (isLoading
                              ? '...'
                              : CurrencyFormatter.format(revenue)),
                      icon: Icons.attach_money_rounded,
                      color: Colors.green,
                      badge: hasOrderError
                          ? 'Unavailable'
                          : (isLoading ? null : 'Live'),
                      onTap: access.orderHistory
                          ? () => _openDashboardTarget(context, AppTab.orders)
                          : null,
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                    )),
                    box(_PremiumKpiCard(
                      title: "Today's Orders",
                      value: hasOrderError
                          ? '--'
                          : (isLoading ? '...' : totalOrders.toString()),
                      icon: Icons.shopping_bag_outlined,
                      color: Colors.blueAccent,
                      badge: hasOrderError
                          ? 'Unavailable'
                          : isLoading
                              ? null
                              : (pendingCount > 0
                                  ? '$pendingCount pending'
                                  : 'All handled'),
                      onTap: access.orderHistory
                          ? () => _openDashboardTarget(context, AppTab.orders)
                          : null,
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                    )),
                    box(_PremiumKpiCard(
                      title: 'Pending Orders',
                      value: hasOrderError
                          ? '--'
                          : (isLoading ? '...' : pendingCount.toString()),
                      icon: Icons.pending_actions_outlined,
                      color: Colors.orange,
                      badge: hasOrderError
                          ? 'Unavailable'
                          : isLoading
                              ? null
                              : (pendingCount > 0
                                  ? 'Action needed'
                                  : 'Up to date'),
                      onTap: access.orderHistory
                          ? () => _openDashboardTarget(context, AppTab.orders)
                          : null,
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                    )),
                  ],
                  if (pnlFuture != null) ...[
                    box(FutureBuilder<ProfitLossSnapshot>(
                      future: pnlFuture,
                      builder: (context, snap) {
                        final isPnlLoading =
                            snap.connectionState == ConnectionState.waiting;
                        final data = snap.data;
                        final unavailable =
                            snap.hasError || (!isPnlLoading && data == null);
                        final profit = data?.netProfit ?? 0.0;
                        return _PremiumKpiCard(
                          title: 'Net Profit (MTD)',
                          value: unavailable
                              ? '--'
                              : (isPnlLoading
                                  ? '...'
                                  : CurrencyFormatter.format(profit)),
                          icon: Icons.account_balance_wallet_outlined,
                          color: unavailable
                              ? Colors.grey
                              : (profit >= 0 ? Colors.teal : Colors.red),
                          badge: unavailable
                              ? 'Unavailable'
                              : (isPnlLoading ? null : 'This Month'),
                          subtitle: isPnlLoading || data == null
                              ? null
                              : 'After COGS + QAR ${(data.totalOperatingExpenses + data.totalLabourCost).toStringAsFixed(0)} expenses',
                          onTap: () => _openDashboardTarget(
                              context, AppTab.reportFinance),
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
                        final data = snap.data;
                        final unavailable =
                            snap.hasError || (!isPnlLoading && data == null);
                        final fcPct = data?.foodCostPct ?? 0.0;
                        // A healthy food cost is typically 25% - 35%
                        final isHealthy = fcPct > 0 && fcPct <= 35;
                        return _PremiumKpiCard(
                          title: 'Food Cost (MTD)',
                          value: unavailable
                              ? '--'
                              : (isPnlLoading
                                  ? '...'
                                  : '${fcPct.toStringAsFixed(1)}%'),
                          icon: Icons.restaurant_menu_outlined,
                          color: isPnlLoading
                              ? Colors.grey
                              : unavailable
                                  ? Colors.grey
                                  : (isHealthy ? Colors.teal : Colors.orange),
                          badge: unavailable
                              ? 'Unavailable'
                              : (isPnlLoading ? null : 'Cost of Goods'),
                          onTap: () => _openDashboardTarget(
                              context, AppTab.reportFinance),
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                        );
                      },
                    )),
                  ],
                ],
              ),
              const SizedBox(height: 24),
            ],

            // ── Group 2: Operations & Logistics ──
            if (clockedInStream != null ||
                ridersStream != null ||
                ingredientsStream != null ||
                ckTransfersStream != null) ...[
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
                  if (clockedInStream != null)
                    box(StreamBuilder<int>(
                      stream: clockedInStream,
                      builder: (context, snap) {
                        final hasError = snap.hasError;
                        final count = snap.hasData ? (snap.data ?? 0) : 0;
                        return _PremiumKpiCard(
                          title: 'Clocked-In Staff',
                          value: hasError
                              ? '--'
                              : (!snap.hasData ? '...' : count.toString()),
                          icon: Icons.badge_outlined,
                          color: Colors.indigo,
                          badge: hasError
                              ? 'Unavailable'
                              : (!snap.hasData ? null : 'On shift'),
                          onTap: () => _openClockedInStaff(context, userScope),
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                        );
                      },
                    )),
                  if (ridersStream != null)
                    box(StreamBuilder<
                        List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
                      stream: ridersStream,
                      builder: (context, snap) {
                        final hasError = snap.hasError;
                        final count = snap.data?.length ?? 0;
                        return _PremiumKpiCard(
                          title: 'Active Riders',
                          value: hasError
                              ? '--'
                              : (!snap.hasData ? '...' : count.toString()),
                          icon: Icons.delivery_dining_outlined,
                          color: primary,
                          badge: hasError
                              ? 'Unavailable'
                              : (!snap.hasData ? null : 'Online'),
                          onTap: () =>
                              _openDashboardTarget(context, AppTab.riders),
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                        );
                      },
                    )),
                  if (ingredientsStream != null)
                    box(StreamBuilder<List<IngredientModel>>(
                      stream: ingredientsStream,
                      builder: (context, snap) {
                        final hasError = snap.hasError;
                        int count = 0;
                        if (snap.hasData && snap.data != null) {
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
                          value: hasError
                              ? '--'
                              : (!snap.hasData ? '...' : count.toString()),
                          icon: Icons.warning_amber_rounded,
                          color: count > 0 ? Colors.redAccent : Colors.grey,
                          badge: hasError
                              ? 'Unavailable'
                              : (!snap.hasData ? null : 'Needs refill'),
                          onTap: () =>
                              _openDashboardTarget(context, AppTab.inventory),
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                        );
                      },
                    )),
                  if (ckTransfersStream != null)
                    box(StreamBuilder<
                        List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
                      stream: ckTransfersStream,
                      builder: (context, snap) {
                        final hasError = snap.hasError;
                        final count = snap.hasData && snap.data != null
                            ? snap.data!
                                .where((doc) =>
                                    doc.data()['status'] ==
                                    AppConstants.transferStatusPending)
                                .length
                            : 0;
                        return _PremiumKpiCard(
                          title: 'Pending Transfers',
                          value: hasError
                              ? '--'
                              : (!snap.hasData ? '...' : count.toString()),
                          icon: Icons.factory_outlined,
                          color: Colors.brown,
                          badge: hasError
                              ? 'Unavailable'
                              : (!snap.hasData ? null : 'Action needed'),
                          onTap: () => _openDashboardTarget(
                              context, AppTab.centralKitchen),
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
          ],
        );
      },
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // CHART SECTION (Live Order Flow)
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildChartSection(
      BuildContext context,
      Color primary,
      bool isDark,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      _DashboardOrderState orderState) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      padding: const EdgeInsets.all(32),
      child: Builder(
        builder: (context) {
          final docs = orderState.docs;
          final hourlyData = <_HourlyOrderData>[];
          var totalRevenue = 0.0;
          var totalOrders = 0;
          final hourlyCount = <int, int>{};
          final hourlyRevenue = <int, double>{};

          if (!orderState.hasError && !orderState.isLoading) {
            totalOrders = docs.length;
            totalRevenue = _safeRevenue(docs);
            for (final doc in docs) {
              final data = doc.data();
              final timestamp = _dateValue(data['timestamp']);
              if (timestamp != null) {
                final hour = timestamp.hour;
                final amount = _doubleValue(data['totalAmount']);
                hourlyRevenue[hour] = (hourlyRevenue[hour] ?? 0) + amount;
                hourlyCount[hour] = (hourlyCount[hour] ?? 0) + 1;
              }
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

          var peakHour = 0;
          var peakHourCount = 0;
          for (int h = 0; h < 24; h++) {
            if ((hourlyCount[h] ?? 0) > peakHourCount) {
              peakHourCount = hourlyCount[h] ?? 0;
              peakHour = h;
            }
          }
          final peakPercentage =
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
                        orderState.hasError
                            ? '--'
                            : (orderState.isLoading
                                ? '...'
                                : CurrencyFormatter.format(totalRevenue)),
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
                            orderState.hasError
                                ? 'Orders unavailable'
                                : '$totalOrders orders today',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: totalOrders > 0 ? primary : Colors.grey,
                            ),
                          ),
                        ],
                      ),
                      if (orderState.hasError) ...[
                        const SizedBox(height: 10),
                        _DashboardInlineNotice(
                          text: 'Order flow could not refresh.',
                          color: Colors.orange,
                        ),
                      ],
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

  double _safeRevenue(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    try {
      return OrderService.calculateRevenue(docs);
    } catch (error) {
      debugPrint('Dashboard revenue calculation failed: $error');
      return 0;
    }
  }

  DateTime? _dateValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    if (value is num) {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt());
    }
    return DateTime.tryParse(value?.toString() ?? '');
  }

  double _doubleValue(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? 0;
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
      List<BoxShadow> premiumShadow,
      _DashboardOrderState orderState) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Builder(
        builder: (context) {
          if (orderState.isLoading) {
            return Padding(
              padding: const EdgeInsets.all(48),
              child: Center(
                child: CircularProgressIndicator(
                  valueColor: AlwaysStoppedAnimation(primary),
                ),
              ),
            );
          }

          if (orderState.hasError) {
            return Padding(
              padding: const EdgeInsets.all(48),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.cloud_off_rounded,
                        size: 48, color: Colors.orange.shade600),
                    const SizedBox(height: 12),
                    Text(
                      'Orders could not refresh',
                      style: TextStyle(
                        color: Theme.of(context).textTheme.bodyLarge?.color,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Please check the connection and try again.',
                      style: TextStyle(
                        color: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.color
                            ?.withOpacity(0.65),
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          final orders = orderState.docs.take(8).toList();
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
                      'Showing ${orders.length} of ${orderState.docs.length} orders',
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
                      onPressed: () =>
                          _openDashboardTarget(context, AppTab.orders),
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
          onTap: () => _openDashboardTarget(context, AppTab.orders),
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
                      onPressed: () =>
                          _openDashboardTarget(context, AppTab.orders),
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

class _DashboardInlineNotice extends StatelessWidget {
  final String text;
  final Color color;

  const _DashboardInlineNotice({
    required this.text,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.24)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.info_outline_rounded, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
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
  final VoidCallback? onTap;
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
    this.onTap,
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
