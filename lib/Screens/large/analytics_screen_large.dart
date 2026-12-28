import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:syncfusion_flutter_charts/charts.dart';
import 'package:file_picker/file_picker.dart';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart' as excel_lib;
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/CashFlowPanel.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../main.dart'; // UserScopeService
import '../../constants.dart';
import '../../services/analytics/profit_loss_service.dart';
import '../../services/promotions/discount_engine.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../services/staff/payroll_service.dart';
import '../../services/staff/hr_safety.dart';
import '../../utils/currency_formatter.dart';
import '../../Widgets/TimeUtils.dart';
import '../analytics/CashFlowFullScreen.dart';
import '../analytics/AnalyticsScreen.dart';
import '../../Widgets/ExportReportDialog.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';
import '../../Widgets/BusinessActivityLedger.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../services/analytics/analytics_cache_service.dart';

enum AnalyticsReportView { sales, finance, operations }

enum _AnalyticsReportTab {
  overview,
  channels,
  items,
  transactions,
  marketplace,
  costs,
  cashFlow,
  ledger,
  orders,
  leaders,
  attendance,
}

class AnalyticsScreenLarge extends StatefulWidget {
  final AnalyticsReportView reportView;

  const AnalyticsScreenLarge({
    super.key,
    this.reportView = AnalyticsReportView.sales,
  });

  @override
  State<AnalyticsScreenLarge> createState() => _AnalyticsScreenLargeState();
}

class _AnalyticsScreenLargeState extends State<AnalyticsScreenLarge> {
  DateTimeRange _dateRange = DateTimeRange(
    start: TimeUtils.operatingDayStartForCalendarDate(
      TimeUtils.nowQatar().subtract(const Duration(days: 6)),
    ),
    end: TimeUtils.operatingDayEndInclusiveForCalendarDate(
      TimeUtils.nowQatar(),
    ),
  );
  String _selectedPreset = '7d';
  String _orderTypeFilter = 'All';
  String _statusFilter = 'All';
  final Map<AnalyticsReportView, _AnalyticsReportTab> _selectedReportTabs = {};
  List<_ChartDataPoint> _importedGraphData = const [];
  String? _importedGraphTitle;
  String? _importedGraphSource;
  late Future<List<AggregatorConfig>> _aggregatorConfigsFuture;

  // Dependency tracking
  List<String> _effectiveBranchIds = [];
  bool _isSuperAdmin = false;
  String? _lastScopeSignature;

  // Memoized filtered orders & metrics to avoid re-computing inside build()
  List<QueryDocumentSnapshot<Map<String, dynamic>>>? _lastCachedOrdersRef;
  String _lastFilteredKey = '';
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _memoFilteredOrders =
      const [];
  List<QueryDocumentSnapshot>? _lastMetricsOrdersRef;
  String _lastMetricsKey = '';
  _OrderReportMetrics? _memoOrderMetrics;

  // Cached futures to prevent infinite refetches & freezes on scroll
  Future<List<QueryDocumentSnapshot>>? _attendanceFuture;
  String? _attendanceQueryKey;
  Future<ProfitLossSnapshot>? _pnlFuture;
  String? _pnlQueryKey;
  Future<HRAnalyticsSnapshot>? _hrFuture;
  String? _hrQueryKey;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _aggregatorConfigsFuture = AggregatorService().getConfigsOnce();
    
    // Restore inclusive display date range from cache (prevents +1 day creep on tab switch)
    final cache = context.read<AnalyticsCacheService>();
    final restoredDisplay = cache.cachedDisplayDateRange;
    if (restoredDisplay != null) {
      _dateRange = DateTimeRange(
        start: TimeUtils.operatingDayStartForCalendarDate(restoredDisplay.start),
        end: TimeUtils.operatingDayEndInclusiveForCalendarDate(restoredDisplay.end),
      );
      _selectedPreset = _inferPresetFromRange(_dateRange);
    } else if (cache.cachedDateRange != null) {
      final cachedStart = cache.cachedDateRange!.start;
      final cachedEnd = cache.cachedDateRange!.end;
      final inclusiveEnd = cachedEnd.isAfter(cachedStart)
          ? cachedEnd.subtract(const Duration(milliseconds: 1))
          : cachedStart;
      _dateRange = DateTimeRange(
        start: TimeUtils.operatingDayStartForCalendarDate(cachedStart),
        end: TimeUtils.operatingDayEndInclusiveForCalendarDate(inclusiveEnd),
      );
      _selectedPreset = _inferPresetFromRange(_dateRange);
    }

    if (AnalyticsScreen.autoShowExportDialog) {
      AnalyticsScreen.autoShowExportDialog = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showExportDialog();
      });
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();

    final nextBranches = branchFilter.getFilterBranchIds(userScope.branchIds);
    final sorted = List<String>.from(nextBranches)..sort();
    final signature = '${sorted.join('|')}::${userScope.isSuperAdmin}';
    final scopeChanged = _lastScopeSignature != signature;
    _effectiveBranchIds = nextBranches;
    _isSuperAdmin = userScope.isSuperAdmin;

    if (scopeChanged) {
      _lastScopeSignature = signature;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fetchData(force: false);
      });
    }
  }

  Future<void> _fetchData({bool force = false}) async {
    if (!mounted) return;

    if (force) {
      _attendanceFuture = null;
      _attendanceQueryKey = null;
      _pnlFuture = null;
      _pnlQueryKey = null;
      _hrFuture = null;
      _hrQueryKey = null;
      _lastFilteredKey = '';
      _lastMetricsKey = '';
      ProfitLossService.clearDishCostCache();
      _aggregatorConfigsFuture = AggregatorService().getConfigsOnce();
    }

    final queryStart =
        TimeUtils.operatingDayStartForCalendarDate(_dateRange.start);
    final queryEndExclusive =
        TimeUtils.operatingDayEndExclusiveForCalendarDate(_dateRange.end);
    final exactRange = DateTimeRange(start: queryStart, end: queryEndExclusive);

    await context.read<AnalyticsCacheService>().fetchOrders(
      dateRange: exactRange,
      displayDateRange: _dateRange,
      branchIds: _effectiveBranchIds,
      isSuperAdmin: _isSuperAdmin,
      forceRefresh: force,
    );
  }

  Future<void> _showExportDialog() async {
    await ExportReportDialog.show(
      context,
      initialDateRange: _dateRange,
    );
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final effectiveBranchIds = branchFilter.getFilterBranchIds(
      userScope.branchIds,
    );
    final sortedBranches = List<String>.from(effectiveBranchIds)..sort();
    final scopeSignature = '${sortedBranches.join('|')}::${userScope.isSuperAdmin}';
    if (_lastScopeSignature != scopeSignature) {
      _lastScopeSignature = scopeSignature;
      _effectiveBranchIds = effectiveBranchIds;
      _isSuperAdmin = userScope.isSuperAdmin;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fetchData(force: false);
      });
    }

    final cacheService = context.watch<AnalyticsCacheService>();
    final _ordersError = cacheService.error;
    final _isLoadingOrders = cacheService.isLoading;
    final _cachedOrders = cacheService.cachedOrders;

    final theme = Theme.of(context);
    final primaryColor = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;
    final colors = context.appColors;

    // ✅ Premium Design Tokens (Google Dark Mode Palette)
    final Color scaffoldBg = Colors.transparent; // Let parent handle background
    final Color cardBg = colors.surface;
    final Color innerBoxBg = colors.surfaceSubtle;
    final Color glassBorder = colors.border;
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: colors.shadow,
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      ),
    ];

    final Color chartLabelColor = colors.textMuted;
    final Color chartGridColor = glassBorder;
    final Color appText = colors.textPrimary;
    final Color appTextVariant = colors.textMuted;
    return Scaffold(
      backgroundColor: scaffoldBg,
      body: Builder(
        builder: (context) {
          if (_ordersError != null && _cachedOrders == null) {
            return LargeScreenErrorState(
              title: 'Report data could not load',
              message:
                  'Refresh Reports or choose a shorter date range. If it keeps failing, contact an admin.',
              source: 'AnalyticsScreenLarge.ordersFetch',
              error: _ordersError,
            );
          }

          final hasOrdersData = _cachedOrders != null;
          final filterKey =
              '$scopeSignature::${_dateRange.start.millisecondsSinceEpoch}_${_dateRange.end.millisecondsSinceEpoch}::$_orderTypeFilter::$_statusFilter';
          if (hasOrdersData &&
              (!identical(_lastCachedOrdersRef, _cachedOrders) ||
                  _lastFilteredKey != filterKey)) {
            _lastCachedOrdersRef = _cachedOrders;
            _lastFilteredKey = filterKey;
            _memoFilteredOrders = _cachedOrders.where((doc) {
              final data = _docData(doc);

              // 1. Branch Filter
              if (!_matchesBranchScope(
                data,
                effectiveBranchIds,
                userScope.isSuperAdmin,
              )) {
                return false;
              }

              // 2. Exact Date Range Filter
              final ts = _orderTimestamp(data);
              if (ts != null) {
                if (ts.isBefore(_dateRange.start) ||
                    ts.isAfter(_dateRange.end)) {
                  return false;
                }
              }

              // 3. Order Type Filter
              if (_orderTypeFilter != 'All') {
                final rawDocType = (data['Order_type'] ??
                        data['orderType'] ??
                        data['type'] ??
                        data['fulfillmentType'])
                    ?.toString();
                final normalizedDocType = AppConstants.normalizeOrderType(
                  rawDocType,
                );
                final normalizedFilter = AppConstants.normalizeOrderType(
                  _orderTypeFilter,
                );
                if (normalizedDocType != normalizedFilter) return false;
              }

              // 4. Status Filter
              if (_statusFilter != 'All') {
                final rawStatus = data['status']?.toString() ?? '';
                final normalizedDocStatus = AppConstants.normalizeStatus(
                  rawStatus,
                ).toLowerCase();
                if (_statusFilter == 'Completed') {
                  if (!AggregatorService.isBillableOrder(data)) return false;
                } else {
                  final normalizedFilter = _statusFilter.toLowerCase();
                  if (normalizedDocStatus != normalizedFilter) return false;
                }
              }

              return true;
            }).toList(growable: false);
            _lastMetricsOrdersRef = null;
          }
          final List<QueryDocumentSnapshot<Map<String, dynamic>>> allOrders =
              hasOrdersData
                  ? _memoFilteredOrders
                  : const <QueryDocumentSnapshot<Map<String, dynamic>>>[];

          return FutureBuilder<List<AggregatorConfig>>(
            future: _aggregatorConfigsFuture,
            builder: (context, aggregatorSnapshot) {
              final aggregatorConfigs =
                  aggregatorSnapshot.data ?? const <AggregatorConfig>[];
              return Scaffold(
                backgroundColor: scaffoldBg,
                body: Column(
                  children: [
                    _buildMasterFilterCard(
                      primaryColor,
                      isDark,
                      cardBg,
                      innerBoxBg,
                      glassBorder,
                      premiumShadow,
                    ),
                    QoreTopLoadingBar(
                      visible: _isLoadingOrders && hasOrdersData,
                      color: primaryColor,
                    ),
                    if (_ordersError != null && hasOrdersData)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.amber.withValues(alpha: 0.14),
                          border: Border(
                            bottom: BorderSide(
                              color: Colors.amber.withValues(alpha: 0.35),
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              size: 18,
                              color: Colors.amber.shade800,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Showing previously loaded data because the latest refresh failed.',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: appText,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: _isLoadingOrders
                                  ? null
                                  : () => _fetchData(force: true),
                              icon: const Icon(Icons.refresh, size: 16),
                              label: const Text('Retry'),
                            ),
                          ],
                        ),
                      ),
                    // ── Scrollable body ────────────────────────────────
                    Expanded(
                      child: !hasOrdersData
                          ? const QoreAnalyticsSkeleton()
                          : _buildReportContent(
                              allOrders: allOrders,
                              aggregatorConfigs: aggregatorConfigs,
                              effectiveBranchIds: effectiveBranchIds,
                              primaryColor: primaryColor,
                              isDark: isDark,
                              cardBg: cardBg,
                              innerBoxBg: innerBoxBg,
                              glassBorder: glassBorder,
                              premiumShadow: premiumShadow,
                              appText: appText,
                              appTextVariant: appTextVariant,
                              chartLabelColor: chartLabelColor,
                              chartGridColor: chartGridColor,
                            ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildReportContent({
    required List<QueryDocumentSnapshot> allOrders,
    required List<AggregatorConfig> aggregatorConfigs,
    required List<String> effectiveBranchIds,
    required Color primaryColor,
    required bool isDark,
    required Color cardBg,
    required Color innerBoxBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
    required Color appText,
    required Color appTextVariant,
    required Color chartLabelColor,
    required Color chartGridColor,
  }) {
    return LayoutBuilder(
      builder: (context, bodyConstraints) {
        final width = bodyConstraints.maxWidth;
        final horizontalPadding = width < 960 ? 16.0 : 32.0;
        final metricsKey =
            '${allOrders.length}::${aggregatorConfigs.length}::$_lastFilteredKey';
        if (_memoOrderMetrics == null ||
            !identical(_lastMetricsOrdersRef, allOrders) ||
            _lastMetricsKey != metricsKey) {
          _lastMetricsOrdersRef = allOrders;
          _lastMetricsKey = metricsKey;
          _memoOrderMetrics =
              _calculateOrderMetrics(allOrders, aggregatorConfigs);
        }
        final orderMetrics = _memoOrderMetrics!;

        // Filter billable orders for charts and leaderboards
        final billableOrders = allOrders.where((doc) {
          final data = doc.data() as Map<String, dynamic>;
          return _isBillableOrderData(data);
        }).toList();

        final visibleTabs = _visibleReportTabs(widget.reportView);
        final activeTab = _activeReportTab(visibleTabs);
        final children = <Widget>[];

        void addSection(Widget section, {double gap = 32}) {
          children.add(section);
          children.add(SizedBox(height: width < 960 ? math.min(gap, 20.0) : gap));
        }

        addSection(
          _buildReportTabs(
            visibleTabs,
            activeTab,
            primaryColor,
            glassBorder,
            width < 980,
          ),
          gap: 24,
        );

    switch (widget.reportView) {
      case AnalyticsReportView.sales:
        switch (activeTab) {
          case _AnalyticsReportTab.overview:
            addSection(
              _buildKPIGrid(
                orderMetrics,
                primaryColor,
                isDark,
                cardBg,
                glassBorder,
                premiumShadow,
                appTextVariant,
                appText,
              ),
              gap: 24,
            );
            addSection(
              _buildPaymentTenderPanel(
                orderMetrics,
                primaryColor,
                cardBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
              gap: 24,
            );
            addSection(
              _buildSalesDetailPanel(
                orderMetrics,
                primaryColor,
                cardBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            );
            break;
          case _AnalyticsReportTab.channels:
            if (_importedGraphData.isNotEmpty) {
              addSection(
                _buildImportedGraphPanel(
                  primaryColor,
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  appText,
                  appTextVariant,
                  chartLabelColor,
                  chartGridColor,
                ),
                gap: 24,
              );
            }
            addSection(
              _buildBentoMain(
                billableOrders,
                aggregatorConfigs,
                primaryColor,
                isDark,
                cardBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
                chartLabelColor,
                chartGridColor,
              ),
            );
            break;
          case _AnalyticsReportTab.items:
            addSection(
              _buildLeaderboardsRow(
                billableOrders,
                primaryColor,
                isDark,
                cardBg,
                innerBoxBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            );
            break;
          case _AnalyticsReportTab.transactions:
            addSection(
              _buildLiveTransactionTable(
                allOrders,
                primaryColor,
                isDark,
                cardBg,
                innerBoxBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            );
            break;
          default:
            break;
        }
        break;
      case AnalyticsReportView.finance:
        switch (activeTab) {
          case _AnalyticsReportTab.overview:
            addSection(
              _buildKPIGrid(
                orderMetrics,
                primaryColor,
                isDark,
                cardBg,
                glassBorder,
                premiumShadow,
                appTextVariant,
                appText,
              ),
              gap: 24,
            );
            addSection(
              _buildFinanceSettlementPanel(
                orderMetrics,
                primaryColor,
                cardBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            );
            break;
          case _AnalyticsReportTab.marketplace:
            addSection(
              _buildAggregatorPerformanceSection(
                allOrders,
                aggregatorConfigs,
                isDark,
                cardBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            );
            break;
          case _AnalyticsReportTab.costs:
            addSection(
              _buildFoodCostPanel(
                effectiveBranchIds,
                primaryColor,
                isDark,
                cardBg,
                innerBoxBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            );
            addSection(
              _buildPayrollExpensesReport(
                primaryColor,
                effectiveBranchIds,
                isDark,
                cardBg,
                innerBoxBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            );
            break;
          case _AnalyticsReportTab.cashFlow:
            addSection(
              CashFlowPanel(
                branchIds: effectiveBranchIds,
                dateRange: _dateRange,
                isDark: isDark,
                cardBg: cardBg,
                innerBoxBg: innerBoxBg,
                glassBorder: glassBorder,
                appText: appText,
                appTextVariant: appTextVariant,
                shadows: premiumShadow,
                onExpand: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const CashFlowFullScreen(),
                    ),
                  );
                },
              ),
            );
            break;
          case _AnalyticsReportTab.ledger:
            addSection(
              BusinessActivityLedger(
                branchIds: effectiveBranchIds,
                dateRange: _dateRange,
                isDark: isDark,
                cardBg: cardBg,
                innerBoxBg: innerBoxBg,
                glassBorder: glassBorder,
                appText: appText,
                appTextVariant: appTextVariant,
                shadows: premiumShadow,
              ),
            );
            break;
          default:
            break;
        }
        break;
      case AnalyticsReportView.operations:
        switch (activeTab) {
          case _AnalyticsReportTab.overview:
            addSection(
              _buildOperationsDetailPanel(
                orderMetrics,
                allOrders,
                aggregatorConfigs,
                primaryColor,
                cardBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            );
            break;
          case _AnalyticsReportTab.orders:
            addSection(
              _buildLiveTransactionTable(
                allOrders,
                primaryColor,
                isDark,
                cardBg,
                innerBoxBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            );
            break;
          case _AnalyticsReportTab.leaders:
            addSection(
              _buildLeaderboardsRow(
                billableOrders,
                primaryColor,
                isDark,
                cardBg,
                innerBoxBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            );
            break;
          case _AnalyticsReportTab.attendance:
            addSection(
              _buildAttendanceAnalytics(
                primaryColor,
                effectiveBranchIds,
                isDark,
                cardBg,
                innerBoxBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
                chartLabelColor,
                chartGridColor,
              ),
            );
            break;
          default:
            break;
        }
        break;
    }

    if (children.isNotEmpty) {
      children.add(const SizedBox(height: 16));
    }

    return Scrollbar(
      controller: _scrollController,
      thumbVisibility: true,
      trackVisibility: true,
      interactive: true,
      child: SingleChildScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.symmetric(
          horizontal: horizontalPadding,
          vertical: width < 960 ? 18 : 32,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
      },
    );
  }

  List<_AnalyticsReportTab> _visibleReportTabs(AnalyticsReportView view) {
    switch (view) {
      case AnalyticsReportView.sales:
        return const [
          _AnalyticsReportTab.overview,
          _AnalyticsReportTab.channels,
          _AnalyticsReportTab.items,
          _AnalyticsReportTab.transactions,
        ];
      case AnalyticsReportView.finance:
        return const [
          _AnalyticsReportTab.overview,
          _AnalyticsReportTab.marketplace,
          _AnalyticsReportTab.costs,
          _AnalyticsReportTab.cashFlow,
          _AnalyticsReportTab.ledger,
        ];
      case AnalyticsReportView.operations:
        return const [
          _AnalyticsReportTab.overview,
          _AnalyticsReportTab.orders,
          _AnalyticsReportTab.leaders,
          _AnalyticsReportTab.attendance,
        ];
    }
  }

  _AnalyticsReportTab _activeReportTab(List<_AnalyticsReportTab> visibleTabs) {
    final selected = _selectedReportTabs[widget.reportView];
    final active = selected != null && visibleTabs.contains(selected)
        ? selected
        : visibleTabs.first;
    if (selected != active) {
      _selectedReportTabs[widget.reportView] = active;
    }
    return active;
  }

  String _reportTabLabel(_AnalyticsReportTab tab) {
    switch (tab) {
      case _AnalyticsReportTab.overview:
        return 'Overview';
      case _AnalyticsReportTab.channels:
        return 'Channels';
      case _AnalyticsReportTab.items:
        return 'Items';
      case _AnalyticsReportTab.transactions:
        return 'Transactions';
      case _AnalyticsReportTab.marketplace:
        return 'Marketplace';
      case _AnalyticsReportTab.costs:
        return 'Costs';
      case _AnalyticsReportTab.cashFlow:
        return 'Cash Flow';
      case _AnalyticsReportTab.ledger:
        return 'Ledger Log';
      case _AnalyticsReportTab.orders:
        return 'Orders';
      case _AnalyticsReportTab.leaders:
        return 'Leaders';
      case _AnalyticsReportTab.attendance:
        return 'Attendance';
    }
  }

  Widget _buildReportTabs(
    List<_AnalyticsReportTab> visibleTabs,
    _AnalyticsReportTab activeTab,
    Color primaryColor,
    Color glassBorder,
    bool compactLarge,
  ) {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glassBorder.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: [
          for (int index = 0; index < visibleTabs.length; index++) ...[
            if (index > 0) const SizedBox(width: 4),
            Expanded(
              child: Builder(
                builder: (context) {
                  final tab = visibleTabs[index];
                  final selected = tab == activeTab;
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    decoration: BoxDecoration(
                      color: selected ? primaryColor : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          setState(() {
                            _selectedReportTabs[widget.reportView] = tab;
                          });
                        },
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: compactLarge ? 8 : 12,
                            vertical: compactLarge ? 10 : 12,
                          ),
                          child: Text(
                            _reportTabLabel(tab).toUpperCase(),
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: selected
                                  ? Colors.white
                                  : colors.textSecondary,
                              fontWeight:
                                  selected ? FontWeight.w800 : FontWeight.w600,
                              fontSize: compactLarge ? 12 : 13,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _responsiveWrap(
    List<Widget> children, {
    double minItemWidth = 240,
    double spacing = 16,
    double runSpacing = 16,
  }) {
    if (children.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        // LG-1 FIX: When maxWidth is infinite (e.g. inside a horizontal
        // ScrollView), fall back to the screen width minus typical padding
        // to prevent overflow issues.
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : (MediaQuery.sizeOf(context).width - 64).clamp(
                240.0,
                double.infinity,
              );
        var columns = (maxWidth / minItemWidth).floor();
        if (columns < 1) columns = 1;
        if (columns > children.length) columns = children.length;
        final itemWidth = (maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: runSpacing,
          children: children
              .map((child) => SizedBox(width: itemWidth, child: child))
              .toList(),
        );
      },
    );
  }

  Widget _responsiveSplit({
    required Widget left,
    required Widget right,
    double breakpoint = 1040,
    double spacing = 24,
    int leftFlex = 1,
    int rightFlex = 1,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < breakpoint) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              left,
              SizedBox(height: spacing),
              right,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: leftFlex, child: left),
            SizedBox(width: spacing),
            Expanded(flex: rightFlex, child: right),
          ],
        );
      },
    );
  }

  Widget _buildMasterFilterCard(
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    final cacheService = context.watch<AnalyticsCacheService>();
    final _lastFetchedAt = cacheService.lastFetchedAt;
    final _isLoadingOrders = cacheService.isLoading;

    final compactFilter = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      padding: EdgeInsets.all(compactFilter ? 12 : 16),
      margin: EdgeInsets.fromLTRB(
        compactFilter ? 16 : 32,
        compactFilter ? 14 : 24,
        compactFilter ? 16 : 32,
        0,
      ),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _buildDropdown(
                    label: 'Type',
                    value: _orderTypeFilter,
                    items: ['All', 'Delivery', 'Takeaway', 'Dine-in']
                        .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                        .toList(),
                    onChanged: (val) => setState(() => _orderTypeFilter = val!),
                    innerBoxBg: innerBoxBg,
                    glassBorder: glassBorder,
                  ),
                  const SizedBox(width: 12),
                  _buildDropdown(
                    label: 'Status',
                    value: _statusFilter,
                    items: [
                      'All',
                      'Pending',
                      'Preparing',
                      'Ready',
                      'Completed',
                      'Cancelled',
                    ]
                        .map(
                          (e) => DropdownMenuItem(value: e, child: Text(e)),
                        )
                        .toList(),
                    onChanged: (val) => setState(() => _statusFilter = val!),
                    innerBoxBg: innerBoxBg,
                    glassBorder: glassBorder,
                  ),
                  const SizedBox(width: 16),
                  Container(width: 1, height: 32, color: glassBorder),
                  const SizedBox(width: 16),
                  _buildPresetButton(
                    'Last 24h',
                    _isLast24h(),
                    primaryColor,
                    innerBoxBg,
                    glassBorder,
                  ),
                  const SizedBox(width: 8),
                  _buildPresetButton(
                    'Last 7 Days',
                    _isLast7Days(),
                    primaryColor,
                    innerBoxBg,
                    glassBorder,
                  ),
                  const SizedBox(width: 8),
                  _buildPresetButton(
                    'Last 30 Days',
                    _isLast30Days(),
                    primaryColor,
                    innerBoxBg,
                    glassBorder,
                  ),
                  const SizedBox(width: 8),
                  _buildCustomRangeButton(
                    primaryColor,
                    innerBoxBg,
                    glassBorder,
                  ),
                  const SizedBox(width: 16),
                  Container(width: 1, height: 32, color: glassBorder),
                  const SizedBox(width: 16),
                  
                  // ✅ Last Updated & Refresh
                  if (_lastFetchedAt != null)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          'Last updated',
                          style: TextStyle(
                            fontSize: 10,
                            color: Theme.of(context).hintColor,
                          ),
                        ),
                        Text(
                          TimeOfDay.fromDateTime(_lastFetchedAt).format(context),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).textTheme.bodyLarge?.color,
                          ),
                        ),
                      ],
                    ),
                  if (_lastFetchedAt != null) const SizedBox(width: 8),
                  InkWell(
                    onTap: _isLoadingOrders ? null : () => _fetchData(force: true),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: innerBoxBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: glassBorder),
                      ),
                      child: _isLoadingOrders
                          ? SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: primaryColor,
                              ),
                            )
                          : Icon(
                              Icons.refresh_rounded,
                              size: 16,
                              color: Theme.of(context).textTheme.bodyLarge?.color,
                            ),
                    ),
                  ),

                  const SizedBox(width: 16),
                  Container(width: 1, height: 32, color: glassBorder),
                  const SizedBox(width: 16),
                  
                  // ✅ Import Graph Button
                  InkWell(
                    onTap: _showImportGraphDialog,
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: primaryColor.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: primaryColor.withOpacity(0.3),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.area_chart_outlined,
                            size: 14,
                            color: primaryColor,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Import Graph',
                            style: TextStyle(
                              color: primaryColor,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // ✅ Export Report Button
                  InkWell(
                    onTap: _showExportDialog,
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.green.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.green.withOpacity(0.3),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.file_download_outlined,
                            size: 14,
                            color: Colors.green,
                          ),
                          SizedBox(width: 8),
                          Text(
                            'Export Report',
                            style: TextStyle(
                              color: Colors.green,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDropdown({
    required String label,
    required String value,
    required List<DropdownMenuItem<String>> items,
    required void Function(String?) onChanged,
    required Color innerBoxBg,
    required Color glassBorder,
  }) {
    final seenValues = <String>{};
    final safeItems = items.where((item) {
      final itemValue = item.value;
      return itemValue != null && seenValues.add(itemValue);
    }).toList();
    final safeValue = safeItems.any((item) => item.value == value)
        ? value
        : (safeItems.isNotEmpty ? safeItems.first.value : null);

    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glassBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label: ',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: Theme.of(context).hintColor,
            ),
          ),
          DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: safeValue,
              items: safeItems,
              onChanged: safeItems.isEmpty ? null : onChanged,
              dropdownColor: Theme.of(context).cardColor,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).textTheme.bodyLarge?.color,
              ),
              icon: Icon(
                Icons.expand_more,
                size: 16,
                color: Theme.of(context).hintColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _inferPresetFromRange(DateTimeRange range) {
    final now = TimeUtils.nowQatar();
    final todayStart = TimeUtils.startOfRestaurantDay(now);
    final startDay = TimeUtils.startOfRestaurantDay(range.start);
    final endDay = TimeUtils.startOfRestaurantDay(range.end);
    final isEndingToday =
        endDay.year == todayStart.year &&
        endDay.month == todayStart.month &&
        endDay.day == todayStart.day;
    if (!isEndingToday) return 'custom';
    final daySpan = todayStart.difference(startDay).inDays;
    if (daySpan <= 1) return '24h';
    if (daySpan == 7) return '7d';
    if (daySpan == 30) return '30d';
    return 'custom';
  }

  bool _isLast24h() => _selectedPreset == '24h';

  bool _isLast7Days() => _selectedPreset == '7d';

  bool _isLast30Days() => _selectedPreset == '30d';

  Widget _buildPresetButton(
    String label,
    bool isSelected,
    Color primaryColor,
    Color innerBoxBg,
    Color glassBorder,
  ) {
    return InkWell(
      onTap: () {
        setState(() {
          final now = TimeUtils.nowQatar();
          if (label == 'Last 24h') {
            _selectedPreset = '24h';
            _dateRange = DateTimeRange(
              start: now.subtract(const Duration(hours: 24)),
              end: now,
            );
          } else if (label == 'Last 7 Days') {
            _selectedPreset = '7d';
            _dateRange = DateTimeRange(
              start: TimeUtils.startOfRestaurantDay(
                now.subtract(const Duration(days: 7)),
              ),
              end: TimeUtils.endOfRestaurantDay(now),
            );
          } else if (label == 'Last 30 Days') {
            _selectedPreset = '30d';
            _dateRange = DateTimeRange(
              start: TimeUtils.startOfRestaurantDay(
                now.subtract(const Duration(days: 30)),
              ),
              end: TimeUtils.endOfRestaurantDay(now),
            );
          }
        });
        _fetchData(force: true);
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected ? primaryColor : innerBoxBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: isSelected ? primaryColor : glassBorder),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? Colors.white : Theme.of(context).hintColor,
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w900 : FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildCustomRangeButton(
    Color primaryColor,
    Color innerBoxBg,
    Color glassBorder,
  ) {
    return InkWell(
      onTap: () async {
        final picked = await showDateRangePicker(
          context: context,
          firstDate: DateTime(2020),
          lastDate: TimeUtils.nowQatar().add(const Duration(days: 1)),
          initialDateRange: _dateRange,
        );
        if (picked != null) {
          setState(() {
            _selectedPreset = 'custom';
            _dateRange = DateTimeRange(
              start: TimeUtils.startOfRestaurantDay(picked.start),
              end: TimeUtils.endOfRestaurantDay(picked.end),
            );
          });
          _fetchData(force: true);
        }
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: _selectedPreset == 'custom' ? primaryColor : innerBoxBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _selectedPreset == 'custom' ? primaryColor : glassBorder,
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.calendar_today,
              size: 14,
              color: _selectedPreset == 'custom' ? Colors.white : primaryColor,
            ),
            const SizedBox(width: 8),
            Text(
              '${DateFormat('MMM d').format(_dateRange.start)} – ${DateFormat('MMM d').format(_dateRange.end)}',
              style: TextStyle(
                color: _selectedPreset == 'custom'
                    ? Colors.white
                    : Theme.of(context).textTheme.bodyLarge?.color,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.expand_more,
              size: 12,
              color: Theme.of(context).hintColor,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildKPIGrid(
    _OrderReportMetrics metrics,
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appTextVariant,
    Color appText,
  ) {
    Widget card(
      String label,
      String value,
      String trend,
      Color color,
      IconData icon,
      double progress,
      bool compact,
    ) {
      return _buildKPICard(
        label,
        value,
        trend,
        color,
        icon,
        progress,
        isDark,
        cardBg,
        glassBorder,
        premiumShadow,
        appTextVariant,
        appText,
        compact: compact,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : (MediaQuery.sizeOf(context).width - 64).clamp(
                320.0,
                double.infinity,
              );
        final compact = maxWidth < 1120;
        final spacing = compact ? 10.0 : 16.0;
        final columns = maxWidth >= 780
            ? 5
            : maxWidth >= 560
                ? 3
                : 2;
        final itemWidth = (maxWidth - spacing * (columns - 1)) / columns;
        final cards = [
          card(
            'Total Revenue',
            CurrencyFormatter.format(metrics.grossRevenue),
            '${metrics.billableOrders} billable',
            Colors.orange,
            Icons.payments,
            metrics.grossRevenue > 0 ? 0.86 : 0.0,
            compact,
          ),
          card(
            'Avg Order Value',
            CurrencyFormatter.format(metrics.avgOrderValue),
            'Per paid order',
            primaryColor,
            Icons.shopping_basket,
            (metrics.avgOrderValue / 250).clamp(0.0, 1.0),
            compact,
          ),
          card(
            'Completion Rate',
            '${metrics.completionRate.toStringAsFixed(1)}%',
            '${metrics.openOrders} open',
            metrics.completionRate >= 85 ? Colors.green : Colors.orange,
            Icons.task_alt_rounded,
            (metrics.completionRate / 100).clamp(0.0, 1.0),
            compact,
          ),
          card(
            'Repeat Customers',
            '${metrics.repeatCustomerRate.toStringAsFixed(1)}%',
            '${metrics.repeatCustomers} repeat',
            Colors.blue,
            Icons.person_add,
            (metrics.repeatCustomerRate / 100).clamp(0.0, 1.0),
            compact,
          ),
          card(
            'Problem Rate',
            '${metrics.problemRate.toStringAsFixed(1)}%',
            '${metrics.cancelledOrders} orders',
            metrics.problemRate <= 3 ? Colors.green : Colors.red,
            Icons.report_problem,
            (metrics.problemRate / 25).clamp(0.0, 1.0),
            compact,
          ),
        ];

        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: cards
              .map((child) => SizedBox(width: itemWidth, child: child))
              .toList(),
        );
      },
    );
  }

  Widget _buildSalesDetailPanel(
    _OrderReportMetrics metrics,
    Color primaryColor,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    return _buildDetailMetricsPanel(
      title: 'Sales Detail',
      subtitle:
          'Order quality, deductions, fees, and customer mix for the selected range.',
      icon: Icons.query_stats_rounded,
      accent: primaryColor,
      cardBg: cardBg,
      glassBorder: glassBorder,
      premiumShadow: premiumShadow,
      appText: appText,
      appTextVariant: appTextVariant,
      tiles: [
        _DetailMetricTile(
          label: 'Billable Orders',
          value: '${metrics.billableOrders}',
          note: '${metrics.totalOrders} total orders',
          icon: Icons.receipt_long_rounded,
          color: primaryColor,
        ),
        _DetailMetricTile(
          label: 'Open Orders',
          value: '${metrics.openOrders}',
          note: CurrencyFormatter.format(metrics.openOrderValue),
          icon: Icons.pending_actions_rounded,
          color: Colors.amber,
        ),
        _DetailMetricTile(
          label: 'Discounts Given',
          value: CurrencyFormatter.format(metrics.discountTotal),
          note: metrics.grossRevenue > 0
              ? '${(metrics.discountTotal / metrics.grossRevenue * 100).toStringAsFixed(1)}% of revenue'
              : 'No revenue impact',
          icon: Icons.local_offer_rounded,
          color: Colors.pink,
        ),
        _DetailMetricTile(
          label: 'Fees & Packaging',
          value: CurrencyFormatter.format(metrics.feesTotal),
          note: 'Service, packaging, and platform fields',
          icon: Icons.request_quote_rounded,
          color: Colors.indigo,
        ),
        _DetailMetricTile(
          label: 'Delivery Fees',
          value: CurrencyFormatter.format(metrics.deliveryFeeTotal),
          note: '${metrics.deliveryOrders} delivery orders',
          icon: Icons.delivery_dining_rounded,
          color: Colors.teal,
        ),
        _DetailMetricTile(
          label: 'Unique Customers',
          value: '${metrics.uniqueCustomers}',
          note: '${metrics.repeatCustomers} repeated in range',
          icon: Icons.people_alt_rounded,
          color: Colors.blue,
        ),
      ],
    );
  }

  Widget _buildPaymentTenderPanel(
    _OrderReportMetrics metrics,
    Color primaryColor,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    return _buildDetailMetricsPanel(
      title: 'Tender & Points Breakdown',
      subtitle:
          'Real money cashflow (Cash, Card, Online) vs Loyalty Points redeemed across single & split bills.',
      icon: Icons.payments_rounded,
      accent: primaryColor,
      cardBg: cardBg,
      glassBorder: glassBorder,
      premiumShadow: premiumShadow,
      appText: appText,
      appTextVariant: appTextVariant,
      tiles: [
        _DetailMetricTile(
          label: 'Real Money Sales',
          value: CurrencyFormatter.format(metrics.realMoneyRevenue),
          note: '${metrics.realMoneyShare.toStringAsFixed(1)}% of total revenue',
          icon: Icons.account_balance_rounded,
          color: Colors.teal,
        ),
        _DetailMetricTile(
          label: 'Loyalty Points Redeemed',
          value: CurrencyFormatter.format(metrics.pointsRevenue),
          note: '${metrics.pointsOrderCount} orders (${metrics.pointsShare.toStringAsFixed(1)}%)',
          icon: Icons.stars_rounded,
          color: const Color(0xFFF59E0B),
        ),
        _DetailMetricTile(
          label: 'Cash Collected',
          value: CurrencyFormatter.format(metrics.cashRevenue),
          note: '${metrics.cashOrderCount} orders',
          icon: Icons.money_rounded,
          color: Colors.green,
        ),
        _DetailMetricTile(
          label: 'Card / POS Terminals',
          value: CurrencyFormatter.format(metrics.cardRevenue),
          note: '${metrics.cardOrderCount} orders',
          icon: Icons.credit_card_rounded,
          color: Colors.blue,
        ),
        _DetailMetricTile(
          label: 'Online / Gateway',
          value: CurrencyFormatter.format(metrics.onlineRevenue),
          note: '${metrics.onlineOrderCount} orders',
          icon: Icons.language_rounded,
          color: Colors.purple,
        ),
        _DetailMetricTile(
          label: 'Unpaid / Pending',
          value: CurrencyFormatter.format(metrics.unpaidRevenue),
          note: '${metrics.unpaidOrderCount} orders pending settlement',
          icon: Icons.warning_amber_rounded,
          color: metrics.unpaidRevenue > 0 ? Colors.amber : Colors.green,
        ),
      ],
    );
  }

  Widget _buildFinanceSettlementPanel(
    _OrderReportMetrics metrics,
    Color primaryColor,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    return _buildDetailMetricsPanel(
      title: 'Settlement Detail',
      subtitle:
          'Cash, card, online, loyalty points, unpaid balance, and marketplace deductions before P&L.',
      icon: Icons.account_balance_wallet_rounded,
      accent: primaryColor,
      cardBg: cardBg,
      glassBorder: glassBorder,
      premiumShadow: premiumShadow,
      appText: appText,
      appTextVariant: appTextVariant,
      tiles: [
        _DetailMetricTile(
          label: 'Net After Aggregators',
          value: CurrencyFormatter.format(metrics.netAfterAggregatorAndRider),
          note: 'After commission and own rider cost',
          icon: Icons.savings_rounded,
          color: Colors.green,
        ),
        _DetailMetricTile(
          label: 'Aggregator Gross',
          value: CurrencyFormatter.format(metrics.aggregatorGrossSales),
          note:
              '${metrics.aggregatorShare.toStringAsFixed(1)}% of order volume',
          icon: Icons.storefront_rounded,
          color: Colors.teal,
        ),
        _DetailMetricTile(
          label: 'Aggregator Deductions',
          value: CurrencyFormatter.format(metrics.aggregatorDeductions),
          note: '${metrics.aggregatorOrders} marketplace orders',
          icon: Icons.percent_rounded,
          color: Colors.red,
        ),
        _DetailMetricTile(
          label: 'Own Rider Cost',
          value: CurrencyFormatter.format(metrics.ownRiderCost),
          note: 'Restaurant-paid delivery cost',
          icon: Icons.two_wheeler_rounded,
          color: Colors.orange,
        ),
        _DetailMetricTile(
          label: 'Real Money Collected',
          value: CurrencyFormatter.format(metrics.realMoneyRevenue),
          note: '${metrics.realMoneyShare.toStringAsFixed(1)}% cash, card & online',
          icon: Icons.account_balance_rounded,
          color: Colors.teal,
        ),
        _DetailMetricTile(
          label: 'Cash Sales',
          value: CurrencyFormatter.format(metrics.cashRevenue),
          note: '${metrics.cashOrderCount} orders',
          icon: Icons.payments_rounded,
          color: Colors.green,
        ),
        _DetailMetricTile(
          label: 'Card Sales',
          value: CurrencyFormatter.format(metrics.cardRevenue),
          note: '${metrics.cardOrderCount} orders',
          icon: Icons.credit_card_rounded,
          color: Colors.blue,
        ),
        _DetailMetricTile(
          label: 'Online Payments',
          value: CurrencyFormatter.format(metrics.onlineRevenue),
          note: '${metrics.onlineOrderCount} orders',
          icon: Icons.language_rounded,
          color: Colors.purple,
        ),
        _DetailMetricTile(
          label: 'Loyalty Points',
          value: CurrencyFormatter.format(metrics.pointsRevenue),
          note: '${metrics.pointsOrderCount} orders (${metrics.pointsShare.toStringAsFixed(1)}%)',
          icon: Icons.stars_rounded,
          color: const Color(0xFFF59E0B),
        ),
        _DetailMetricTile(
          label: 'Other Sales',
          value: CurrencyFormatter.format(metrics.otherRevenue),
          note: '${metrics.otherOrderCount} orders',
          icon: Icons.device_unknown_rounded,
          color: Colors.grey,
        ),
        _DetailMetricTile(
          label: 'Unpaid Balance',
          value: CurrencyFormatter.format(metrics.unpaidRevenue),
          note: '${metrics.unpaidOrderCount} orders need settlement',
          icon: Icons.warning_amber_rounded,
          color: metrics.unpaidRevenue > 0 ? Colors.amber : Colors.green,
        ),
      ],
    );
  }

  Color _getAggregatorColor(String sourceKey) {
    switch (sourceKey.toLowerCase()) {
      case 'talabat':
        return Colors.deepOrange;
      case 'snoonu':
        return const Color(0xFFFF1744);
      case 'rafeeq':
        return const Color(0xFF00B0FF);
      case 'keeta':
        return const Color(0xFFFFD600);
      case 'sendit':
        return Colors.purple;
      default:
        return Colors.teal;
    }
  }

  Widget _buildOperationsDetailPanel(
    _OrderReportMetrics metrics,
    List<QueryDocumentSnapshot> orders,
    List<AggregatorConfig> aggregatorConfigs,
    Color primaryColor,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    final billableCount = metrics.billableOrders;

    final List<_DetailMetricTile> tiles = [
      _DetailMetricTile(
        label: 'Dine-in Orders',
        value: '${metrics.dineInOrders}',
        note:
            '${billableCount > 0 ? (metrics.dineInOrders / billableCount * 100).toStringAsFixed(1) : '0.0'}% of flow',
        icon: Icons.table_restaurant_rounded,
        color: Colors.indigo,
      ),
      _DetailMetricTile(
        label: 'Dine-in Guests',
        value: '${metrics.dineInGuests}',
        note: 'Total guests served',
        icon: Icons.people_outline_rounded,
        color: Colors.deepPurple,
      ),
      _DetailMetricTile(
        label: 'Avg Spend/Guest',
        value: CurrencyFormatter.format(metrics.avgSpendPerGuest),
        note: 'Dine-in revenue per guest',
        icon: Icons.monetization_on_outlined,
        color: Colors.green,
      ),
      _DetailMetricTile(
        label: 'Delivery Orders',
        value: '${metrics.deliveryOrders}',
        note: '${metrics.deliveryShare.toStringAsFixed(1)}% of order volume',
        icon: Icons.delivery_dining_rounded,
        color: Colors.teal,
      ),
      _DetailMetricTile(
        label: 'Takeaway Orders',
        value: '${metrics.takeawayOrders}',
        note: 'Pickup and takeaway combined',
        icon: Icons.takeout_dining_rounded,
        color: Colors.orange,
      ),
      _DetailMetricTile(
        label: 'QR Table Orders',
        value: '${metrics.qrOrders}',
        note: 'Customer self-ordering orders',
        icon: Icons.qr_code_2_rounded,
        color: Colors.blue,
      ),
    ];

    final orderMaps = orders
        .map(
          (doc) =>
              Map<String, dynamic>.from(doc.data() as Map)..['docId'] = doc.id,
        )
        .toList();
    final summary = AggregatorService.summarizeOrders(
      orderMaps,
      configs: aggregatorConfigs,
    );

    for (final config in aggregatorConfigs) {
      if (!config.isActive) continue;
      final sourceKey = config.sourceKey.toLowerCase();
      final name = config.name;
      final orderCount = summary.countBySource[name] ?? 0;
      final gross = summary.grossBySource[name] ?? 0.0;
      
      // Calculate share based on billable orders, since summary orderCount only reflects billable orders
      final share = billableCount > 0
          ? (orderCount / billableCount * 100)
          : 0.0;

      tiles.add(
        _DetailMetricTile(
          label: '$name Share',
          value: '${share.toStringAsFixed(3)}%',
          note: '$orderCount orders (${CurrencyFormatter.format(gross)})',
          icon: Icons.delivery_dining_rounded,
          color: _getAggregatorColor(sourceKey),
        ),
      );
    }

    tiles.add(
      _DetailMetricTile(
        label: 'Exceptions',
        value: '${metrics.cancelledOrders}',
        note: '${metrics.problemRate.toStringAsFixed(3)}% problem rate',
        icon: Icons.report_problem_rounded,
        color: metrics.problemRate <= 3 ? Colors.green : Colors.red,
      ),
    );

    return _buildDetailMetricsPanel(
      title: 'Operations Snapshot',
      subtitle:
          'Channel load, QR table adoption, marketplace share, and exceptions.',
      icon: Icons.tune_rounded,
      accent: primaryColor,
      cardBg: cardBg,
      glassBorder: glassBorder,
      premiumShadow: premiumShadow,
      appText: appText,
      appTextVariant: appTextVariant,
      tiles: tiles,
    );
  }

  Widget _buildDetailMetricsPanel({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color accent,
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
    required Color appText,
    required Color appTextVariant,
    required List<_DetailMetricTile> tiles,
  }) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: accent, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: appText,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(color: appTextVariant, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          _responsiveWrap(
            tiles
                .map(
                  (tile) => _buildDetailMetricTile(
                    tile,
                    glassBorder,
                    appText,
                    appTextVariant,
                  ),
                )
                .toList(),
            minItemWidth: 210,
            spacing: 12,
            runSpacing: 12,
          ),
        ],
      ),
    );
  }

  Widget _buildDetailMetricTile(
    _DetailMetricTile tile,
    Color glassBorder,
    Color appText,
    Color appTextVariant,
  ) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tile.color.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tile.color.withValues(alpha: 0.16)),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: tile.color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: glassBorder.withValues(alpha: 0.6)),
            ),
            child: Icon(tile.icon, color: tile.color, size: 19),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tile.label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: appTextVariant,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  tile.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: appText,
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  tile.note,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: appTextVariant, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAggregatorPerformanceSection(
    List<QueryDocumentSnapshot> orders,
    List<AggregatorConfig> aggregatorConfigs,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    final orderMaps = orders
        .map(
          (doc) =>
              Map<String, dynamic>.from(doc.data() as Map)..['docId'] = doc.id,
        )
        .toList();
    final summary = AggregatorService.summarizeOrders(
      orderMaps,
      configs: aggregatorConfigs,
    );
    final aggregatorOrders = orderMaps
        .where(_isBillableOrderData)
        .map(
          (order) => MapEntry(
            order,
            AggregatorService.calculateOrderCharge(
              order,
              configs: aggregatorConfigs,
            ),
          ),
        )
        .where((entry) => entry.value.isAggregator)
        .toList()
      ..sort((a, b) {
        final at = _orderTimestamp(a.key) ?? DateTime(0);
        final bt = _orderTimestamp(b.key) ?? DateTime(0);
        return bt.compareTo(at);
      });
    final recentRows = aggregatorOrders.take(6).toList();
    final sourceRows = summary.countBySource.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    Widget metricTile(String label, String value, Color color, IconData icon) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: color.withOpacity(isDark ? 0.16 : 0.08),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withOpacity(0.16)),
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: appTextVariant.withOpacity(0.7),
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: appText,
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    Widget sourceBreakdown() {
      if (sourceRows.isEmpty) {
        return Center(
          child: Text(
            'No aggregator sales in this period',
            style: TextStyle(color: appTextVariant),
          ),
        );
      }
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 350),
          child: Column(
            children: sourceRows.take(5).map((entry) {
              final gross = summary.grossBySource[entry.key] ?? 0.0;
              final fees = summary.deductionsBySource[entry.key] ?? 0.0;
              final share = summary.orderCount > 0
                  ? (entry.value / summary.orderCount * 100)
                  : 0.0;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    SizedBox(
                      width: 90,
                      child: Text(
                        entry.key,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: appText,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 65,
                      child: Text(
                        '${entry.value} orders',
                        textAlign: TextAlign.right,
                        style: TextStyle(color: appTextVariant, fontSize: 12),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 65,
                      child: Text(
                        CurrencyFormatter.format(gross),
                        textAlign: TextAlign.right,
                        style: TextStyle(color: appText, fontSize: 12),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 65,
                      child: Text(
                        '-${CurrencyFormatter.format(fees)}',
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                          color: Colors.redAccent,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 40,
                      child: Text(
                        '${share.toStringAsFixed(0)}%',
                        textAlign: TextAlign.right,
                        style: TextStyle(color: appTextVariant, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
      );
    }

    Widget orderHistory() {
      if (recentRows.isEmpty) {
        return Center(
          child: Text(
            'No aggregator order history',
            style: TextStyle(color: appTextVariant),
          ),
        );
      }
      return Column(
        children: recentRows.map((entry) {
          final data = entry.key;
          final charge = entry.value;
          final ts = _orderTimestamp(data);
          final orderId =
              (data['docId'] ?? data['orderId'] ?? data['id'] ?? '').toString();
          final shortId = orderId.length > 8
              ? orderId.substring(0, 8).toUpperCase()
              : orderId;
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 76,
                  child: Text(
                    ts != null ? DateFormat('dd MMM').format(ts) : '-',
                    style: TextStyle(color: appTextVariant, fontSize: 12),
                  ),
                ),
                Expanded(
                  child: Text(
                    charge.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: appText,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                SizedBox(
                  width: 78,
                  child: Text(
                    shortId.isEmpty ? '-' : '#$shortId',
                    textAlign: TextAlign.right,
                    style: TextStyle(color: appTextVariant, fontSize: 12),
                  ),
                ),
                SizedBox(
                  width: 112,
                  child: Text(
                    CurrencyFormatter.format(charge.grossOrderAmount),
                    textAlign: TextAlign.right,
                    style: TextStyle(color: appText, fontSize: 12),
                  ),
                ),
                SizedBox(
                  width: 112,
                  child: Text(
                    '-${CurrencyFormatter.format(charge.totalAggregatorDeduction)}',
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      color: Colors.redAccent,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      );
    }

    final compactCard = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      padding: EdgeInsets.all(compactCard ? 18 : 28),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Aggregator Performance',
                    style: TextStyle(
                      color: appText,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    'Sales, order history, commission and rider impact',
                    style: TextStyle(
                      color: appTextVariant.withOpacity(0.65),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
              Icon(Icons.hub_outlined, color: Colors.teal.shade400, size: 26),
            ],
          ),
          const SizedBox(height: 20),
          _responsiveWrap(
            [
              metricTile(
                'Orders',
                '${summary.orderCount}',
                Colors.teal,
                Icons.receipt_long,
              ),
              metricTile(
                'Total Sales',
                CurrencyFormatter.format(summary.grossSales),
                Colors.green,
                Icons.payments,
              ),
              metricTile(
                'Commission',
                '-${CurrencyFormatter.format(summary.aggregatorDeductions)}',
                Colors.red,
                Icons.percent,
              ),
              metricTile(
                'Net After Rider',
                CurrencyFormatter.format(summary.netAfterOwnRiderCost),
                Colors.blue,
                Icons.account_balance_wallet,
              ),
            ],
            minItemWidth: 210,
            spacing: 12,
            runSpacing: 12,
          ),
          const SizedBox(height: 22),
          _responsiveSplit(
            breakpoint: 920,
            spacing: 28,
            left: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'By Aggregator',
                  style: TextStyle(
                    color: appText,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 10),
                sourceBreakdown(),
              ],
            ),
            right: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Recent Aggregator Orders',
                  style: TextStyle(
                    color: appText,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 10),
                orderHistory(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ─── FOOD COST / COGS PANEL ──────────────────────────────────────────────

  Widget _buildFoodCostPanel(
    List<String> branchIds,
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    final start = TimeUtils.startOfRestaurantDay(_dateRange.start);
    final end = TimeUtils.endOfRestaurantDay(_dateRange.end);
    final sortedPnlBranches = List<String>.from(branchIds)..sort();
    final pnlKey =
        '${sortedPnlBranches.join(",")}|${start.millisecondsSinceEpoch}|${end.millisecondsSinceEpoch}';
    if (_pnlFuture == null || _pnlQueryKey != pnlKey) {
      _pnlQueryKey = pnlKey;
      final cache = context.read<AnalyticsCacheService>();
      final cachedOrders = cache.cachedOrders;
      final cachedRange = cache.cachedDateRange;
      final rangeMatches = cachedRange != null &&
          !cachedRange.start.isAfter(start) &&
          !cachedRange.end.isBefore(end);
      // Reuse only branch-scoped, date-verified orders so super-admin
      // single-branch views never pull orders from other branches into P&L.
      final preloaded = (cachedOrders != null &&
              rangeMatches &&
              _orderTypeFilter == 'All' &&
              _statusFilter == 'All')
          ? cachedOrders.where((doc) {
              final data = _docData(doc);
              if (!_matchesBranchScope(data, branchIds, _isSuperAdmin)) {
                return false;
              }
              final ts = _orderTimestamp(data);
              if (ts != null && (ts.isBefore(start) || ts.isAfter(end))) {
                return false;
              }
              return true;
            }).toList(growable: false)
          : null;
      _pnlFuture = ProfitLossService().getPnLSnapshot(
        branchIds,
        start,
        end,
        useCache: true,
        preloadedOrders: preloaded,
      );
    }

    final compactPnl = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      padding: EdgeInsets.all(compactPnl ? 18 : 28),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.green.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.restaurant_menu_rounded,
                  color: Colors.green,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Food Cost & Profitability',
                    style: TextStyle(
                      color: appText,
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    'COGS calculated from recipe dish costs',
                    style: TextStyle(
                      color: appTextVariant.withOpacity(0.6),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 24),
          FutureBuilder<ProfitLossSnapshot>(
            future: _pnlFuture,
            builder: (context, snap) {
              if (snap.hasError) {
                return Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'Failed to load P&L data.',
                    style: TextStyle(color: appTextVariant.withOpacity(0.6)),
                  ),
                );
              }
              if (!snap.hasData) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    children: [
                      QoreKpiGridSkeleton(count: 4, cardHeight: 96),
                      SizedBox(height: 16),
                      QoreTableSkeleton(rows: 4, columns: 3),
                    ],
                  ),
                );
              }
              final pnl = snap.data!;
              final hasData = pnl.totalRevenue > 0 || pnl.totalCogs > 0;
              if (!hasData) {
                return Padding(
                  padding: const EdgeInsets.all(32),
                  child: Center(
                    child: Column(
                      children: [
                        Icon(
                          Icons.bar_chart_outlined,
                          size: 48,
                          color: appTextVariant.withOpacity(0.2),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'No completed orders in this period.',
                          style: TextStyle(
                            color: appTextVariant.withOpacity(0.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              final cogsUnreliable = !pnl.isCogsReliable ||
                  !pnl.recipeStockControlEnabled ||
                  (pnl.totalRevenue > 0 && pnl.totalCogs <= 0);
              final fcColor = cogsUnreliable
                  ? Colors.amber
                  : pnl.foodCostPct <= 30
                      ? Colors.green
                      : pnl.foodCostPct <= 40
                          ? Colors.orange
                          : Colors.red;
              final profitColor = cogsUnreliable
                  ? Colors.amber
                  : (pnl.netProfit >= 0 ? Colors.green : Colors.red);

              final cogsSubtitle = !pnl.recipeStockControlEnabled
                  ? 'Recipe stock control disabled — showing purchases estimate when available'
                  : (pnl.cogsBasis == 'periodic_inventory'
                      ? 'COGS estimated via Periodic Inventory (Purchases basis)'
                      : (pnl.isCogsReliable
                          ? 'COGS calculated from recipe dish costs'
                          : 'COGS incomplete — missing costs on ${pnl.missingCostItemCount} sold item(s)'));

              return Column(
                children: [
                  if (cogsUnreliable)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.amber.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: Colors.amber.withValues(alpha: 0.45)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.info_outline_rounded,
                                color: Colors.amber, size: 20),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                cogsSubtitle,
                                style: const TextStyle(
                                  color: Colors.amber,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (pnl.warnings.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.amber.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(12),
                          border:
                              Border.all(color: Colors.amber.withOpacity(0.3)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.warning_amber_rounded,
                                color: Colors.amber, size: 20),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                pnl.warnings.join('; '),
                                style: const TextStyle(
                                    color: Colors.amber,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  // KPI row
                  _responsiveWrap(
                    [
                      _buildPnlCard(
                        'Total Revenue',
                        CurrencyFormatter.format(pnl.totalRevenue),
                        Icons.payments_outlined,
                        Colors.blue,
                        isDark,
                        innerBoxBg,
                        glassBorder,
                        appText,
                        appTextVariant,
                      ),
                      _buildPnlCard(
                        'Cost of Goods (COGS)',
                        CurrencyFormatter.format(pnl.totalCogs),
                        Icons.production_quantity_limits_outlined,
                        Colors.orange,
                        isDark,
                        innerBoxBg,
                        glassBorder,
                        appText,
                        appTextVariant,
                      ),
                      _buildPnlCard(
                        'Gross Profit',
                        CurrencyFormatter.format(pnl.grossProfit),
                        Icons.trending_up_rounded,
                        pnl.grossProfit >= 0 ? Colors.green : Colors.red,
                        isDark,
                        innerBoxBg,
                        glassBorder,
                        appText,
                        appTextVariant,
                      ),
                      _buildPnlCard(
                        'Food Cost %',
                        cogsUnreliable && pnl.totalCogs <= 0
                            ? 'N/A'
                            : '${pnl.foodCostPct.toStringAsFixed(1)}%',
                        Icons.percent_rounded,
                        fcColor,
                        isDark,
                        innerBoxBg,
                        glassBorder,
                        appText,
                        appTextVariant,
                      ),
                      _buildPnlCard(
                        'Net Profit',
                        CurrencyFormatter.format(pnl.netProfit),
                        Icons.account_balance_wallet_outlined,
                        profitColor,
                        isDark,
                        innerBoxBg,
                        glassBorder,
                        appText,
                        appTextVariant,
                      ),
                    ],
                    minItemWidth: 190,
                    spacing: 16,
                    runSpacing: 16,
                  ),
                  const SizedBox(height: 20),
                  // Benchmark bar
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: fcColor.withOpacity(0.07),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: fcColor.withOpacity(0.2)),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          cogsUnreliable
                              ? Icons.warning_amber_rounded
                              : (pnl.foodCostPct <= 30
                                  ? Icons.check_circle_outline
                                  : Icons.warning_amber_rounded),
                          color: fcColor,
                          size: 20,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            cogsUnreliable
                                ? 'Food cost benchmark unavailable — ${!pnl.recipeStockControlEnabled ? "recipe-based costing is disabled" : "some sold dishes are missing recipe/cost data"}. Margins may be overstated until dish costs or purchases are recorded.'
                                : pnl.foodCostPct <= 30
                                    ? 'Food cost is ${pnl.foodCostPct.toStringAsFixed(1)}% — within the healthy benchmark (≤ 30%). Keep it up!'
                                    : pnl.foodCostPct <= 40
                                        ? 'Food cost is ${pnl.foodCostPct.toStringAsFixed(1)}% — slightly above the 30% benchmark. Review high-cost menu items.'
                                        : 'Food cost is ${pnl.foodCostPct.toStringAsFixed(1)}% — above the 40% danger zone. Urgent review of COGS recommended.',
                            style: TextStyle(
                              color: fcColor,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildPnlCard(
    String label,
    String value,
    IconData icon,
    Color color,
    bool isDark,
    Color innerBoxBg,
    Color glassBorder,
    Color appText,
    Color appTextVariant,
  ) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(height: 12),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: appTextVariant.withOpacity(0.7),
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: appText,
                letterSpacing: -0.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImportedGraphPanel(
    Color primaryColor,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
    Color chartLabelColor,
    Color chartGridColor,
  ) {
    final title = _importedGraphTitle ?? 'Imported Graph';
    final source = _importedGraphSource ?? 'Uploaded file';
    final compactChart = ResponsiveHelper.viewportSizeOf(context).height < 820;
    return Container(
      height: compactChart ? 360 : 460,
      padding: EdgeInsets.all(compactChart ? 18 : 28),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: primaryColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.area_chart_outlined,
                  color: primaryColor,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: appText,
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${_importedGraphData.length} points from $source',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: appTextVariant, fontSize: 13),
                    ),
                  ],
                ),
              ),
              Tooltip(
                message: 'Remove imported graph',
                child: IconButton(
                  onPressed: () {
                    setState(() {
                      _importedGraphData = const [];
                      _importedGraphTitle = null;
                      _importedGraphSource = null;
                    });
                  },
                  icon: Icon(Icons.close_rounded, color: appTextVariant),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Expanded(
            child: SfCartesianChart(
              plotAreaBorderWidth: 0,
              backgroundColor: Colors.transparent,
              primaryXAxis: CategoryAxis(
                axisLine: AxisLine(width: 1, color: chartGridColor),
                majorGridLines: const MajorGridLines(width: 0),
                labelStyle: TextStyle(
                  color: chartLabelColor,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
                labelRotation: _importedGraphData.length > 10 ? -45 : 0,
              ),
              primaryYAxis: NumericAxis(
                axisLine: AxisLine(width: 1, color: chartGridColor),
                majorTickLines: const MajorTickLines(width: 0),
                majorGridLines: MajorGridLines(
                  color: chartGridColor.withValues(alpha: 0.7),
                  width: 0.7,
                ),
                labelStyle: TextStyle(
                  color: chartLabelColor,
                  fontSize: 11,
                ),
                numberFormat: NumberFormat.compact(),
              ),
              tooltipBehavior: TooltipBehavior(enable: true),
              series: <CartesianSeries>[
                SplineAreaSeries<_ChartDataPoint, String>(
                  dataSource: _importedGraphData,
                  xValueMapper: (point, _) => point.label,
                  yValueMapper: (point, _) => point.value,
                  color: primaryColor.withValues(alpha: 0.18),
                  borderColor: primaryColor,
                  borderWidth: 3,
                  markerSettings: const MarkerSettings(isVisible: true),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      primaryColor.withValues(alpha: 0.28),
                      primaryColor.withValues(alpha: 0),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ─── IMPORT GRAPH DIALOG ──────────────────────────────────────────────────

  Future<void> _showImportGraphDialog() async {
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['csv', 'xlsx', 'xls'],
        withData: true,
      );
    } catch (e) {
      if (!mounted) return;
      debugPrint('Analytics import graph file picker failed: $e');
      _showImportGraphError(
          'Could not open the file picker. Please try again.');
      return;
    }

    if (!mounted) return;
    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) {
      _showImportGraphError(
        'The selected file is empty. Choose a CSV or Excel file.',
      );
      return;
    }
    if (bytes.lengthInBytes > 5 * 1024 * 1024) {
      _showImportGraphError(
          'The graph file is too large. Use a file under 5 MB.');
      return;
    }

    final chartTitle = file.name
        .replaceAll('.csv', '')
        .replaceAll('.xlsx', '')
        .replaceAll('.xls', '')
        .trim();
    final importedTitle = chartTitle.isEmpty ? 'Imported Graph' : chartTitle;

    late final List<_ChartDataPoint> dataPoints;
    try {
      final ext = (file.extension ?? '').toLowerCase();
      if (ext == 'csv') {
        final csvString = utf8.decode(bytes);
        final rows = const CsvToListConverter(
          shouldParseNumbers: false,
        ).convert(csvString);
        dataPoints = _parseImportedGraphRows(rows);
      } else if (ext == 'xlsx' || ext == 'xls') {
        final xlsx = excel_lib.Excel.decodeBytes(bytes);
        if (xlsx.tables.isEmpty) {
          throw const FormatException('No sheets were found in the workbook.');
        }
        final sheets = xlsx.tables.values
            .where(
              (sheet) => sheet.rows.any(
                (row) => row.any(
                  (cell) =>
                      (cell?.value?.toString().trim().isNotEmpty ?? false),
                ),
              ),
            )
            .toList();
        if (sheets.isEmpty) {
          throw const FormatException(
            'No readable rows were found in the workbook.',
          );
        }
        dataPoints = _parseImportedGraphRows(
          sheets.first.rows.map(
            (row) => row.map((cell) => cell?.value?.toString() ?? '').toList(),
          ),
        );
      } else {
        throw const FormatException('Unsupported file type.');
      }
    } catch (e) {
      if (!mounted) return;
      debugPrint('Analytics import graph parse failed: $e');
      _showImportGraphError(
        'Could not read graph data. Use two columns: label and numeric value.',
      );
      return;
    }

    if (dataPoints.length < 2) {
      if (!mounted) return;
      _showImportGraphError(
        'Add at least two valid graph rows. Use two columns: label and numeric value.',
      );
      return;
    }

    if (!mounted) return;
    final shouldUseGraph = await _showImportedGraphPreview(
      importedTitle: importedTitle,
      sourceName: file.name,
      dataPoints: dataPoints,
    );

    if (!mounted || shouldUseGraph != true) return;
    setState(() {
      _importedGraphTitle = importedTitle;
      _importedGraphSource = file.name;
      _importedGraphData = dataPoints;
      _selectedReportTabs[AnalyticsReportView.sales] =
          _AnalyticsReportTab.channels;
    });
    _showImportedGraphSnack();
  }

  void _showImportGraphError(String message) {
    showAppErrorDialog(context, Exception(message));
  }

  void _showImportedGraphSnack() {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Imported graph added to ${_reportTabLabel(
          _AnalyticsReportTab.channels,
        )}.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<bool?> _showImportedGraphPreview({
    required String importedTitle,
    required String sourceName,
    required List<_ChartDataPoint> dataPoints,
  }) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final colors = context.appColors;
    final bounds = ResponsiveHelper.dialogConstraints(
      context,
      maxWidth: 900,
      maxHeight: 680,
    );
    final compactDialog = ResponsiveHelper.isCompactWithinLarge(context);
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        insetPadding: EdgeInsets.symmetric(
          horizontal: compactDialog ? 20 : 40,
          vertical: compactDialog ? 20 : 40,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: bounds.maxWidth,
            minWidth: math.min(bounds.maxWidth, 600),
            maxHeight: bounds.maxHeight,
          ),
          child: Padding(
            padding: EdgeInsets.all(compactDialog ? 20 : 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.area_chart_outlined, color: primary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        importedTitle,
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 20,
                          color: theme.textTheme.bodyLarge?.color,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '${dataPoints.length} data points ready from $sourceName. Duplicate labels are combined automatically.',
                  style: TextStyle(color: colors.textMuted, fontSize: 13),
                ),
                const SizedBox(height: 24),
                Expanded(
                  child: SfCartesianChart(
                    primaryXAxis: CategoryAxis(
                      labelRotation: dataPoints.length > 10 ? -45 : 0,
                      majorGridLines: const MajorGridLines(width: 0),
                      axisLine: const AxisLine(width: 0),
                    ),
                    primaryYAxis: NumericAxis(
                      axisLine: const AxisLine(width: 0),
                      numberFormat: NumberFormat.compactCurrency(symbol: ''),
                      majorGridLines: MajorGridLines(
                        width: 0.5,
                        color: colors.border,
                      ),
                    ),
                    tooltipBehavior: TooltipBehavior(enable: true),
                    series: <CartesianSeries>[
                      SplineAreaSeries<_ChartDataPoint, String>(
                        dataSource: dataPoints,
                        xValueMapper: (p, _) => p.label,
                        yValueMapper: (p, _) => p.value,
                        color: primary.withValues(alpha: 0.2),
                        borderColor: primary,
                        borderWidth: 3,
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            primary.withValues(alpha: 0.3),
                            primary.withValues(alpha: 0),
                          ],
                        ),
                        markerSettings: const MarkerSettings(isVisible: true),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                      icon: const Icon(Icons.add_chart_rounded, size: 18),
                      label: const Text('Use Graph'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  double? _parseImportedGraphValue(dynamic raw) {
    final text = raw?.toString().trim() ?? '';
    if (text.isEmpty) return null;
    final cleaned = text
        .replaceAll(',', '')
        .replaceAll(RegExp(r'[%\s]'), '')
        .replaceAll(RegExp(r'[^0-9.\-]'), '');
    if (cleaned.isEmpty || cleaned == '-' || cleaned == '.') return null;
    return double.tryParse(cleaned);
  }

  List<_ChartDataPoint> _parseImportedGraphRows(
    Iterable<List<dynamic>> rows,
  ) {
    final merged = <String, double>{};
    var scannedRows = 0;
    for (final row in rows) {
      if (scannedRows >= 500) break;
      scannedRows++;
      if (row.length < 2) continue;
      final label = row[0].toString().trim();
      final value = _parseImportedGraphValue(row[1]);
      if (label.isEmpty || value == null || !value.isFinite) continue;
      merged[label] = (merged[label] ?? 0) + value;
    }
    return merged.entries
        .take(250)
        .map((entry) => _ChartDataPoint(entry.key, entry.value))
        .toList();
  }

  Widget _buildKPICard(
    String label,
    String value,
    String trend,
    Color color,
    IconData icon,
    double progress,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appTextVariant,
    Color appText, {
    bool compact = false,
  }) {
    final trendIcon = trend.startsWith('+')
        ? Icons.trending_up
        : trend.startsWith('-')
            ? Icons.trending_down
            : Icons.info_outline_rounded;
    final cardPadding = compact
        ? const EdgeInsets.symmetric(horizontal: 12, vertical: 12)
        : const EdgeInsets.symmetric(horizontal: 24, vertical: 20);
    final cardRadius = compact ? 18.0 : 24.0;
    final iconBox = compact ? 32.0 : 40.0;
    final iconSize = compact ? 17.0 : 20.0;
    final badgeVertical = compact ? 4.0 : 5.0;
    final badgeHorizontal = compact ? 7.0 : 10.0;
    final labelSize = compact ? 9.0 : 10.0;
    final valueSize = compact ? 21.0 : 28.0;
    final trendSize = compact ? 10.0 : 11.0;
    final cardHeight = compact ? 148.0 : 180.0;

    final Widget frontCard = Container(
      padding: cardPadding,
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(cardRadius),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                width: iconBox,
                height: iconBox,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(compact ? 10 : 12),
                ),
                child: Icon(icon, color: color, size: iconSize),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: badgeHorizontal,
                    vertical: badgeVertical,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(trendIcon, color: color, size: compact ? 11 : 12),
                      SizedBox(width: compact ? 4 : 6),
                      Flexible(
                        child: Text(
                          trend,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: color,
                            fontSize: trendSize,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 10 : 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: appTextVariant.withOpacity(0.7),
                  fontSize: labelSize,
                  fontWeight: FontWeight.w800,
                  letterSpacing: compact ? 0.6 : 1.2,
                ),
              ),
              SizedBox(height: compact ? 4 : 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  maxLines: 1,
                  style: TextStyle(
                    color: appText,
                    fontSize: valueSize,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.6,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 12 : 20),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress,
              backgroundColor: glassBorder.withOpacity(0.5),
              valueColor: AlwaysStoppedAnimation<Color>(color),
              minHeight: compact ? 3 : 4,
            ),
          ),
        ],
      ),
    );

    final Widget backCard = Container(
      padding: cardPadding,
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(cardRadius),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                label.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: compact ? 10 : 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: compact ? 0.6 : 1.2,
                ),
              ),
              Icon(Icons.help_outline, color: color, size: compact ? 16 : 18),
            ],
          ),
          SizedBox(height: compact ? 8 : 12),
          Expanded(
            child: SingleChildScrollView(
              child: Text(
                _getCardExplanation(label),
                style: TextStyle(
                  color: appText.withOpacity(0.9),
                  fontSize: compact ? 10.5 : 12,
                  height: 1.4,
                ),
              ),
            ),
          ),
          SizedBox(height: compact ? 8 : 12),
          Text(
            'Value: $value ($trend)',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: appTextVariant,
              fontSize: compact ? 10 : 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );

    return SizedBox(
      height: cardHeight,
      child: FlippableCard(front: frontCard, back: backCard),
    );
  }

  Widget _buildBentoMain(
    List<QueryDocumentSnapshot> orders,
    List<AggregatorConfig> aggregatorConfigs,
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
    Color chartLabelColor,
    Color chartGridColor,
  ) {
    return _responsiveSplit(
      breakpoint: 1100,
      leftFlex: 2,
      rightFlex: 1,
      left: _buildSalesTrendSection(
        orders,
        primaryColor,
        isDark,
        cardBg,
        glassBorder,
        premiumShadow,
        appText,
        appTextVariant,
        chartLabelColor,
        chartGridColor,
      ),
      right: _buildChannelDistributionSection(
        orders,
        aggregatorConfigs,
        primaryColor,
        isDark,
        cardBg,
        glassBorder,
        premiumShadow,
        appText,
        appTextVariant,
        chartLabelColor,
      ),
    );
  }

  Widget _buildSalesTrendSection(
    List<QueryDocumentSnapshot> orders,
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
    Color chartLabelColor,
    Color chartGridColor,
  ) {
    final diff = _dateRange.end.difference(_dateRange.start);
    final isHourly = diff.inHours <= 48;

    final Map<String, double> salesData = {};

    if (isHourly) {
      final spansMultipleDates =
          _dateRange.start.year != _dateRange.end.year ||
              _dateRange.start.month != _dateRange.end.month ||
              _dateRange.start.day != _dateRange.end.day;
      final labelFormat = spansMultipleDates
          ? DateFormat('MMM dd HH:00')
          : DateFormat('HH:00');
      for (int i = 0; i <= diff.inHours; i++) {
        final time = _dateRange.start.add(Duration(hours: i));
        final label = labelFormat.format(time);
        salesData[label] = 0;
      }

      for (var doc in orders) {
        final data = _docData(doc);
        final timestamp = _orderTimestamp(data);
        if (timestamp == null) continue;
        final label = labelFormat.format(timestamp);
        if (salesData.containsKey(label)) {
          salesData[label] = (salesData[label] ?? 0) + _orderTotal(data);
        }
      }
    } else {
      for (int i = 0; i <= diff.inDays; i++) {
        final time = _dateRange.start.add(Duration(days: i));
        final label = DateFormat('MMM dd').format(time);
        salesData[label] = 0;
      }

      for (var doc in orders) {
        final data = _docData(doc);
        final timestamp = _orderTimestamp(data);
        if (timestamp == null) continue;
        final label = DateFormat('MMM dd').format(timestamp);
        if (salesData.containsKey(label)) {
          salesData[label] = (salesData[label] ?? 0) + _orderTotal(data);
        }
      }
    }

    final trendData = salesData.entries.map((e) {
      return {'label': e.key, 'value': e.value};
    }).toList();

    final compactChart = ResponsiveHelper.viewportSizeOf(context).height < 820;
    return Container(
      height: compactChart ? 380 : 500, // Kept fixed to ensure chart renders correctly
      padding: EdgeInsets.all(compactChart ? 18 : 32),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isHourly ? 'Hourly Sales' : 'Sales Trend',
                      style: TextStyle(
                        color: appText,
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      isHourly
                          ? 'Volume breakdown by hour'
                          : 'Daily order volume distribution',
                      style: TextStyle(
                        color: appTextVariant.withOpacity(0.6),
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 32),
          Expanded(
            child: SfCartesianChart(
              plotAreaBorderWidth: 0,
              backgroundColor: Colors.transparent,
              primaryXAxis: CategoryAxis(
                axisLine: AxisLine(width: 1, color: chartGridColor),
                majorGridLines: const MajorGridLines(width: 0),
                labelStyle: TextStyle(
                  color: chartLabelColor,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
                labelRotation: isHourly ? -45 : 0,
              ),
              primaryYAxis: NumericAxis(
                isVisible: true,
                axisLine: const AxisLine(width: 0),
                labelStyle: TextStyle(
                  color: chartLabelColor.withOpacity(0.8),
                  fontSize: 10,
                ),
                majorGridLines: MajorGridLines(
                  width: 1,
                  color: chartGridColor,
                  dashArray: const [5, 5],
                ),
              ),
              series: <CartesianSeries<dynamic, String>>[
                ColumnSeries<dynamic, String>(
                  dataSource: trendData,
                  xValueMapper: (datum, _) => datum['label'],
                  yValueMapper: (datum, _) => datum['value'],
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(8),
                  ),
                  color: primaryColor,
                ),
              ],
              tooltipBehavior: TooltipBehavior(
                enable: true,
                header: isHourly ? 'Hour' : 'Date',
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChannelDistributionSection(
    List<QueryDocumentSnapshot> orders,
    List<AggregatorConfig> aggregatorConfigs,
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
    Color chartLabelColor,
  ) {
    final aggregatorCounts = <String, int>{};
    for (final config in aggregatorConfigs) {
      if (config.isActive) {
        aggregatorCounts[config.sourceKey.toLowerCase()] = 0;
      }
    }

    int delivery = 0,
        takeaway = 0,
        dinein = 0,
        qrtable = 0,
        whatsapp = 0,
        other = 0;

    for (var doc in orders) {
      final data = doc.data() as Map<String, dynamic>;
      final type = AppConstants.normalizeOrderType(
        (data['Order_type'] ??
                data['orderType'] ??
                data['type'] ??
                data['fulfillmentType'])
            ?.toString(),
      );
      final source = (data['orderSource'] ??
              data['Order_source'] ??
              data['source'] ??
              data['platform'] ??
              '')
          .toString()
          .trim()
          .toLowerCase();

      final charge = AggregatorService.calculateOrderCharge(
        data,
        configs: aggregatorConfigs,
      );

      if (charge.isAggregator) {
        final sourceKey = charge.sourceKey.toLowerCase();
        aggregatorCounts[sourceKey] = (aggregatorCounts[sourceKey] ?? 0) + 1;
      } else if (source == 'qr_table' || source == 'qr') {
        qrtable++;
      } else if (source == 'whatsapp') {
        whatsapp++;
      } else if (type == AppConstants.orderTypeDelivery) {
        delivery++;
      } else if (type == AppConstants.orderTypeTakeaway ||
          type == AppConstants.orderTypePickup) {
        takeaway++;
      } else if (type == AppConstants.orderTypeDineIn) {
        dinein++;
      } else {
        other++;
      }
    }
    int total = orders.length;

    final channelData = [
      if (other > 0)
        {
          'label': 'Other / Walk-in',
          'value': total > 0 ? (other / total * 100).toDouble() : 0.0,
          'color': Colors.blueGrey,
          'raw': other,
        },
      {
        'label': 'Dine In',
        'value': total > 0 ? (dinein / total * 100).toDouble() : 0.0,
        'color': primaryColor,
        'raw': dinein,
      },
      {
        'label': 'Take Away',
        'value': total > 0 ? (takeaway / total * 100).toDouble() : 0.0,
        'color': Colors.orange,
        'raw': takeaway,
      },
      {
        'label': 'Delivery',
        'value': total > 0 ? (delivery / total * 100).toDouble() : 0.0,
        'color': Colors.blue,
        'raw': delivery,
      },
      {
        'label': 'QR Table',
        'value': total > 0 ? (qrtable / total * 100).toDouble() : 0.0,
        'color': Colors.cyan,
        'raw': qrtable,
      },
      {
        'label': 'WhatsApp',
        'value': total > 0 ? (whatsapp / total * 100).toDouble() : 0.0,
        'color': const Color(0xFF25D366),
        'raw': whatsapp,
      },
    ];

    aggregatorCounts.forEach((sourceKey, aggCount) {
      final config = aggregatorConfigs.firstWhere(
        (c) => c.sourceKey.toLowerCase() == sourceKey,
        orElse: () => AggregatorConfig.fallback(
          id: sourceKey,
          name: sourceKey.toUpperCase(),
          sourceKey: sourceKey,
        ),
      );
      final share = total > 0 ? (aggCount / total * 100).toDouble() : 0.0;
      channelData.add({
        'label': config.name,
        'value': share,
        'color': _getAggregatorColor(sourceKey),
        'raw': aggCount,
      });
    });

    final compactChart = ResponsiveHelper.viewportSizeOf(context).height < 820;
    return Container(
      height: compactChart ? 380 : 500, // Kept fixed to match adjacent chart
      padding: EdgeInsets.all(compactChart ? 18 : 32),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Channel Dist.',
            style: TextStyle(
              color: appText,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 32),
          SizedBox(
            height: 220,
            child: SfCircularChart(
              series: <CircularSeries>[
                DoughnutSeries<dynamic, String>(
                  dataSource: channelData,
                  xValueMapper: (datum, _) => datum['label'],
                  yValueMapper: (datum, _) => datum['value'],
                  pointColorMapper: (datum, _) => datum['color'],
                  innerRadius: '75%',
                  radius: '100%',
                  cornerStyle: CornerStyle.bothCurve,
                ),
              ],
              annotations: <CircularChartAnnotation>[
                CircularChartAnnotation(
                  widget: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        total.toString(),
                        style: TextStyle(
                          color: chartLabelColor,
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        'TOTAL VOL',
                        style: TextStyle(
                          color: chartLabelColor.withOpacity(0.6),
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: Column(
                children: channelData
                    .where((d) => (d['raw'] as int) > 0 || total == 0)
                    .map((d) {
                  return _buildChannelLegend(
                    d['label'] as String,
                    '${(d['value'] as double).toStringAsFixed(1)}%',
                    d['color'] as Color,
                    appText,
                  );
                }).toList(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChannelLegend(
    String label,
    String pct,
    Color color,
    Color appText,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 12),
              Text(
                label,
                style: TextStyle(
                  color: appText,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          Text(
            pct,
            style: TextStyle(
              color: appText,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLeaderboardsRow(
    List<QueryDocumentSnapshot> orders,
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    return _responsiveWrap(
      [
        _buildRiderLeaderboard(
          orders,
          primaryColor,
          isDark,
          cardBg,
          innerBoxBg,
          glassBorder,
          premiumShadow,
          appText,
          appTextVariant,
        ),
        _buildProductLeaderboard(
          orders,
          primaryColor,
          isDark,
          cardBg,
          innerBoxBg,
          glassBorder,
          premiumShadow,
          appText,
          appTextVariant,
        ),
        _buildCustomerLeaderboard(
          orders,
          primaryColor,
          isDark,
          cardBg,
          innerBoxBg,
          glassBorder,
          premiumShadow,
          appText,
          appTextVariant,
        ),
      ],
      minItemWidth: 300,
      spacing: 24,
      runSpacing: 24,
    );
  }

  Widget _buildRiderLeaderboard(
    List<QueryDocumentSnapshot> orders,
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    if (orders.isEmpty) {
      return _buildLeaderboardBox(
        'Top Riders',
        Icons.delivery_dining,
        primaryColor,
        cardBg,
        glassBorder,
        premiumShadow,
        appText,
        [
          Center(
            child: Text(
              'No data',
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 12,
              ),
            ),
          ),
        ],
      );
    }

    final Map<String, int> riderDeliveries = {};
    final Map<String, double> riderRatings = {}; // Default ratings

    for (var doc in orders) {
      final data = doc.data() as Map<String, dynamic>;

      // Greedy extraction for rider name/ID
      final riderName = (data['riderName'] ??
              data['rider_name'] ??
              data['driverName'] ??
              data['driver_name'] ??
              (data['rider_info'] is Map ? data['rider_info']['name'] : null) ??
              data['riderId'] ??
              data['rider_id'] ??
              'Rider')
          .toString();

      if (riderName != 'Rider' && riderName.isNotEmpty) {
        riderDeliveries[riderName] = (riderDeliveries[riderName] ?? 0) + 1;
        riderRatings[riderName] = 4.8;
      }
    }

    final sortedRiders = riderDeliveries.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topRiders = sortedRiders.take(5).toList();

    return _buildLeaderboardBox(
      'Top Riders',
      Icons.delivery_dining,
      primaryColor,
      cardBg,
      glassBorder,
      premiumShadow,
      appText,
      [
        if (topRiders.isEmpty)
          const Center(
            child: Text(
              'No delivery data',
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
          )
        else
          ...topRiders.asMap().entries.map((e) {
            final index = e.key + 1;
            final name = e.value.key;
            final count = e.value.value;
            return _buildLeaderboardItem(
              name,
              '$count Deliveries',
              riderRatings[name]?.toStringAsFixed(1) ?? '4.8',
              index.toString(),
              '',
              primaryColor,
              appText,
              appTextVariant,
              innerBoxBg,
              glassBorder,
            );
          }),
      ],
    );
  }

  Widget _buildProductLeaderboard(
    List<QueryDocumentSnapshot> orders,
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    if (orders.isEmpty) {
      return _buildLeaderboardBox(
        'Best Sellers',
        Icons.restaurant_menu,
        primaryColor,
        cardBg,
        glassBorder,
        premiumShadow,
        appText,
        [
          const Center(
            child: Text(
              'No data',
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ),
        ],
      );
    }

    final Map<String, double> productSales = {};
    for (var doc in orders) {
      final data = _docData(doc);
      // Support 'items', 'orderItems', 'cartItems', and 'cart'
      final items = (data['items'] ??
              data['orderItems'] ??
              data['cartItems'] ??
              data['cart']) as List? ??
          [];
      for (var item in items) {
        if (item is! Map) continue;
        final status = (item['status'] ?? '').toString().toLowerCase().trim();
        if (item['isCancelled'] == true ||
            status == 'cancelled' ||
            status == 'canceled' ||
            status == 'void' ||
            status == 'voided') {
          continue;
        }
        final name = item['name']?.toString() ?? 'Unknown';
        final rawQty = item['quantity'] ?? item['qty'];
        final qty = rawQty is num
            ? rawQty.toDouble()
            : (double.tryParse(rawQty?.toString() ?? '') ?? 1.0);
        if (!qty.isFinite || qty <= 0) continue;
        productSales[name] = (productSales[name] ?? 0) + qty;
      }
    }
    final sortedProducts = productSales.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topProducts = sortedProducts.take(5).toList();

    return _buildLeaderboardBox(
      'Best Sellers',
      Icons.restaurant_menu,
      primaryColor,
      cardBg,
      glassBorder,
      premiumShadow,
      appText,
      [
        if (topProducts.isEmpty)
          Center(
            child: Text(
              'No data',
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 12,
              ),
            ),
          )
        else
          ...topProducts.map(
            (e) => _buildLeaderboardItem(
              e.key,
              '${e.value} Sold',
              e == topProducts.first ? '#1 Choice' : 'Popular',
              '',
              '',
              primaryColor,
              appText,
              appTextVariant,
              innerBoxBg,
              glassBorder,
              isProduct: true,
            ),
          ),
      ],
    );
  }

  Widget _buildCustomerLeaderboard(
    List<QueryDocumentSnapshot> orders,
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    if (orders.isEmpty) {
      return _buildLeaderboardBox(
        'Loyal Patrons',
        Icons.groups,
        primaryColor,
        cardBg,
        glassBorder,
        premiumShadow,
        appText,
        [
          Center(
            child: Text(
              'No data',
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 12,
              ),
            ),
          ),
        ],
      );
    }

    final Map<String, double> customerSpend = {};
    for (var doc in orders) {
      final data = _docData(doc);
      final customerKey = _customerKey(data);
      if (customerKey.isEmpty) continue; // Skip anonymous walk-ins and guests
      final name = (data['customerName'] ??
              data['customer_name'] ??
              data['name'] ??
              data['customerPhone'] ??
              customerKey)
          .toString()
          .trim();
      customerSpend[name] = (customerSpend[name] ?? 0) + _orderTotal(data);
    }
    final sortedCustomers = customerSpend.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topCustomers = sortedCustomers.take(5).toList();

    return _buildLeaderboardBox(
      'Loyal Patrons',
      Icons.groups,
      primaryColor,
      cardBg,
      glassBorder,
      premiumShadow,
      appText,
      [
        if (topCustomers.isEmpty)
          Center(
            child: Text(
              'No customer data',
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 12,
              ),
            ),
          )
        else
          ...topCustomers.map(
            (e) => _buildLeaderboardItem(
              e.key,
              'LTV Enthusiast',
              CurrencyFormatter.format(e.value),
              e.key.trim().length >= 2
                  ? e.key.trim().substring(0, 2).toUpperCase()
                  : (e.key.trim().isNotEmpty
                      ? e.key.trim().toUpperCase()
                      : '?'),
              '',
              primaryColor,
              appText,
              appTextVariant,
              innerBoxBg,
              glassBorder,
              isAvatar: true,
            ),
          ),
      ],
    );
  }

  Widget _buildLeaderboardBox(
    String title,
    IconData icon,
    Color primaryColor,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    List<Widget> items,
  ) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: appText,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Icon(
                Icons.info_outline,
                color: Theme.of(context).hintColor,
                size: 20,
              ),
            ],
          ),
          const SizedBox(height: 24),
          ...items,
        ],
      ),
    );
  }

  Widget _buildLeaderboardItem(
    String name,
    String sub,
    String stat,
    String rank,
    String img,
    Color primaryColor,
    Color appText,
    Color appTextVariant,
    Color innerBoxBg,
    Color glassBorder, {
    bool isProduct = false,
    bool isAvatar = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: innerBoxBg, // ✅ Clean inner box for everything
          border: Border.all(
            color: isProduct && stat == '#1 Choice'
                ? primaryColor.withOpacity(0.3)
                : glassBorder,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            if (isAvatar)
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: primaryColor.withOpacity(0.1),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  rank,
                  style: TextStyle(
                    color: primaryColor,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              )
            else
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: primaryColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(isProduct ? 8 : 20),
                ),
                child: Icon(Icons.person, color: primaryColor, size: 20),
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: TextStyle(
                      color: appText,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    sub,
                    style: TextStyle(
                      color: appTextVariant,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            Text(
              stat,
              style: TextStyle(
                color: primaryColor,
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLiveTransactionTable(
    List<QueryDocumentSnapshot> orders,
    Color primaryColor,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    final isCurrentDayOnly = _isLast24h();
    // Always respect the exact fetched date range (prevents Last 24h KPI vs table mismatch)
    final filteredOrders = orders.toList();

    // Sort by timestamp descending
    filteredOrders.sort((a, b) {
      final aTs = _orderTimestamp(_docData(a));
      final bTs = _orderTimestamp(_docData(b));
      if (aTs == null && bTs == null) return 0;
      if (aTs == null) return 1;
      if (bTs == null) return -1;
      return bTs.compareTo(aTs);
    });

    final recentOrders = filteredOrders.take(50).toList();

    return Container(
      width: double.infinity,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.all(
              ResponsiveHelper.isCompactWithinLarge(context) ? 18 : 32,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  isCurrentDayOnly
                      ? 'Live Transaction Flow'
                      : 'Transaction Flow',
                  style: TextStyle(
                    color: appText,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Row(
                  children: [
                    Icon(
                      Icons.circle,
                      color: isCurrentDayOnly ? Colors.green : primaryColor,
                      size: 8,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      isCurrentDayOnly
                          ? 'TODAY'
                          : '${filteredOrders.length} IN RANGE',
                      style: TextStyle(
                        color: isCurrentDayOnly ? Colors.green : primaryColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (recentOrders.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Column(
                children: [
                  Icon(
                    Icons.receipt_long_outlined,
                    color: Theme.of(context).dividerColor,
                    size: 48,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isCurrentDayOnly
                        ? 'No transactions recorded today'
                        : 'No transactions recorded for this period',
                    style: TextStyle(
                      color: appTextVariant.withOpacity(0.5),
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final tableWidth = math.max(constraints.maxWidth, 960.0);
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: tableWidth,
                    child: Table(
                      columnWidths: const {
                        0: FlexColumnWidth(1.1),
                        1: FlexColumnWidth(1.6),
                        2: FlexColumnWidth(1.2),
                        3: FlexColumnWidth(1.0),
                        4: FlexColumnWidth(1.8),
                        5: FlexColumnWidth(1.0),
                        6: FlexColumnWidth(1.1),
                      },
                      children: [
                        _buildTableRow(
                          [
                            'Order ID',
                            'Customer',
                            'Status',
                            'Channel',
                            'Tender',
                            'Time',
                            'Amount',
                          ],
                          primaryColor,
                          isDark,
                          innerBoxBg,
                          glassBorder,
                          appText,
                          appTextVariant,
                          isHeader: true,
                        ),
                        ...recentOrders.map((doc) {
                          final data = _docData(doc);
                          final timestamp = _orderTimestamp(data);
                          final rawOrderId =
                              (data['orderId'] ?? data['orderNumber'] ?? doc.id).toString();
                          final displayOrderId = rawOrderId.length > 8
                              ? rawOrderId.substring(0, 8)
                              : rawOrderId;
                          final channel = (data['Order_source'] ??
                                  data['orderSource'] ??
                                  data['source'] ??
                                  data['platform'] ??
                                  data['Order_type'] ??
                                  'POS')
                              .toString();
                          return _buildTableRow(
                            [
                              displayOrderId.isEmpty ? 'Unknown' : displayOrderId,
                              data['customerName']?.toString() ?? 'Guest',
                              data['status']?.toString() ?? 'Pending',
                              channel,
                              _tenderSummary(data),
                              timestamp == null ? '--' : timeago(timestamp),
                              CurrencyFormatter.format(_orderTotal(data)),
                            ],
                            primaryColor,
                            isDark,
                            innerBoxBg,
                            glassBorder,
                            appText,
                            appTextVariant,
                          );
                        }),
                      ],
                    ),
                  ),
                );
              },
            ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Future<HRAnalyticsSnapshot> _aggregateHRAnalytics(
    List<String> effectiveBranchIds,
    DateTime start,
    DateTime end,
  ) async {
    final payrollService = PayrollService();
    var current = DateTime(start.year, start.month);
    final limit = DateTime(end.year, end.month);
    
    final futures = <Future<HRAnalyticsSnapshot>>[];
    while (!current.isAfter(limit)) {
      futures.add(payrollService.getHRAnalyticsSnapshot(
        branchIds: effectiveBranchIds,
        month: current.month,
        year: current.year,
      ));
      current = DateTime(current.year, current.month + 1);
    }
    
    final snapshots = await Future.wait(futures);
    final validSnapshots = snapshots.where((s) => s.hasData).toList();
    
    if (validSnapshots.isEmpty) {
      return HRAnalyticsSnapshot.empty(end.month, end.year);
    }
    
    int staffCount = 0;
    double totalPayrollCost = 0;
    double totalAvgNetPay = 0;
    double totalAttendanceRate = 0;
    double totalAbsenteeRate = 0;
    double totalNetAttendanceRate = 0;
    int approvedLeaveDays = 0;
    int unpaidLeaveDays = 0;
    int pendingLeaveCount = 0;
    bool isProjected = false;

    for (final s in validSnapshots) {
      staffCount = s.staffCount > staffCount ? s.staffCount : staffCount; // max staff count
      totalPayrollCost += s.totalPayrollCost;
      totalAvgNetPay += s.avgNetPay;
      totalAttendanceRate += s.attendanceRate;
      totalAbsenteeRate += s.absenteeRate;
      totalNetAttendanceRate += s.netAttendanceRate;
      approvedLeaveDays += s.approvedLeaveDays;
      unpaidLeaveDays += s.unpaidLeaveDays;
      pendingLeaveCount += s.pendingLeaveCount;
      if (s.isProjected) isProjected = true;
    }
    
    final count = validSnapshots.length;
    
    return HRAnalyticsSnapshot(
      staffCount: staffCount,
      totalPayrollCost: totalPayrollCost,
      avgNetPay: totalAvgNetPay / count,
      attendanceRate: totalAttendanceRate / count,
      absenteeRate: totalAbsenteeRate / count,
      netAttendanceRate: totalNetAttendanceRate / count,
      month: end.month,
      year: end.year,
      hasData: true,
      isProjected: isProjected,
      approvedLeaveDays: approvedLeaveDays,
      unpaidLeaveDays: unpaidLeaveDays,
      pendingLeaveCount: pendingLeaveCount,
    );
  }

  // ✅ Component 8: Wired to PayrollService.getHRAnalyticsSnapshot() for real data
  Widget _buildPayrollExpensesReport(
    Color primaryColor,
    List<String> effectiveBranchIds,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    // HR/payroll is now aggregated across the entire date range correctly.
    final start = _dateRange.start;
    final end = _dateRange.end;
    
    String displayDate;
    if (start.month == end.month && start.year == end.year) {
      displayDate = '${_getMonthName(start.month)} ${start.year}';
    } else if (start.year == end.year) {
      displayDate = '${_getMonthName(start.month)} - ${_getMonthName(end.month)} ${start.year}';
    } else {
      displayDate = '${_getMonthName(start.month)} ${start.year} - ${_getMonthName(end.month)} ${end.year}';
    }
    
    final hrKey =
        '${effectiveBranchIds.join(",")}|${start.millisecondsSinceEpoch}|${end.millisecondsSinceEpoch}';
    if (_hrFuture == null || _hrQueryKey != hrKey) {
      _hrQueryKey = hrKey;
      _hrFuture = _aggregateHRAnalytics(
        effectiveBranchIds,
        _dateRange.start,
        _dateRange.end,
      );
    }
    // Also get revenue from the order stream for payroll-% calculation
    // We derive it from the parent StreamBuilder's allOrders. Since we can't
    // access it here directly we re-read it via FutureBuilder as a snapshot.
    final compactHr = ResponsiveHelper.isCompactWithinLarge(context);
    final hrPad = compactHr ? 18.0 : 28.0;
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(hrPad, hrPad, hrPad, compactHr ? 12 : 16),
            child: Wrap(
              spacing: 12,
              runSpacing: 10,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: primaryColor.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            Icons.payments_rounded,
                            color: primaryColor,
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          'Payroll & HR Report',
                          style: TextStyle(
                            color: appText,
                            fontSize: compactHr ? 18 : 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Saved payroll with attendance projection fallback',
                      style: TextStyle(
                        color: appTextVariant.withOpacity(0.6),
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: primaryColor.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    displayDate,
                    style: TextStyle(
                      color: primaryColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          FutureBuilder<HRAnalyticsSnapshot>(
            future: _hrFuture,
            builder: (context, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return Padding(
                  padding: EdgeInsets.fromLTRB(hrPad, 8, hrPad, compactHr ? 20 : 28),
                  child: const Column(
                    children: [
                      QoreKpiGridSkeleton(count: 4, cardHeight: 96),
                      SizedBox(height: 16),
                      QoreChartSkeleton(height: 200),
                    ],
                  ),
                );
              }
              if (snap.hasError) {
                return LargeScreenErrorState(
                  title: 'Payroll report could not load',
                  message:
                      'Refresh this report. If payroll data still does not load, contact an admin.',
                  source: 'AnalyticsScreenLarge.payrollReport',
                  error: snap.error,
                  compact: true,
                );
              }
              final hr = snap.data!;
              if (!hr.hasData) {
                return Padding(
                  padding: EdgeInsets.fromLTRB(
                    hrPad,
                    8,
                    hrPad,
                    compactHr ? 20 : 36,
                  ),
                  child: Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: innerBoxBg,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: primaryColor.withValues(alpha: 0.1),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          color: primaryColor.withValues(alpha: 0.4),
                          size: 36,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'No payroll run found for $displayDate',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: appText,
                                  fontSize: 15,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Go to Payroll → Run Payroll to compute and save this month\'s payroll.',
                                style: TextStyle(
                                  color: appTextVariant,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              return Column(
                children: [
                  // KPI Grid — row 1: payroll
                  Padding(
                    padding: EdgeInsets.fromLTRB(hrPad, 0, hrPad, 12),
                    child: _responsiveWrap(
                      [
                        _buildHRKpiCard(
                          'Active Staff',
                          '${hr.staffCount}',
                          Icons.groups_rounded,
                          Colors.blue,
                          isDark,
                          innerBoxBg,
                          glassBorder,
                          appText,
                          appTextVariant,
                        ),
                        _buildHRKpiCard(
                          'Total Net Pay',
                          CurrencyFormatter.format(hr.totalPayrollCost),
                          Icons.payments_rounded,
                          Colors.green,
                          isDark,
                          innerBoxBg,
                          glassBorder,
                          appText,
                          appTextVariant,
                        ),
                        _buildHRKpiCard(
                          'Avg Net Pay',
                          CurrencyFormatter.format(hr.avgNetPay),
                          Icons.person_rounded,
                          Colors.orange,
                          isDark,
                          innerBoxBg,
                          glassBorder,
                          appText,
                          appTextVariant,
                        ),
                        _buildHRKpiCard(
                          'Attendance Rate',
                          '${(hr.attendanceRate * 100).toStringAsFixed(3)}%',
                          Icons.how_to_reg_rounded,
                          hr.attendanceRate >= 0.85
                              ? Colors.green
                              : Colors.orange,
                          isDark,
                          innerBoxBg,
                          glassBorder,
                          appText,
                          appTextVariant,
                        ),
                      ],
                      minItemWidth: 210,
                      spacing: 16,
                      runSpacing: 16,
                    ),
                  ),
                  // KPI Grid — row 2: leave management
                  Padding(
                    padding: EdgeInsets.fromLTRB(hrPad, 0, hrPad, 16),
                    child: _responsiveWrap(
                      [
                        _buildHRKpiCard(
                          'Approved Leave Days',
                          '${hr.approvedLeaveDays}',
                          Icons.event_available_rounded,
                          const Color(0xFF22C55E),
                          isDark,
                          innerBoxBg,
                          glassBorder,
                          appText,
                          appTextVariant,
                        ),
                        _buildHRKpiCard(
                          'Unpaid Leave Days',
                          '${hr.unpaidLeaveDays}',
                          Icons.event_busy_rounded,
                          const Color(0xFFEF4444),
                          isDark,
                          innerBoxBg,
                          glassBorder,
                          appText,
                          appTextVariant,
                        ),
                        _buildHRKpiCard(
                          'Pending Leave Req.',
                          '${hr.pendingLeaveCount}',
                          Icons.pending_actions_rounded,
                          hr.pendingLeaveCount > 0 ? Colors.amber : Colors.grey,
                          isDark,
                          innerBoxBg,
                          glassBorder,
                          appText,
                          appTextVariant,
                        ),
                        _buildHRKpiCard(
                          'Total Leave Days',
                          '${hr.approvedLeaveDays + hr.unpaidLeaveDays}',
                          Icons.calendar_month_rounded,
                          primaryColor,
                          isDark,
                          innerBoxBg,
                          glassBorder,
                          appText,
                          appTextVariant,
                        ),
                      ],
                      minItemWidth: 210,
                      spacing: 16,
                      runSpacing: 16,
                    ),
                  ),
                  // Payroll + leave summary hint bar
                  Padding(
                    padding: EdgeInsets.fromLTRB(hrPad, 0, hrPad, hrPad),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: primaryColor.withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: primaryColor.withValues(alpha: 0.12),
                        ),
                      ),
                      child: Wrap(
                        spacing: 24,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.bar_chart_rounded,
                                color: primaryColor,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                hr.isProjected
                                    ? 'Projected payroll: '
                                    : 'Payroll: ',
                                style: TextStyle(
                                  color: appTextVariant,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                CurrencyFormatter.format(hr.totalPayrollCost),
                                style: TextStyle(
                                  color: primaryColor,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                          Container(
                            width: 1,
                            height: 16,
                            color: primaryColor.withValues(alpha: 0.2),
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.trending_down_rounded,
                                color: hr.absenteeRate > 0.15
                                    ? Colors.red
                                    : Colors.green,
                                size: 16,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Absentee: ${(hr.absenteeRate * 100).toStringAsFixed(3)}%',
                                style: TextStyle(
                                  color: hr.absenteeRate > 0.15
                                      ? Colors.red
                                      : Colors.green,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                          if (hr.approvedLeaveDays + hr.unpaidLeaveDays >
                              0) ...[
                            Container(
                              width: 1,
                              height: 16,
                              color: primaryColor.withValues(alpha: 0.2),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.beach_access_rounded,
                                  color: Color(0xFF22C55E),
                                  size: 16,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '${hr.approvedLeaveDays}d paid · ${hr.unpaidLeaveDays}d unpaid leave',
                                  style: const TextStyle(
                                    color: Color(0xFF22C55E),
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ],
                          if (hr.pendingLeaveCount > 0) ...[
                            Container(
                              width: 1,
                              height: 16,
                              color: primaryColor.withValues(alpha: 0.2),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.pending_actions_rounded,
                                  color: Colors.amber,
                                  size: 16,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '${hr.pendingLeaveCount} pending approval',
                                  style: const TextStyle(
                                    color: Colors.amber,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  String _getMonthName(int month) {
    const months = [
      '',
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    return month >= 1 && month <= 12 ? months[month] : '';
  }

  Widget _buildHRKpiCard(
    String label,
    String value,
    IconData icon,
    Color color,
    bool isDark,
    Color innerBoxBg,
    Color glassBorder,
    Color appText,
    Color appTextVariant,
  ) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, color: color, size: 16),
              ),
              const Spacer(),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            value,
            style: TextStyle(
              color: appText,
              fontSize: 22,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 3),
          Text(label, style: TextStyle(color: appTextVariant, fontSize: 12)),
        ],
      ),
    );
  }

  String timeago(DateTime dt) {
    final diff = TimeUtils.nowQatar().difference(dt);
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return DateFormat('MMM dd').format(dt);
  }

  String _tenderSummary(Map<String, dynamic> data) {
    final rawPayments = data['payments'];
    if (rawPayments is List && rawPayments.isNotEmpty) {
      final partsSummary = <String>[];
      for (final rawP in rawPayments) {
        if (rawP is! Map) continue;
        final p = Map<String, dynamic>.from(rawP);
        final nested = p['payments'];
        final parts = (nested is List && nested.isNotEmpty) ? nested : [p];
        for (final part in parts) {
          if (part is! Map) continue;
          final pMap = Map<String, dynamic>.from(part);
          final m = (pMap['method'] ?? pMap['paymentMethod'] ?? '')
              .toString()
              .toLowerCase()
              .trim();
          final applied = (pMap['appliedAmount'] as num?)?.toDouble();
          final amt = (pMap['amount'] as num?)?.toDouble() ?? 0.0;
          final chg = (pMap['change'] as num?)?.toDouble() ?? 0.0;
          final sliceAmt = (applied != null && applied > 0)
              ? applied
              : (amt - chg > 0 ? amt - chg : amt);
          if (sliceAmt <= 0) continue;

          String label;
          if (ProfitLossService.isPointsOrLoyaltyMethod(m)) {
            label = 'Pts: ${sliceAmt.toStringAsFixed(0)}';
          } else if (m.contains('wallet')) {
            label = 'Wallet: ${sliceAmt.toStringAsFixed(0)}';
          } else if (m.contains('cash') || m == 'cod') {
            label = 'Cash: ${sliceAmt.toStringAsFixed(0)}';
          } else if (m.contains('card') ||
              m.contains('visa') ||
              m.contains('master') ||
              m.contains('debit') ||
              m.contains('credit')) {
            label = 'Card: ${sliceAmt.toStringAsFixed(0)}';
          } else if (m.contains('online') ||
              m.contains('upi') ||
              m.contains('bank') ||
              m.contains('tap') ||
              m.contains('stripe')) {
            label = 'Online: ${sliceAmt.toStringAsFixed(0)}';
          } else {
            label = '${m.isEmpty ? 'Other' : m}: ${sliceAmt.toStringAsFixed(0)}';
          }
          partsSummary.add(label);
        }
      }
      if (partsSummary.isNotEmpty) {
        return partsSummary.join(' + ');
      }
    }

    final pm = _paymentMethodKey(data);
    if (ProfitLossService.isPointsOrLoyaltyMethod(pm)) {
      return 'Loyalty Points';
    } else if (pm.contains('wallet')) {
      return 'Wallet';
    } else if (pm.contains('cash') || pm == 'cod') {
      return 'Cash';
    } else if (pm.contains('card') ||
        pm.contains('visa') ||
        pm.contains('master') ||
        pm.contains('debit') ||
        pm.contains('credit')) {
      return 'Card';
    } else if (pm.contains('online') ||
        pm.contains('upi') ||
        pm.contains('bank') ||
        pm.contains('tap') ||
        pm.contains('stripe')) {
      return 'Online';
    }
    return pm.isNotEmpty ? pm.toUpperCase() : 'Standard';
  }

  TableRow _buildTableRow(
    List<String> cells,
    Color primaryColor,
    bool isDark,
    Color innerBoxBg,
    Color glassBorder,
    Color appText,
    Color appTextVariant, {
    bool isHeader = false,
    bool useBadges = true,
  }) {
    return TableRow(
      decoration: BoxDecoration(
        color: isHeader ? innerBoxBg : Colors.transparent,
        border: Border(
          top: isHeader ? BorderSide(color: glassBorder) : BorderSide.none,
          bottom: BorderSide(color: glassBorder),
        ),
      ),
      children: cells.asMap().entries.map((entry) {
        final i = entry.key;
        final cell = entry.value;
        final isLast = i == cells.length - 1;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: (i == 2 && !isHeader && useBadges)
              ? _buildStatusBadge(cell, primaryColor)
              : (i == 4 && !isHeader && useBadges && (cell.contains('Pts') || cell.contains('+') || cell.contains('Points')))
                  ? _buildTenderBadge(cell, primaryColor)
                  : Text(
                      cell,
                      textAlign: isLast ? TextAlign.right : TextAlign.left,
                      style: TextStyle(
                        color: isHeader ? appTextVariant : appText,
                        fontSize: isHeader ? 10 : 13,
                        fontWeight: isHeader
                            ? FontWeight.w900
                            : (isLast ? FontWeight.bold : FontWeight.w600),
                        fontFamily: i == 0 ? 'monospace' : null,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
        );
      }).toList(),
    );
  }

  Widget _buildTenderBadge(String tender, Color primaryColor) {
    final hasPoints = tender.contains('Pts') || tender.contains('Points');
    final badgeColor = hasPoints ? const Color(0xFFF59E0B) : primaryColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: badgeColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: badgeColor.withValues(alpha: 0.30),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            hasPoints ? Icons.stars_rounded : Icons.payments_rounded,
            size: 13,
            color: badgeColor,
          ),
          const SizedBox(width: 4),
          Text(
            tender,
            style: TextStyle(
              color: badgeColor,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBadge(String status, Color primaryColor) {
    final color = status.toLowerCase().contains('delivered')
        ? Colors.green
        : (status.toLowerCase().contains('prep')
            ? Colors.orange
            : primaryColor);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        status.toUpperCase(),
        style: TextStyle(
          color: color,
          fontSize: 9,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ATTENDANCE ANALYTICS SECTION
  // ══════════════════════════════════════════════════════════════════════════

  Widget _buildAttendanceAnalytics(
    Color primaryColor,
    List<String> branchIds,
    bool isDark,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
    Color chartLabelColor,
    Color chartGridColor,
  ) {
    final rangeStart = TimeUtils.startOfRestaurantDay(_dateRange.start);
    final rangeEnd = TimeUtils.startOfRestaurantDay(_dateRange.end);
    final startStr =
        '${rangeStart.year}-${rangeStart.month.toString().padLeft(2, '0')}-${rangeStart.day.toString().padLeft(2, '0')}';
    final endStr =
        '${rangeEnd.year}-${rangeEnd.month.toString().padLeft(2, '0')}-${rangeEnd.day.toString().padLeft(2, '0')}';

    final normalizedBranches = List<String>.from(branchIds)..sort();
    final queryKey = '$startStr|$endStr|${normalizedBranches.join(",")}';
    if (_attendanceFuture == null || _attendanceQueryKey != queryKey) {
      _attendanceQueryKey = queryKey;
      final baseQuery = FirebaseFirestore.instance
          .collection('attendance')
          .where('date', isGreaterThanOrEqualTo: startStr)
          .where('date', isLessThanOrEqualTo: endStr);
      _attendanceFuture = BranchQuerySnapshotHelper.getByBranches(
        baseQuery: baseQuery,
        branchIds: branchIds,
        isSuperAdmin: _isSuperAdmin,
        operation: 'AnalyticsScreenLarge.attendance',
      );
    }

    return FutureBuilder<List<QueryDocumentSnapshot>>(
      future: _attendanceFuture,
      builder: (context, snap) {
        // Section header always visible
        final header = _attendanceHeader(primaryColor, appText, appTextVariant);

        if (snap.hasError) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header,
              const SizedBox(height: 24),
              LargeScreenErrorState(
                title: 'Unable to load attendance analytics',
                message:
                    'Attendance data could not be loaded for this date range. Refresh and try again.',
                source: 'AnalyticsScreenLarge.attendance',
                error: snap.error,
                onRetry: () {
                  setState(() {
                    _attendanceFuture = null;
                    _attendanceQueryKey = null;
                  });
                },
              ),
            ],
          );
        }

        if (!snap.hasData) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header,
              const SizedBox(height: 24),
              const QoreKpiGridSkeleton(count: 4, cardHeight: 96),
              const SizedBox(height: 20),
              const QoreTableSkeleton(rows: 5, columns: 5),
            ],
          );
        }

        final allDocs = snap.data ?? const [];

        // Filter by branch client-side safely.
        final records = allDocs
            .where((d) {
              final data = (d.data() as Map<String, dynamic>?) ?? {};
              if (branchIds.isEmpty) return true;
              final docBranches = _branchIdsFromData(data);
              if (docBranches.isEmpty) {
                return true; // include unassigned records
              }
              return branchIds.any((id) => docBranches.contains(id));
            })
            .map((d) => (d.data() as Map<String, dynamic>?) ?? {})
            .toList();

        if (records.isEmpty) {
          final compactAttendance =
              ResponsiveHelper.isCompactWithinLarge(context);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header,
              SizedBox(height: compactAttendance ? 16 : 24),
              Container(
                padding: EdgeInsets.all(compactAttendance ? 24 : 40),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: glassBorder),
                  boxShadow: premiumShadow,
                ),
                child: Center(
                  child: Column(
                    children: [
                      Icon(
                        Icons.fingerprint,
                        size: 56,
                        color: appTextVariant.withOpacity(0.15),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'No attendance records in the selected period.',
                        style: TextStyle(color: appTextVariant, fontSize: 14),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        }

        // ── Compute KPIs ────────────────────────────────────────────────────
        final int totalRecords = records.length;
        int presentCount = 0;
        int lateCount = 0;
        int absentCount = 0;
        double totalHours = 0.0;

        for (final r in records) {
          final status = HrSafety.normalizeStatus(r['status']);
          if ([
            'present',
            'early',
            'regularized',
            'overtime',
            'unscheduled_present',
            'approved_leave',
          ].contains(status)) {
            presentCount++;
          } else if (['late', 'very_late', 'partial_shift'].contains(status)) {
            lateCount++;
          } else if (status == 'absent') {
            absentCount++;
          }

          final ci = HrSafety.date(r['clockIn']);
          final co = HrSafety.date(r['clockOut']);
          if (ci != null && co != null) {
            double h = co.difference(ci).inSeconds / 3600.0;
            if (h > 0 && h.isFinite && !h.isNaN) totalHours += h;
          }
        }

        final double attendanceRate = totalRecords > 0
            ? ((presentCount / totalRecords) * 100).clamp(0.0, 100.0)
            : 0.0;
        final double lateRate = totalRecords > 0
            ? ((lateCount / totalRecords) * 100).clamp(0.0, 100.0)
            : 0.0;
        final double avgHours =
            totalRecords > 0 ? (totalHours / totalRecords) : 0.0;

        // ── Range trend data ─────────────────────────────────────────────────
        final Map<String, Map<String, int>> dayData = {};
        final rawDays = rangeEnd.difference(rangeStart).inDays + 1;
        final totalDays = rawDays.clamp(1, 31);
        final effectiveStart = totalDays < rawDays
            ? rangeEnd.subtract(Duration(days: totalDays - 1))
            : rangeStart;

        for (int i = 0; i < totalDays; i++) {
          final d = effectiveStart.add(Duration(days: i));
          final label = '${d.month}/${d.day}';
          dayData[label] = {'present': 0, 'late': 0, 'absent': 0};
        }

        for (final r in records) {
          final dateStr = HrSafety.text(r['date']);
          if (dateStr.isEmpty) continue;
          final parts = dateStr.split('-');
          if (parts.length < 3) continue;
          final m = int.tryParse(parts[1]) ?? 0;
          final day = int.tryParse(parts[2]) ?? 0;
          final label = '$m/$day';
          if (!dayData.containsKey(label)) continue;
          final status = HrSafety.normalizeStatus(r['status']);
          if ([
            'present',
            'early',
            'regularized',
            'overtime',
            'unscheduled_present',
          ].contains(status)) {
            dayData[label]!['present'] = (dayData[label]!['present'] ?? 0) + 1;
          } else if (['late', 'very_late', 'partial_shift'].contains(status)) {
            dayData[label]!['late'] = (dayData[label]!['late'] ?? 0) + 1;
          } else if (status == 'absent') {
            dayData[label]!['absent'] = (dayData[label]!['absent'] ?? 0) + 1;
          }
        }

        final trendList = dayData.entries.map((e) {
          return {
            'label': e.key,
            'present': (e.value['present'] ?? 0).toDouble(),
            'late': (e.value['late'] ?? 0).toDouble(),
            'absent': (e.value['absent'] ?? 0).toDouble(),
          };
        }).toList();

        // ── Status breakdown for donut ────────────────────────────────────
        final Map<String, int> statusMap = {};
        for (final r in records) {
          final s = HrSafety.normalizeStatus(r['status'], fallback: 'unknown');
          statusMap[s] = (statusMap[s] ?? 0) + 1;
        }
        final statusColors = {
          'present': const Color(0xFF22C55E),
          'early': const Color(0xFF3B82F6),
          'late': const Color(0xFFF59E0B),
          'very_late': const Color(0xFFEF4444),
          'absent': const Color(0xFF6B7280),
          'early_leave': const Color(0xFFF97316),
          'overtime': const Color(0xFF8B5CF6),
          'partial_shift': const Color(0xFFEC4899),
          'unscheduled_present': const Color(0xFFFCD34D),
          'regularized': const Color(0xFF14B8A6),
          'rejected': const Color(0xFF9CA3AF),
          'approved_leave': const Color(0xFF22C55E),
          'unpaid_leave': const Color(0xFFEF4444),
        };
        final statusLabels = {
          'present': 'Present',
          'early': 'Early',
          'late': 'Late',
          'very_late': 'Very Late',
          'absent': 'Absent',
          'early_leave': 'Early Leave',
          'overtime': 'Overtime',
          'partial_shift': 'Partial',
          'unscheduled_present': 'Unscheduled',
          'regularized': 'Regularized',
          'rejected': 'Rejected',
          'approved_leave': 'Paid Leave',
          'unpaid_leave': 'Unpaid Leave',
        };

        // ── Top late-comers leaderboard ───────────────────────────────────
        final Map<String, int> lateMinMap = {};
        final Map<String, String> nameMap = {};
        for (final r in records) {
          final status = HrSafety.normalizeStatus(r['status']);
          if (!['late', 'very_late', 'partial_shift'].contains(status)) {
            continue;
          }
          final id = HrSafety.text(
            r['staffId'],
            fallback: HrSafety.text(
              r['staffEmail'],
              fallback: r['id']?.toString() ?? '',
            ),
          ).trim();
          if (id.isEmpty) continue;
          final name = HrSafety.text(r['staffName'], fallback: id).trim();
          nameMap[id] = name.isNotEmpty ? name : id;
          final mins = HrSafety.integer(r['lateMinutes']);
          if (mins > 0) {
            lateMinMap[id] = (lateMinMap[id] ?? 0) + mins;
          }
        }
        final topLate = lateMinMap.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        final top5Late = topLate.take(5).toList();

        // ── Build UI ─────────────────────────────────────────────────────────
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            header,
            const SizedBox(height: 24),

            // KPI row
            _responsiveWrap(
              [
                _attKpi(
                  'Attendance Rate',
                  '${attendanceRate.toStringAsFixed(1)}%',
                  Icons.how_to_reg,
                  attendanceRate >= 90
                      ? const Color(0xFF22C55E)
                      : attendanceRate >= 70
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFFEF4444),
                  (attendanceRate / 100).clamp(0.0, 1.0),
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  appTextVariant,
                ),
                _attKpi(
                  'Late Rate',
                  '${lateRate.toStringAsFixed(1)}%',
                  Icons.timer_off_rounded,
                  const Color(0xFFF59E0B),
                  (lateRate / 100).clamp(0.0, 1.0),
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  appTextVariant,
                ),
                _attKpi(
                  'Absent (Period)',
                  '$absentCount',
                  Icons.person_off_rounded,
                  const Color(0xFFEF4444),
                  totalRecords > 0
                      ? (absentCount / totalRecords).clamp(0.0, 1.0)
                      : 0.0,
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  appTextVariant,
                ),
                _attKpi(
                  'Avg Hours/Shift',
                  '${avgHours.toStringAsFixed(1)}h',
                  Icons.access_time_rounded,
                  primaryColor,
                  (avgHours / 10).clamp(0.0, 1.0),
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  appTextVariant,
                ),
              ],
              minItemWidth: 210,
              spacing: 16,
              runSpacing: 16,
            ),

            const SizedBox(height: 24),

            // Charts row
            _responsiveSplit(
              breakpoint: 1000,
              leftFlex: 3,
              rightFlex: 2,
              left: SizedBox(
                height: ResponsiveHelper.viewportSizeOf(context).height < 820
                    ? 320
                    : 380,
                child: _buildAttTrendChart(
                  trendList,
                  primaryColor,
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  appText,
                  appTextVariant,
                  chartLabelColor,
                  chartGridColor,
                ),
              ),
              right: SizedBox(
                height: ResponsiveHelper.viewportSizeOf(context).height < 820
                    ? 320
                    : 380,
                child: _buildStatusDonut(
                  statusMap,
                  statusColors,
                  statusLabels,
                  primaryColor,
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  appText,
                  appTextVariant,
                ),
              ),
            ),

            const SizedBox(height: 24),

            // Top late-comers & early-leave summary
            _responsiveSplit(
              breakpoint: 1000,
              left: _buildTopLateLeaderboard(
                top5Late,
                nameMap,
                primaryColor,
                cardBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
              right: _buildAttendanceSummaryTable(
                records,
                statusColors,
                statusLabels,
                primaryColor,
                cardBg,
                innerBoxBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _attendanceHeader(
    Color primaryColor,
    Color appText,
    Color appTextVariant,
  ) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: primaryColor.withOpacity(0.1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(Icons.fingerprint, color: primaryColor, size: 22),
        ),
        const SizedBox(width: 14),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'ATTENDANCE ANALYTICS',
              style: TextStyle(
                color: appText,
                fontSize: 20,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.5,
              ),
            ),
            Text(
              'Selected Period · Shift-based tracking',
              style: TextStyle(
                color: appTextVariant.withOpacity(0.6),
                fontSize: 13,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _attKpi(
    String label,
    String value,
    IconData icon,
    Color color,
    double progress,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appTextVariant,
  ) {
    final double safeProgress =
        progress.isFinite && !progress.isNaN ? progress.clamp(0.0, 1.0) : 0.0;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: color, size: 20),
              ),
              Text(
                value,
                style: TextStyle(
                  color: color,
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -1,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            label.toUpperCase(),
            style: TextStyle(
              color: appTextVariant.withOpacity(0.7),
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: safeProgress,
              backgroundColor: glassBorder.withOpacity(0.5),
              valueColor: AlwaysStoppedAnimation<Color>(color),
              minHeight: 4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAttTrendChart(
    List<Map<String, dynamic>> trendList,
    Color primaryColor,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
    Color chartLabelColor,
    Color chartGridColor,
  ) {
    final compactChartCard = ResponsiveHelper.isCompactWithinLarge(context);
    try {
      return Container(
        padding: EdgeInsets.all(compactChartCard ? 18 : 32),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Attendance Trend',
              style: TextStyle(
                color: appText,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Present · Late · Absent per day',
              style: TextStyle(
                color: appTextVariant.withOpacity(0.6),
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 24),
            if (trendList.isEmpty)
              Expanded(
                child: Center(
                  child: Text(
                    'No trend data available',
                    style: TextStyle(color: appTextVariant, fontSize: 13),
                  ),
                ),
              )
            else
              Expanded(
                child: IgnorePointer(
                  child: SfCartesianChart(
                    plotAreaBorderWidth: 0,
                    backgroundColor: Colors.transparent,
                    primaryXAxis: CategoryAxis(
                      axisLine: const AxisLine(width: 0),
                      majorGridLines: const MajorGridLines(width: 0),
                      labelStyle: TextStyle(
                        color: chartLabelColor.withOpacity(0.7),
                        fontSize: 11,
                      ),
                    ),
                    primaryYAxis: NumericAxis(
                      isVisible: true,
                      axisLine: const AxisLine(width: 0),
                      labelStyle: TextStyle(
                        color: chartLabelColor.withOpacity(0.6),
                        fontSize: 11,
                      ),
                      majorGridLines: MajorGridLines(
                        width: 1,
                        color: chartGridColor.withOpacity(0.5),
                        dashArray: const [4, 4],
                      ),
                      interval: 1,
                    ),
                    legend: Legend(
                      isVisible: true,
                      textStyle: TextStyle(color: appText, fontSize: 11),
                    ),
                    tooltipBehavior: TooltipBehavior(enable: false),
                    series: <CartesianSeries<Map<String, dynamic>, String>>[
                      StackedColumnSeries<Map<String, dynamic>, String>(
                        name: 'Present',
                        dataSource: trendList,
                        xValueMapper: (d, _) => d['label'] as String,
                        yValueMapper: (d, _) => d['present'] as double,
                        color: const Color(0xFF22C55E),
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(4),
                        ),
                      ),
                      StackedColumnSeries<Map<String, dynamic>, String>(
                        name: 'Late',
                        dataSource: trendList,
                        xValueMapper: (d, _) => d['label'] as String,
                        yValueMapper: (d, _) => d['late'] as double,
                        color: const Color(0xFFF59E0B),
                      ),
                      StackedColumnSeries<Map<String, dynamic>, String>(
                        name: 'Absent',
                        dataSource: trendList,
                        xValueMapper: (d, _) => d['label'] as String,
                        yValueMapper: (d, _) => d['absent'] as double,
                        color: const Color(0xFFEF4444),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    } catch (e, stack) {
      debugPrint('Error building attendance trend chart: $e\n$stack');
      return Container(
        padding: EdgeInsets.all(compactChartCard ? 18 : 32),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow,
        ),
        child: Center(
          child: Text(
            'Unable to render trend chart',
            style: TextStyle(color: appTextVariant, fontSize: 13),
          ),
        ),
      );
    }
  }

  Widget _buildStatusDonut(
    Map<String, int> statusMap,
    Map<String, Color> statusColors,
    Map<String, String> statusLabels,
    Color primaryColor,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    final compactChartCard = ResponsiveHelper.isCompactWithinLarge(context);
    try {
      final donutData = statusMap.entries
          .where((e) => e.value > 0)
          .map(
            (e) => {
              'label': statusLabels[e.key] ?? e.key,
              'value': e.value.toDouble(),
              'color': statusColors[e.key] ?? Colors.grey,
            },
          )
          .toList();

      return Container(
        padding: EdgeInsets.all(compactChartCard ? 18 : 32),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Status Breakdown',
              style: TextStyle(
                color: appText,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Distribution across selected period',
              style: TextStyle(
                color: appTextVariant.withOpacity(0.6),
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 16),
            if (donutData.isEmpty)
              Expanded(
                child: Center(
                  child: Text(
                    'No status distribution data',
                    style: TextStyle(color: appTextVariant, fontSize: 13),
                  ),
                ),
              )
            else
              Expanded(
                child: IgnorePointer(
                  child: SfCircularChart(
                    backgroundColor: Colors.transparent,
                    legend: Legend(
                      isVisible: true,
                      textStyle: TextStyle(color: appText, fontSize: 11),
                      overflowMode: LegendItemOverflowMode.wrap,
                    ),
                    tooltipBehavior: TooltipBehavior(enable: false),
                    series: <CircularSeries>[
                      DoughnutSeries<Map<String, dynamic>, String>(
                        dataSource: donutData,
                        xValueMapper: (d, _) => d['label'] as String,
                        yValueMapper: (d, _) => d['value'] as double,
                        pointColorMapper: (d, _) => d['color'] as Color,
                        innerRadius: '60%',
                        dataLabelSettings:
                            const DataLabelSettings(isVisible: false),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    } catch (e, stack) {
      debugPrint('Error building status donut: $e\n$stack');
      return Container(
        padding: EdgeInsets.all(compactChartCard ? 18 : 32),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow,
        ),
        child: Center(
          child: Text(
            'Unable to render status breakdown',
            style: TextStyle(color: appTextVariant, fontSize: 13),
          ),
        ),
      );
    }
  }

  Widget _buildTopLateLeaderboard(
    List<MapEntry<String, int>> top5,
    Map<String, String> nameMap,
    Color primaryColor,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    final compactChartCard = ResponsiveHelper.isCompactWithinLarge(context);
    try {
      return Container(
        padding: EdgeInsets.all(compactChartCard ? 18 : 32),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.timer_off_rounded,
                  color: Color(0xFFF59E0B),
                  size: 22,
                ),
                const SizedBox(width: 12),
                Text(
                  'Top Late Arrivals',
                  style: TextStyle(
                    color: appText,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Ranked by total late minutes',
              style: TextStyle(
                color: appTextVariant.withOpacity(0.6),
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 24),
            if (top5.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Center(
                  child: Column(
                    children: [
                      const Icon(
                        Icons.check_circle_rounded,
                        color: Color(0xFF22C55E),
                        size: 48,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'No late arrivals in this period! 🎉',
                        style: TextStyle(color: appTextVariant, fontSize: 14),
                      ),
                    ],
                  ),
                ),
              )
            else
              ...top5.asMap().entries.map((entry) {
                final rank = entry.key + 1;
                final id = entry.value.key;
                final mins = entry.value.value;
                final name = (nameMap[id] ?? id).toString();
                final double maxMins = top5.isNotEmpty && top5.first.value > 0
                    ? top5.first.value.toDouble()
                    : 1.0;
                final double ratio = maxMins > 0 ? (mins / maxMins) : 0.0;
                final double safeProgress = ratio.isFinite && !ratio.isNaN
                    ? ratio.clamp(0.0, 1.0)
                    : 0.0;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 28,
                        child: Text(
                          '#$rank',
                          style: TextStyle(
                            color: rank == 1
                                ? const Color(0xFFEF4444)
                                : appTextVariant,
                            fontWeight: FontWeight.w900,
                            fontSize: 14,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              style: TextStyle(
                                color: appText,
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: safeProgress,
                                backgroundColor: const Color(
                                  0xFFF59E0B,
                                ).withOpacity(0.1),
                                valueColor: const AlwaysStoppedAnimation<Color>(
                                  Color(0xFFF59E0B),
                                ),
                                minHeight: 6,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Text(
                        '${mins}m',
                        style: const TextStyle(
                          color: Color(0xFFF59E0B),
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                        ),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      );
    } catch (e, stack) {
      debugPrint('Error building top late leaderboard: $e\n$stack');
      return Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow,
        ),
        child: Center(
          child: Text(
            'Unable to display late arrivals',
            style: TextStyle(color: appTextVariant, fontSize: 13),
          ),
        ),
      );
    }
  }

  Widget _buildAttendanceSummaryTable(
    List<Map<String, dynamic>> records,
    Map<String, Color> statusColors,
    Map<String, String> statusLabels,
    Color primaryColor,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color appText,
    Color appTextVariant,
  ) {
    try {
      final Map<String, Map<String, dynamic>> staffSummary = {};
      for (final r in records) {
        final id = HrSafety.text(
          r['staffId'],
          fallback: HrSafety.text(
            r['staffEmail'],
            fallback: r['id']?.toString() ?? '',
          ),
        ).trim();
        if (id.isEmpty) continue;
        final staffName = HrSafety.text(r['staffName'], fallback: id).trim();
        staffSummary.putIfAbsent(
          id,
          () => {
            'name': staffName.isNotEmpty ? staffName : id,
            'present': 0,
            'late': 0,
            'absent': 0,
            'hours': 0.0,
            'shifts': 0,
          },
        );
        final status = HrSafety.normalizeStatus(r['status']);
        final s = staffSummary[id]!;
        s['shifts'] = ((s['shifts'] as num?)?.toInt() ?? 0) + 1;
        final ci = HrSafety.date(r['clockIn']);
        final co = HrSafety.date(r['clockOut']);
        double calcHours = 0.0;
        if (ci != null && co != null) {
          calcHours = co.difference(ci).inSeconds / 3600.0;
          if (calcHours < 0 || calcHours.isNaN || !calcHours.isFinite) {
            calcHours = 0.0;
          }
        }
        s['hours'] = ((s['hours'] as num?)?.toDouble() ?? 0.0) + calcHours;
        if ([
          'present',
          'early',
          'regularized',
          'overtime',
          'unscheduled_present',
          'approved_leave',
        ].contains(status)) {
          s['present'] = ((s['present'] as num?)?.toInt() ?? 0) + 1;
        } else if (['late', 'very_late', 'partial_shift'].contains(status)) {
          s['late'] = ((s['late'] as num?)?.toInt() ?? 0) + 1;
        } else if (status == 'absent') {
          s['absent'] = ((s['absent'] as num?)?.toInt() ?? 0) + 1;
        }
      }

      final staffList = staffSummary.values.toList()
        ..sort((a, b) {
          final bPres = (b['present'] as num?)?.toInt() ?? 0;
          final aPres = (a['present'] as num?)?.toInt() ?? 0;
          return bPres.compareTo(aPres);
        });

      return Container(
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.all(
                ResponsiveHelper.isCompactWithinLarge(context) ? 18 : 32,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.people_rounded, color: primaryColor, size: 22),
                      const SizedBox(width: 12),
                      Text(
                        'Per-Staff Summary',
                        style: TextStyle(
                          color: appText,
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Shifts · Present · Late · Absent · Avg Hours',
                    style: TextStyle(
                      color: appTextVariant.withOpacity(0.6),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              decoration: BoxDecoration(
                color: innerBoxBg,
                border: Border(
                  bottom: BorderSide(color: glassBorder),
                  top: BorderSide(color: glassBorder),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: Text(
                      'EMPLOYEE',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1,
                        color: appTextVariant.withOpacity(0.6),
                      ),
                    ),
                  ),
                  Expanded(child: _th('SHIFTS', appTextVariant)),
                  Expanded(child: _th('PRES', appTextVariant)),
                  Expanded(child: _th('LATE', appTextVariant)),
                  Expanded(child: _th('ABS', appTextVariant)),
                  Expanded(child: _th('AVG H', appTextVariant)),
                ],
              ),
            ),
            Column(
              children: staffList.isEmpty
                  ? [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Center(
                          child: Text(
                            'No staff attendance records in this period',
                            style:
                                TextStyle(color: appTextVariant, fontSize: 13),
                          ),
                        ),
                      ),
                    ]
                  : staffList.take(8).map((s) {
                      final int shifts = (s['shifts'] as num?)?.toInt() ?? 0;
                      final int present = (s['present'] as num?)?.toInt() ?? 0;
                      final int late = (s['late'] as num?)?.toInt() ?? 0;
                      final int absent = (s['absent'] as num?)?.toInt() ?? 0;
                      final double hours =
                          (s['hours'] as num?)?.toDouble() ?? 0.0;
                      final double avgH = shifts > 0 ? (hours / shifts) : 0.0;
                      final String staffName =
                          (s['name'] ?? 'Unknown').toString();
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 16,
                        ),
                        decoration: BoxDecoration(
                          border:
                              Border(bottom: BorderSide(color: glassBorder)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: Text(
                                staffName,
                                style: TextStyle(
                                  color: appText,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '$shifts',
                                style: TextStyle(
                                  color: appTextVariant,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '$present',
                                style: const TextStyle(
                                  color: Color(0xFF22C55E),
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '$late',
                                style: TextStyle(
                                  color: late > 0
                                      ? const Color(0xFFF59E0B)
                                      : appTextVariant,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '$absent',
                                style: TextStyle(
                                  color: absent > 0
                                      ? const Color(0xFFEF4444)
                                      : appTextVariant,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '${avgH.toStringAsFixed(1)}h',
                                style: TextStyle(color: appText, fontSize: 13),
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
            ),
          ],
        ),
      );
    } catch (e, stack) {
      debugPrint('Error building attendance summary table: $e\n$stack');
      return Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow,
        ),
        child: Center(
          child: Text(
            'Unable to display staff summary',
            style: TextStyle(color: appTextVariant, fontSize: 13),
          ),
        ),
      );
    }
  }

  double _safeDouble(dynamic value) {
    if (value is num) {
      final d = value.toDouble();
      return d.isFinite ? d : 0.0;
    }
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      return (parsed != null && parsed.isFinite) ? parsed : 0.0;
    }
    return 0.0;
  }

  DateTime? _safeTimestamp(dynamic value) {
    if (value is Timestamp) {
      return TimeUtils.getRestaurantTime(value.toDate());
    }
    if (value is DateTime) {
      return TimeUtils.getRestaurantTime(value);
    }
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      return parsed == null ? null : TimeUtils.getRestaurantTime(parsed);
    }
    return null;
  }

  DateTime? _orderTimestamp(Map<String, dynamic> data) {
    for (final key in const [
      'timestamp',
      'createdAt',
      'createdAtMs',
      'orderDate',
      'date',
      'time',
    ]) {
      final val = data[key];
      if (val != null) {
        final parsed = _safeTimestamp(val);
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  Map<String, dynamic> _docData(QueryDocumentSnapshot doc) {
    final data = doc.data();
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((id) => id.toString().trim())
          .where((id) => id.isNotEmpty)
          .toList();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }

  List<String> _branchIdsFromData(Map<String, dynamic> data) {
    final ids = <String>{};
    for (final key in const ['branchIds', 'branchId', 'BranchId', 'branch_id', 'branch']) {
      ids.addAll(_stringList(data[key]));
    }
    return ids.toList();
  }

  bool _matchesBranchScope(
    Map<String, dynamic> data,
    List<String> effectiveBranchIds,
    bool isSuperAdmin,
  ) {
    if (isSuperAdmin && effectiveBranchIds.isEmpty) return true;
    if (effectiveBranchIds.isEmpty) return false;

    final docBranchIds = _branchIdsFromData(data);
    if (docBranchIds.isEmpty) return false;

    return effectiveBranchIds.any(docBranchIds.contains);
  }

  bool _isBillableOrderData(Map<String, dynamic> data) {
    return AppConstants.isRevenueOrder(data);
  }

  _OrderReportMetrics _calculateOrderMetrics(
    List<QueryDocumentSnapshot> orders,
    List<AggregatorConfig> aggregatorConfigs,
  ) {
    var billableOrders = 0;
    var cancelledOrders = 0;
    var openOrders = 0;
    var dineInOrders = 0;
    var dineInGuests = 0;
    var dineInRevenue = 0.0;
    var deliveryOrders = 0;
    var takeawayOrders = 0;
    var qrOrders = 0;
    var aggregatorOrders = 0;
    var cashOrderCount = 0;
    var cardOrderCount = 0;
    var onlineOrderCount = 0;
    var pointsOrderCount = 0;
    var otherOrderCount = 0;
    var unpaidOrderCount = 0;

    var grossRevenue = 0.0;
    var openOrderValue = 0.0;
    var discountTotal = 0.0;
    var feesTotal = 0.0;
    var deliveryFeeTotal = 0.0;
    var aggregatorDeductions = 0.0;
    var ownRiderCost = 0.0;
    var aggregatorGrossSales = 0.0;
    var cashRevenue = 0.0;
    var cardRevenue = 0.0;
    var onlineRevenue = 0.0;
    var pointsRevenue = 0.0;
    var otherRevenue = 0.0;
    var unpaidRevenue = 0.0;

    final customerOrderCounts = <String, int>{};

    for (final doc in orders) {
      final data = _docData(doc);
      final orderTotal = _orderTotal(data);
      final isBillable = _isBillableOrderData(data);
      final isProblem = _isProblemOrderData(data);
      final isOpen = _isOpenOrderData(data);
      final type = AppConstants.normalizeOrderType(
        (data['Order_type'] ??
                data['orderType'] ??
                data['type'] ??
                data['fulfillmentType'])
            ?.toString(),
      ).toLowerCase();

      if (isBillable) {
        billableOrders++;
        grossRevenue += orderTotal;
        final resolvedOrderDisc = DiscountEngine.resolveOrderDiscount(data);
        final resolvedItemDisc = data['items'] is Iterable
            ? DiscountEngine.resolveItemDiscountTotal(
                data['items'] as Iterable)
            : 0.0;
        discountTotal += resolvedOrderDisc > 0 || resolvedItemDisc > 0
            ? (resolvedOrderDisc + resolvedItemDisc)
            : _firstMoney(data, const [
                'discountAmount',
                'discount',
                'totalDiscount',
                'couponDiscount',
                'promoDiscount',
              ]);
        feesTotal += _firstMoney(data, const [
          'serviceChargeAmount',
          'serviceCharge',
        ]);
        feesTotal += _firstMoney(data, const [
          'packagingFee',
          'packingCharge',
          'platformFee',
        ]);
        deliveryFeeTotal += _firstMoney(data, const [
          'deliveryFee',
          'deliveryCharge',
          'deliveryCharges',
          'shippingFee',
        ]);

        if (type == AppConstants.orderTypeDineIn) {
          final count = _parseGuestCount(data);
          final gCount = count > 0 ? count : 1;
          dineInGuests += gCount;
          dineInRevenue += orderTotal;
          dineInOrders++;
        } else if (type == AppConstants.orderTypeDelivery) {
          deliveryOrders++;
        } else if (type == AppConstants.orderTypeTakeaway ||
            type == AppConstants.orderTypePickup) {
          takeawayOrders++;
        }

        final source = [
          data['orderSource'],
          data['Order_source'],
          data['source'],
          data['platform'],
        ].map((v) => v?.toString().toLowerCase() ?? '').join(' ');
        
        if (source.contains('qr')) {
          qrOrders++;
        }

        final rawPayments = data['payments'];
        double capturedTenderSum = 0.0;
        if (rawPayments is List && rawPayments.isNotEmpty) {
          var hasCash = false;
          var hasCard = false;
          var hasOnline = false;
          var hasPoints = false;
          var hasOther = false;
          final rawSlices = <MapEntry<String, double>>[];
          const inactiveStates = {
            'failed',
            'cancelled',
            'canceled',
            'void',
            'voided',
            'refunded',
            'reversed',
            'pending',
            'unpaid',
          };

          for (final rawP in rawPayments) {
            if (rawP is! Map) continue;
            final p = Map<String, dynamic>.from(rawP);
            final parentStatus =
                (p['status'] ?? '').toString().trim().toLowerCase();
            if (inactiveStates.contains(parentStatus)) continue;
            final nestedSplits = p['splits'];
            final nestedPayments = p['payments'];
            final List<dynamic> parts =
                (nestedSplits is List && nestedSplits.isNotEmpty)
                    ? nestedSplits
                    : ((nestedPayments is List && nestedPayments.isNotEmpty)
                        ? nestedPayments
                        : [p]);

            for (final part in parts) {
              if (part is! Map) continue;
              final pMap = Map<String, dynamic>.from(part);
              final partStatus =
                  (pMap['status'] ?? '').toString().trim().toLowerCase();
              if (inactiveStates.contains(partStatus)) continue;
              final m = (pMap['method'] ?? pMap['paymentMethod'] ?? 'other')
                  .toString()
                  .toLowerCase()
                  .trim();
              final applied = (pMap['appliedAmount'] as num?)?.toDouble();
              final amt = (pMap['amount'] as num?)?.toDouble() ?? 0.0;
              final chg = (pMap['change'] as num?)?.toDouble() ?? 0.0;
              final netAmt = applied != null && applied.isFinite
                  ? applied
                  : ((amt.isFinite ? amt : 0.0) - (chg.isFinite ? chg : 0.0));
              final sliceAmt = netAmt > 0 ? netAmt : 0.0;
              if (sliceAmt <= 0) continue;
              rawSlices.add(MapEntry(m, sliceAmt));
            }
          }

          if (rawSlices.isNotEmpty) {
            final rawSum = rawSlices.fold<double>(0.0, (a, e) => a + e.value);
            // Scale captured slices proportionally when an order is partially
            // refunded so tender mix never exceeds refund-adjusted orderTotal.
            final scale =
                (rawSum > orderTotal + 0.01 && rawSum > 0) ? orderTotal / rawSum : 1.0;
            for (final entry in rawSlices) {
              final m = entry.key;
              final sliceAmt = entry.value * scale;
              capturedTenderSum += sliceAmt;
              if (ProfitLossService.isPointsOrLoyaltyMethod(m)) {
                pointsRevenue += sliceAmt;
                hasPoints = true;
              } else if (m.contains('wallet')) {
                onlineRevenue += sliceAmt;
                hasOnline = true;
              } else if (m.contains('cash') || m == 'cod') {
                cashRevenue += sliceAmt;
                hasCash = true;
              } else if (m.contains('card') ||
                  m.contains('visa') ||
                  m.contains('master') ||
                  m.contains('debit') ||
                  m.contains('credit')) {
                cardRevenue += sliceAmt;
                hasCard = true;
              } else if (m.contains('online') ||
                  m.contains('upi') ||
                  m.contains('bank') ||
                  m.contains('tap') ||
                  m.contains('stripe')) {
                onlineRevenue += sliceAmt;
                hasOnline = true;
              } else {
                otherRevenue += sliceAmt;
                hasOther = true;
              }
            }
          }

          if (hasCash) cashOrderCount++;
          if (hasCard) cardOrderCount++;
          if (hasOnline) onlineOrderCount++;
          if (hasPoints) pointsOrderCount++;
          if (hasOther) otherOrderCount++;

          if (rawSlices.isEmpty && _isPaidOrderData(data)) {
            final paymentMethod = _paymentMethodKey(data);
            capturedTenderSum = orderTotal;
            if (ProfitLossService.isPointsOrLoyaltyMethod(paymentMethod)) {
              pointsOrderCount++;
              pointsRevenue += orderTotal;
            } else if (paymentMethod.contains('wallet')) {
              onlineOrderCount++;
              onlineRevenue += orderTotal;
            } else if (paymentMethod.contains('cash') || paymentMethod == 'cod') {
              cashOrderCount++;
              cashRevenue += orderTotal;
            } else if (paymentMethod.contains('card') ||
                paymentMethod.contains('visa') ||
                paymentMethod.contains('master') ||
                paymentMethod.contains('debit') ||
                paymentMethod.contains('credit')) {
              cardOrderCount++;
              cardRevenue += orderTotal;
            } else if (paymentMethod.contains('online') ||
                paymentMethod.contains('upi') ||
                paymentMethod.contains('bank') ||
                paymentMethod.contains('tap') ||
                paymentMethod.contains('stripe')) {
              onlineOrderCount++;
              onlineRevenue += orderTotal;
            } else {
              otherOrderCount++;
              otherRevenue += orderTotal;
            }
          }
        } else if (_isPaidOrderData(data)) {
          final paymentMethod = _paymentMethodKey(data);
          capturedTenderSum = orderTotal;
          if (ProfitLossService.isPointsOrLoyaltyMethod(paymentMethod)) {
            pointsOrderCount++;
            pointsRevenue += orderTotal;
          } else if (paymentMethod.contains('wallet')) {
            onlineOrderCount++;
            onlineRevenue += orderTotal;
          } else if (paymentMethod.contains('cash') || paymentMethod == 'cod') {
            cashOrderCount++;
            cashRevenue += orderTotal;
          } else if (paymentMethod.contains('card') ||
              paymentMethod.contains('visa') ||
              paymentMethod.contains('master') ||
              paymentMethod.contains('debit') ||
              paymentMethod.contains('credit')) {
            cardOrderCount++;
            cardRevenue += orderTotal;
          } else if (paymentMethod.contains('online') ||
              paymentMethod.contains('upi') ||
              paymentMethod.contains('bank') ||
              paymentMethod.contains('tap') ||
              paymentMethod.contains('stripe')) {
            onlineOrderCount++;
            onlineRevenue += orderTotal;
          } else {
            otherOrderCount++;
            otherRevenue += orderTotal;
          }
        }

        final remainingUnpaid = (orderTotal - capturedTenderSum).clamp(0.0, double.infinity);
        if (!_isPaidOrderData(data) && remainingUnpaid > 0.01) {
          unpaidOrderCount++;
          unpaidRevenue += remainingUnpaid;
        }

        final charge = AggregatorService.calculateOrderCharge(
          data,
          configs: aggregatorConfigs,
        );
        if (charge.isAggregator) {
          final refundAmt = _firstMoney(data, const [
            'refundAmount',
            'refundedAmount',
          ]);
          final rawGross = charge.grossOrderAmount;
          final aggScale = (refundAmt > 0 && rawGross > 0)
              ? ((rawGross - refundAmt).clamp(0.0, rawGross) / rawGross)
              : 1.0;
          aggregatorOrders++;
          aggregatorGrossSales += rawGross * aggScale;
          aggregatorDeductions += charge.totalAggregatorDeduction * aggScale;
          ownRiderCost += charge.ownRiderCost;
        }
        
        final customerKey = _customerKey(data);
        if (customerKey.isNotEmpty) {
          customerOrderCounts[customerKey] =
              (customerOrderCounts[customerKey] ?? 0) + 1;
        }
      } else if (isProblem) {
        cancelledOrders++;
      }

      if (isOpen) {
        openOrders++;
        openOrderValue += orderTotal;
      }
    }

    final repeatCustomers =
        customerOrderCounts.values.where((count) => count > 1).length;
    final totalOrders = orders.length;
    final netAfterAggregatorAndRider =
        grossRevenue - aggregatorDeductions - ownRiderCost;

    return _OrderReportMetrics(
      totalOrders: totalOrders,
      billableOrders: billableOrders,
      cancelledOrders: cancelledOrders,
      openOrders: openOrders,
      dineInOrders: dineInOrders,
      dineInGuests: dineInGuests,
      dineInRevenue: _roundMoney(dineInRevenue),
      deliveryOrders: deliveryOrders,
      takeawayOrders: takeawayOrders,
      qrOrders: qrOrders,
      aggregatorOrders: aggregatorOrders,
      uniqueCustomers: customerOrderCounts.length,
      repeatCustomers: repeatCustomers,
      cashOrderCount: cashOrderCount,
      cardOrderCount: cardOrderCount,
      onlineOrderCount: onlineOrderCount,
      pointsOrderCount: pointsOrderCount,
      otherOrderCount: otherOrderCount,
      unpaidOrderCount: unpaidOrderCount,
      grossRevenue: _roundMoney(grossRevenue),
      openOrderValue: _roundMoney(openOrderValue),
      discountTotal: _roundMoney(discountTotal),
      feesTotal: _roundMoney(feesTotal),
      deliveryFeeTotal: _roundMoney(deliveryFeeTotal),
      aggregatorDeductions: _roundMoney(aggregatorDeductions),
      ownRiderCost: _roundMoney(ownRiderCost),
      aggregatorGrossSales: _roundMoney(aggregatorGrossSales),
      netAfterAggregatorAndRider: _roundMoney(netAfterAggregatorAndRider),
      cashRevenue: _roundMoney(cashRevenue),
      cardRevenue: _roundMoney(cardRevenue),
      onlineRevenue: _roundMoney(onlineRevenue),
      pointsRevenue: _roundMoney(pointsRevenue),
      otherRevenue: _roundMoney(otherRevenue),
      unpaidRevenue: _roundMoney(unpaidRevenue),
    );
  }

  double _orderTotal(Map<String, dynamic> data) {
    final gross = _firstMoney(data, const [
      'totalAmount',
      'grandTotal',
      'finalTotal',
      'netTotal',
      'total',
      'amount',
    ]);
    final refunded = _firstMoney(data, const [
      'refundAmount',
      'refundedAmount',
    ]).clamp(0.0, gross);
    return (gross - refunded).clamp(0.0, double.infinity);
  }

  double _firstMoney(Map<String, dynamic> data, List<String> keys) {
    for (final key in keys) {
      final value = _safeDouble(data[key]);
      if (value > 0) return value;
    }
    return 0.0;
  }

  double _roundMoney(double value) => double.parse(value.toStringAsFixed(2));

  int _parseGuestCount(Map<String, dynamic> data) {
    final raw = data['guestCount'] ?? data['numberOfGuests'];
    if (raw == null) return 0;
    if (raw is num) return raw.toInt();
    if (raw is String) {
      return int.tryParse(raw) ?? 0;
    }
    return 0;
  }

  String _paymentMethodKey(Map<String, dynamic> data) {
    return [
      data['paymentMethod'],
      data['paymentMode'],
      data['payment_mode'],
      data['tenderType'],
      data['paidBy'],
    ].map((v) => v?.toString().toLowerCase().trim() ?? '').join(' ');
  }

  String _customerKey(Map<String, dynamic> data) {
    for (final key in const [
      'customerPhone',
      'phoneNumber',
      'userEmail',
      'customerEmail',
      'userId',
      'customerId',
    ]) {
      final value = data[key]?.toString().trim().toLowerCase() ?? '';
      if (value.isNotEmpty &&
          value != 'guest' &&
          value != 'walk-in' &&
          value != 'walk-in customer' &&
          !value.contains('walk-in') &&
          !value.contains('guest')) {
        return value;
      }
    }

    final name = (data['customerName'] ??
            data['customer_name'] ??
            data['name'] ??
            data['customer'] ??
            '')
        .toString()
        .trim();
    final nameLower = name.toLowerCase();
    if (name.isNotEmpty &&
        nameLower != 'guest' &&
        nameLower != 'walk-in' &&
        nameLower != 'walk-in customer' &&
        !nameLower.contains('walk-in') &&
        !nameLower.contains('guest')) {
      return 'name:$nameLower';
    }

    return '';
  }

  bool _isProblemOrderData(Map<String, dynamic> data) {
    final status = (data['status']?.toString() ?? '')
        .toLowerCase()
        .trim()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
    const problemStatuses = {
      'cancelled',
      'canceled',
      'failed',
      'refunded',
      'void',
      'voided',
      'rejected',
    };
    return problemStatuses.contains(status);
  }

  bool _isOpenOrderData(Map<String, dynamic> data) {
    final status = (data['status']?.toString() ?? '')
        .toLowerCase()
        .trim()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
    const openStatuses = {
      'pending',
      'accepted',
      'confirmed',
      'preparing',
      'ready',
      'prepared',
      'out_for_delivery',
    };
    return openStatuses.contains(status) && !_isPaidOrderData(data);
  }

  bool _isPaidOrderData(Map<String, dynamic> data) {
    final paymentStatus = (data['paymentStatus']?.toString() ?? '')
        .toLowerCase()
        .trim()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
        
    if (paymentStatus == 'unpaid' || paymentStatus == 'pending') {
      return false;
    }

    const paidStatuses = {
      'paid',
      'settled',
      'collected',
      'closed',
    };
    
    if (paidStatuses.contains(paymentStatus)) return true;

    final status = (data['status']?.toString() ?? '')
        .toLowerCase()
        .trim()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
    if (status == 'paid' || status == 'settled' || status == 'collected') {
      return true;
    }
    // Completed/delivered aggregator orders are platform-settled receivables
    // even when paymentStatus is omitted.
    if ((status == 'delivered' || status == 'completed') &&
        AggregatorService.isKnownAggregatorSource(
          AggregatorService.sourceFromOrder(data),
        )) {
      return true;
    }
    return false;
  }

  Widget _th(String text, Color appTextVariant) => Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w900,
          letterSpacing: 1,
          color: appTextVariant.withOpacity(0.6),
        ),
      );
}

/// Data point for imported CSV/Excel chart data.
class _ChartDataPoint {
  final String label;
  final double value;
  const _ChartDataPoint(this.label, this.value);
}

class _DetailMetricTile {
  final String label;
  final String value;
  final String note;
  final IconData icon;
  final Color color;

  const _DetailMetricTile({
    required this.label,
    required this.value,
    required this.note,
    required this.icon,
    required this.color,
  });
}

class _OrderReportMetrics {
  final int totalOrders;
  final int billableOrders;
  final int cancelledOrders;
  final int openOrders;
  final int dineInOrders;
  final int dineInGuests;
  final double dineInRevenue;
  final int deliveryOrders;
  final int takeawayOrders;
  final int qrOrders;
  final int aggregatorOrders;
  final int uniqueCustomers;
  final int repeatCustomers;
  final int cashOrderCount;
  final int cardOrderCount;
  final int onlineOrderCount;
  final int pointsOrderCount;
  final int otherOrderCount;
  final int unpaidOrderCount;
  final double grossRevenue;
  final double openOrderValue;
  final double discountTotal;
  final double feesTotal;
  final double deliveryFeeTotal;
  final double aggregatorDeductions;
  final double ownRiderCost;
  final double aggregatorGrossSales;
  final double netAfterAggregatorAndRider;
  final double cashRevenue;
  final double cardRevenue;
  final double onlineRevenue;
  final double pointsRevenue;
  final double otherRevenue;
  final double unpaidRevenue;

  const _OrderReportMetrics({
    required this.totalOrders,
    required this.billableOrders,
    required this.cancelledOrders,
    required this.openOrders,
    required this.dineInOrders,
    required this.dineInGuests,
    required this.dineInRevenue,
    required this.deliveryOrders,
    required this.takeawayOrders,
    required this.qrOrders,
    required this.aggregatorOrders,
    required this.uniqueCustomers,
    required this.repeatCustomers,
    required this.cashOrderCount,
    required this.cardOrderCount,
    required this.onlineOrderCount,
    required this.pointsOrderCount,
    required this.otherOrderCount,
    required this.unpaidOrderCount,
    required this.grossRevenue,
    required this.openOrderValue,
    required this.discountTotal,
    required this.feesTotal,
    required this.deliveryFeeTotal,
    required this.aggregatorDeductions,
    required this.ownRiderCost,
    required this.aggregatorGrossSales,
    required this.netAfterAggregatorAndRider,
    required this.cashRevenue,
    required this.cardRevenue,
    required this.onlineRevenue,
    required this.pointsRevenue,
    required this.otherRevenue,
    required this.unpaidRevenue,
  });

  double get realMoneyRevenue =>
      cashRevenue + cardRevenue + onlineRevenue + otherRevenue;

  double get pointsShare =>
      grossRevenue > 0 ? (pointsRevenue / grossRevenue) * 100 : 0.0;

  double get realMoneyShare =>
      grossRevenue > 0 ? (realMoneyRevenue / grossRevenue) * 100 : 0.0;

  double get avgOrderValue =>
      billableOrders > 0 ? grossRevenue / billableOrders : 0.0;

  double get completionRate =>
      totalOrders > 0 ? (billableOrders / totalOrders) * 100 : 0.0;

  double get problemRate =>
      totalOrders > 0 ? (cancelledOrders / totalOrders) * 100 : 0.0;

  double get repeatCustomerRate =>
      uniqueCustomers > 0 ? (repeatCustomers / uniqueCustomers) * 100 : 0.0;

  double get aggregatorShare =>
      totalOrders > 0 ? (aggregatorOrders / totalOrders) * 100 : 0.0;

  double get deliveryShare =>
      totalOrders > 0 ? (deliveryOrders / totalOrders) * 100 : 0.0;

  double get avgSpendPerGuest =>
      dineInGuests > 0 ? dineInRevenue / dineInGuests : 0.0;
}

String _getCardExplanation(String label) {
  final cleanLabel = label.trim().toLowerCase();
  if (cleanLabel.contains('revenue')) {
    return 'Total gross revenue generated from all billable orders. Billable orders include completed, delivered, paid, and collected orders, excluding cancelled or refunded orders.';
  } else if (cleanLabel.contains('avg order') ||
      cleanLabel.contains('average order value') ||
      cleanLabel == 'aov') {
    return 'Average monetary value spent per billable order. Calculated as Total Revenue divided by the number of Billable Orders.';
  } else if (cleanLabel.contains('completion')) {
    return 'Percentage of orders successfully completed out of all placed orders. Open orders (pending, prepared, etc.) are still in progress.';
  } else if (cleanLabel.contains('repeat')) {
    return 'Percentage of unique customers who placed more than one order during the selected period. Tracks customer loyalty and retention.';
  } else if (cleanLabel.contains('problem rate')) {
    return 'Percentage of total orders that were either cancelled, refunded, rejected, or failed during this period. Lower is better.';
  } else if (cleanLabel.contains('total value')) {
    return 'The total monetary value of all active inventory items currently in stock, calculated based on their cost per unit.';
  } else if (cleanLabel.contains('low stock')) {
    return 'The number of ingredients whose stock levels have fallen below their minimum safety thresholds. These items should be reordered soon.';
  } else if (cleanLabel.contains('turnover')) {
    return 'Measures how many times inventory is sold and replaced over a period. A higher rate indicates efficient inventory management.';
  } else if (cleanLabel.contains('dead stock')) {
    return 'Items that have had no usage or sales for a long period. These occupy space and tie up capital, indicating overstocking.';
  } else if (cleanLabel.contains('accuracy')) {
    return 'The percentage of items where physical stock counts match the recorded system stock. Higher accuracy ensures reliable operations.';
  } else if (cleanLabel.contains('gross profit')) {
    return 'Gross profit generated from food sales, calculated as Total Revenue minus Cost of Goods Sold (COGS).';
  } else if (cleanLabel.contains('avg food cost')) {
    return 'The average cost of ingredients expressed as a percentage of the menu price. Lower percentages indicate higher profitability.';
  } else if (cleanLabel.contains('avg cost/serving')) {
    return 'The average ingredient cost required to prepare a single serving of a dish across the menu.';
  } else if (cleanLabel.contains('total waste cost')) {
    return 'Total value of ingredients recorded as waste due to spoilage, mistakes, damage, or expiration.';
  } else if (cleanLabel.contains('waste as %')) {
    return 'The percentage of food cost that was lost as waste. Calculated as Total Waste Cost divided by total cost of food prepared.';
  } else if (cleanLabel.contains('total purchases')) {
    return 'Total spending on inventory purchase orders (POs) during the selected period.';
  } else if (cleanLabel.contains('po count')) {
    return 'Total number of purchase orders created, including pending, received, partial, and closed POs.';
  } else if (cleanLabel.contains('pending po')) {
    return 'The number of purchase orders that have been sent to suppliers but not yet received.';
  } else if (cleanLabel.contains('received/partial')) {
    return 'The number of purchase orders that have been successfully received or partially received from suppliers.';
  } else if (cleanLabel.contains('total sessions')) {
    return 'The total number of cash register sessions opened and closed during the selected period.';
  } else if (cleanLabel.contains('opening float')) {
    return 'The total starting cash drawer amount (float balance) across all sessions in this period.';
  } else if (cleanLabel.contains('expected cash')) {
    return 'Expected ending cash drawer amount, calculated as Opening Float plus recorded Cash Sales minus Cash Drop/Payouts.';
  } else if (cleanLabel.contains('actual cash')) {
    return 'The actual physical cash counted in the drawer at session closings.';
  } else if (cleanLabel.contains('net variance')) {
    return 'The difference between physical cash counted and expected cash. A negative variance indicates a cash shortage.';
  } else if (cleanLabel.contains('total orders')) {
    return 'The total number of orders placed (dine-in, takeaway, delivery, etc.) during the selected period.';
  } else if (cleanLabel.contains('cancelled')) {
    return 'The number of orders that were cancelled or voided, representing lost or rejected transactions.';
  } else if (cleanLabel.contains('refunded')) {
    return 'The number of orders that were refunded, indicating money returned to customers.';
  } else {
    return 'Explanation for $label metric. This card displays analytical data computed from database records for the selected date range.';
  }
}

class FlippableCard extends StatefulWidget {
  final Widget front;
  final Widget back;

  const FlippableCard({super.key, required this.front, required this.back});

  @override
  State<FlippableCard> createState() => _FlippableCardState();
}

class _FlippableCardState extends State<FlippableCard>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;
  bool _isFront = true;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _animation = Tween<double>(
      begin: 0.0,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggleCard() {
    if (_isFront) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
    setState(() {
      _isFront = !_isFront;
    });
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _toggleCard,
      behavior: HitTestBehavior.opaque,
      child: AnimatedBuilder(
        animation: _animation,
        builder: (context, child) {
          final transformValue = _animation.value;
          final rotationValue = transformValue * 3.141592653589793;
          final isBack = rotationValue > (3.141592653589793 / 2);

          return Transform(
            transform: Matrix4.identity()
              ..setEntry(3, 2, 0.001) // perspective
              ..rotateY(rotationValue),
            alignment: Alignment.center,
            child: isBack
                ? Transform(
                    transform: Matrix4.identity()..rotateY(3.141592653589793),
                    alignment: Alignment.center,
                    child: widget.back,
                  )
                : widget.front,
          );
        },
      ),
    );
  }
}
