import 'dart:async';
import 'dart:math' as math;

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
import '../../Widgets/ai/morning_briefing_card.dart';
import '../../services/ai/ai_insights_service.dart';
import '../../Widgets/ai/anomaly_alerts_banner.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/LargeScreenSafeSection.dart';
import '../../services/analytics/dashboard_summary_service.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../services/expenses/expense_service.dart';
import '../../Models/expense_model.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../Widgets/Permissions.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/safe_firestore_value.dart';
import '../../Widgets/large_kpi_card.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../theme/app_theme_tokens.dart';
import '../../services/core/industry_context_service.dart';
import '../../Models/industry_model.dart';
import '../../models/dashboard_stats_model.dart';
import '../../services/dashboard_stats_service.dart';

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

enum _DashboardDateRange { today, yesterday, sevenDays, month }

class _DashboardDateWindow {
  final DateTime start;
  final DateTime end;
  final String label;
  final String shortLabel;

  const _DashboardDateWindow({
    required this.start,
    required this.end,
    required this.label,
    required this.shortLabel,
  });
}

class _AggregatorCompanySummary {
  final String sourceKey;
  final String name;
  final int totalOrders;
  final int activeOrders;
  final int deliveredOrders;
  final double grossSales;
  final double deductions;
  final double ownRiderCost;
  final double netReceivable;

  const _AggregatorCompanySummary({
    required this.sourceKey,
    required this.name,
    required this.totalOrders,
    required this.activeOrders,
    required this.deliveredOrders,
    required this.grossSales,
    required this.deductions,
    required this.ownRiderCost,
    required this.netReceivable,
  });
}

class _AggregatorDashboardSummary {
  final int totalOrders;
  final int activeOrders;
  final int deliveredOrders;
  final double grossSales;
  final double deductions;
  final double netReceivable;
  final List<_AggregatorCompanySummary> companies;

  const _AggregatorDashboardSummary({
    required this.totalOrders,
    required this.activeOrders,
    required this.deliveredOrders,
    required this.grossSales,
    required this.deductions,
    required this.netReceivable,
    required this.companies,
  });
}

class _OrderTypeGroup {
  final String title;
  final IconData icon;
  final Color color;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> orders;

  const _OrderTypeGroup({
    required this.title,
    required this.icon,
    required this.color,
    required this.orders,
  });
}

class _DashboardAccess {
  final bool dailyBriefing;
  final bool aiInsights;
  final bool salesReport;
  final bool financeReport;
  final bool operationsReport;
  final bool attendance;
  final bool expenses;
  final bool riders;
  final bool stockManagement;
  final bool centralKitchen;
  final bool orderHistory;

  const _DashboardAccess({
    required this.dailyBriefing,
    required this.aiInsights,
    required this.salesReport,
    required this.financeReport,
    required this.operationsReport,
    required this.attendance,
    required this.expenses,
    required this.riders,
    required this.stockManagement,
    required this.centralKitchen,
    required this.orderHistory,
  });

  factory _DashboardAccess.from(AppFeatureService features) {
    const dailyBriefingRequirement = FeatureAccessRequirement(
      label: 'Gemini Daily Briefing',
      anyOf: [
        FeatureKey('ai', 'ai_insights'),
        FeatureKey('ai', 'ask_qore'),
      ],
    );
    const aiInsightsRequirement = FeatureAccessRequirement(
      label: 'AI Insights',
      anyOf: [FeatureKey('ai', 'ai_insights')],
    );
    return _DashboardAccess(
      dailyBriefing: dailyBriefingRequirement.allows(features),
      aiInsights: aiInsightsRequirement.allowsOperational(features),
      salesReport: FeatureAccessMatrix.forTab(AppTab.reportSales)
          .allowsOperational(features),
      financeReport: FeatureAccessMatrix.forTab(AppTab.reportFinance)
          .allowsOperational(features),
      operationsReport: FeatureAccessMatrix.forTab(AppTab.reportOperations)
          .allowsOperational(features),
      attendance: FeatureAccessMatrix.forTab(AppTab.attendance)
          .allowsOperational(features),
      expenses: FeatureAccessMatrix.forTab(AppTab.expenses)
          .allowsOperational(features),
      riders:
          FeatureAccessMatrix.forTab(AppTab.riders).allowsOperational(features),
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
      expenses ||
      stockManagement ||
      centralKitchen;

  bool get aggregatorInsights =>
      orderHistory || salesReport || operationsReport;

  bool get showBusinessPerformance =>
      salesReport || financeReport || operationsReport || stockManagement;

  bool get needsOrderStream =>
      salesReport ||
      orderHistory ||
      showBusinessPerformance ||
      aggregatorInsights;

  bool get hasAnyContent =>
      dailyBriefing ||
      aiInsights ||
      hasKpis ||
      showBusinessPerformance ||
      orderHistory ||
      aggregatorInsights;

  @override
  bool operator ==(Object other) {
    return other is _DashboardAccess &&
        other.dailyBriefing == dailyBriefing &&
        other.aiInsights == aiInsights &&
        other.salesReport == salesReport &&
        other.financeReport == financeReport &&
        other.operationsReport == operationsReport &&
        other.attendance == attendance &&
        other.expenses == expenses &&
        other.riders == riders &&
        other.stockManagement == stockManagement &&
        other.centralKitchen == centralKitchen &&
        other.orderHistory == orderHistory;
  }

  @override
  int get hashCode => Object.hash(
        dailyBriefing,
        aiInsights,
        salesReport,
        financeReport,
        operationsReport,
        attendance,
        expenses,
        riders,
        stockManagement,
        centralKitchen,
        orderHistory,
      );
}

enum _DashboardLargeTab { overview, sales, aggregators, activity }

class DashboardScreenLarge extends StatefulWidget {
  final AppTabNavigator onTabChange;

  const DashboardScreenLarge({super.key, required this.onTabChange});

  @override
  State<DashboardScreenLarge> createState() => _DashboardScreenLargeState();
}

class _DashboardScreenLargeState extends State<DashboardScreenLarge>
    with WidgetsBindingObserver {
  // Cached streams & SWR snapshots (CQRS read models — ~2 reads total)
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>? _ordersStream;
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>? _expensesStream;
  Stream<BranchDashboardLiveSummary>? _liveSummaryStream;
  Stream<BranchMonthlyPnlSummary>? _monthlyPnlStream;
  Future<int>? _pendingTransfersCountFallback;
  String _pendingTransfersFallbackScopeKey = '';
  String _lastOperatingDateKey = '';
  BranchDashboardLiveSummary? _cachedLiveSummary;
  BranchMonthlyPnlSummary? _cachedMonthlyPnl;
  Stream<List<AggregatorConfig>>? _aggregatorConfigsStream;
  Stream<DashboardStatsModel>? _dashboardStatsStream;
  _DashboardLargeTab _selectedTab = _DashboardLargeTab.overview;
  _DashboardDateRange _selectedDateRange = _DashboardDateRange.today;
  bool _resumeRefreshing = false;
  Timer? _resumeRefreshTimer;
  // Auto-recovery timer: resets streams when a Firestore error occurs
  Timer? _streamErrorRecoveryTimer;
  Timer? _minuteRefreshTimer;
  final ValueNotifier<int> _clockTick = ValueNotifier<int>(0);

  // Cached best seller memoization
  String? _cachedBestSeller;
  int _cachedBestSellerDocCount = -1;
  String? _cachedBestSellerFirstId;

  // Track key parameters to know when to invalidate cache
  List<String> _lastBranchIds = [];
  List<String> _lastFilterBranchIds = [];
  bool _lastIsSuperAdmin = false;
  DateTime? _lastPnlDate;
  String _lastLiveSummaryScopeKey = '';
  String _lastMonthlyPnlScopeKey = '';
  _DashboardDateRange? _lastDateRange;
  _DashboardAccess? _lastAccess;
  // Track account identity so a login change forces full stream recreation
  String _lastUserIdentifier = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Notify only lightweight clock/freshness listeners — never rebuild the
    // entire 4,000-line dashboard tree every minute. Also detect 06:00 AM QAT
    // operating-day rollover so wall-mounted screens never stay stuck on yesterday.
    _lastOperatingDateKey =
        DateFormat('yyyy-MM-dd').format(_dateWindow(_selectedDateRange).start);
    _minuteRefreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      _clockTick.value++;
      final currentDayKey =
          DateFormat('yyyy-MM-dd').format(_dateWindow(_selectedDateRange).start);
      if (currentDayKey != _lastOperatingDateKey) {
        _lastOperatingDateKey = currentDayKey;
        setState(() {
          _ordersStream = null;
          _expensesStream = null;
          _dashboardStatsStream = null;
          _lastDateRange = null;
          _cachedBestSeller = null;
          _cachedBestSellerDocCount = -1;
          _cachedBestSellerFirstId = null;
        });
        _updateStreamsAndFutures(context);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    try {
      _updateStreamsAndFutures(context);
    } catch (e, st) {
      LargeScreenErrorState.logTechnical(
        'DashboardScreenLarge._updateStreamsAndFutures',
        e,
        st,
      );
    }
  }

  @override
  void dispose() {
    _resumeRefreshTimer?.cancel();
    _streamErrorRecoveryTimer?.cancel();
    _minuteRefreshTimer?.cancel();
    _clockTick.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _recoverDashboardAfterResume();
    }
  }

  void _recoverDashboardAfterResume() {
    AppErrorDialog.suppressTransientErrors(
      duration: const Duration(seconds: 12),
      reason: 'dashboard resume',
    );
    _resumeRefreshTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _resumeRefreshing = true;
      _pendingTransfersCountFallback = null;
    });
    _resumeRefreshTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      setState(() => _resumeRefreshing = false);
    });
  }

  /// Schedules a stream reset after a short delay when a Firestore stream
  /// error is detected. This auto-recovers from transient permission errors
  /// that can occur during auth token refresh or account switching.
  void _scheduleStreamErrorRecovery() {
    if (_streamErrorRecoveryTimer?.isActive ?? false) return;
    _streamErrorRecoveryTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      debugPrint('[Dashboard] Auto-recovering from stream error...');
      setState(() {
        _ordersStream = null;
        _expensesStream = null;
        _liveSummaryStream = null;
        _monthlyPnlStream = null;
        _pendingTransfersCountFallback = null;
        _dashboardStatsStream = null;
        _lastPnlDate = null;
        _lastDateRange = null;
      });
      _updateStreamsAndFutures(context);
    });
  }

  void _resetDashboardRuntimeCaches() {
    _ordersStream = null;
    _expensesStream = null;
    _liveSummaryStream = null;
    _monthlyPnlStream = null;
    _pendingTransfersCountFallback = null;
    _cachedLiveSummary = null;
    _cachedMonthlyPnl = null;
    _lastLiveSummaryScopeKey = '';
    _lastMonthlyPnlScopeKey = '';
    _aggregatorConfigsStream = null;
    _dashboardStatsStream = null;
    _cachedBestSeller = null;
    _cachedBestSellerDocCount = -1;
    _cachedBestSellerFirstId = null;
    _lastBranchIds = [];
    _lastFilterBranchIds = [];
    _lastIsSuperAdmin = false;
    _lastPnlDate = null;
    _lastDateRange = null;
    _lastAccess = null;
    _lastUserIdentifier = '';
  }

  bool _areListsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final setA = a.toSet();
    for (final item in b) {
      if (!setA.contains(item)) return false;
    }
    return true;
  }

  void _updateStreamsAndFutures(BuildContext context) {
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final access = _DashboardAccess.from(
        Provider.of<AppFeatureService>(context, listen: false));

    final currentBranchIds = userScope.branchIds;
    final currentFilterBranchIds =
        branchFilter.getFilterBranchIds(currentBranchIds);
    final currentIsSuperAdmin = userScope.isSuperAdmin;
    final currentUserIdentifier = userScope.userIdentifier;

    final now = TimeUtils.nowQatar();
    final currentPnlDate = TimeUtils.restaurantDateTime(now.year, now.month, 1);

    // ✅ CRITICAL FIX: Detect account change and force full reset.
    // Without this, stale Firestore streams from the previous account's auth
    // context can emit permission-denied errors into the new session.
    final accountChanged = _lastUserIdentifier != currentUserIdentifier &&
        currentUserIdentifier.isNotEmpty;
    if (accountChanged) {
      debugPrint(
          '[Dashboard] Account changed ($currentUserIdentifier), resetting all streams.');
      _resetDashboardRuntimeCaches();
      _lastUserIdentifier = currentUserIdentifier;
    }

    // Check if branch selection, admin scope, date range, or feature access changed.
    final branchesChanged = !_areListsEqual(_lastBranchIds, currentBranchIds) ||
        !_areListsEqual(_lastFilterBranchIds, currentFilterBranchIds) ||
        _lastIsSuperAdmin != currentIsSuperAdmin;

    final rangeChanged = _lastDateRange != _selectedDateRange;
    final accessChanged = _lastAccess != access;

    if (_ordersStream == null ||
        branchesChanged ||
        rangeChanged ||
        accessChanged) {
      _ordersStream = _getOrdersStream(context, _selectedDateRange);
      _expensesStream = _getExpensesStream(context, _selectedDateRange);
      
      final dateWindow = _dateWindow(_selectedDateRange);
      final dateStr = DateFormat('yyyy-MM-dd').format(dateWindow.start);
      final targetBranchIds = currentFilterBranchIds.isEmpty ? currentBranchIds : currentFilterBranchIds;
      
      final isSingleDay = _selectedDateRange == _DashboardDateRange.today || 
                          _selectedDateRange == _DashboardDateRange.yesterday;
      if (isSingleDay) {
        _dashboardStatsStream = DashboardStatsService().streamDashboardStats(
          branchIds: targetBranchIds,
          dateStr: dateStr,
        );
      } else {
        _dashboardStatsStream = null;
      }

      _lastBranchIds = List.from(currentBranchIds);
      _lastFilterBranchIds = List.from(currentFilterBranchIds);
      _lastIsSuperAdmin = currentIsSuperAdmin;
      _lastUserIdentifier = currentUserIdentifier;
      _lastDateRange = _selectedDateRange;
      _lastOperatingDateKey = dateStr;
      // Clear best-seller memo whenever branch scope or date range changes
      // so identical doc counts/first IDs never leak stale labels across views.
      _cachedBestSeller = null;
      _cachedBestSellerDocCount = -1;
      _cachedBestSellerFirstId = null;
    }

    final summaryBranchIds = currentFilterBranchIds.isEmpty
        ? currentBranchIds
        : currentFilterBranchIds;
    final needsLiveSummary =
        access.stockManagement || access.attendance || access.centralKitchen || access.expenses;
    final liveScopeKey = DashboardSummaryService.scopeKey(summaryBranchIds);
    if (needsLiveSummary &&
        (_liveSummaryStream == null || branchesChanged || accessChanged)) {
      if (branchesChanged) {
        _cachedLiveSummary = null;
      }
      _lastLiveSummaryScopeKey = liveScopeKey;
      _liveSummaryStream =
          DashboardSummaryService().streamLiveSummary(summaryBranchIds);
      _pendingTransfersCountFallback = summaryBranchIds.isNotEmpty
          ? DashboardSummaryService()
              .fetchPendingTransfersCountFallback(summaryBranchIds)
          : null;
      _pendingTransfersFallbackScopeKey = liveScopeKey;
      if (summaryBranchIds.isNotEmpty) {
        final requestedScope = liveScopeKey;
        unawaited(
          DashboardSummaryService.loadCachedLiveSummary(summaryBranchIds)
              .then((cached) {
            if (mounted &&
                cached != null &&
                _lastLiveSummaryScopeKey == requestedScope &&
                _cachedLiveSummary == null) {
              setState(() => _cachedLiveSummary = cached);
            }
          }),
        );
      }
    } else if (!needsLiveSummary) {
      _liveSummaryStream = null;
      _cachedLiveSummary = null;
      _lastLiveSummaryScopeKey = '';
    }

    if (_aggregatorConfigsStream == null || accessChanged) {
      _aggregatorConfigsStream = AggregatorService().streamConfigs();
    }

    // Monthly P&L summary read model (1 doc per branch, 0 client writes!)
    final pnlMonthChanged = _lastPnlDate == null ||
        _lastPnlDate!.year != currentPnlDate.year ||
        _lastPnlDate!.month != currentPnlDate.month;
    final monthKey = DateFormat('yyyy-MM').format(currentPnlDate);
    final pnlScopeKey = '${liveScopeKey}_$monthKey';

    if (access.financeReport &&
        (_monthlyPnlStream == null ||
            branchesChanged ||
            pnlMonthChanged ||
            accessChanged)) {
      if (branchesChanged || pnlMonthChanged) {
        _cachedMonthlyPnl = null;
      }
      _lastMonthlyPnlScopeKey = pnlScopeKey;
      _monthlyPnlStream = DashboardSummaryService().streamMonthlyPnlSummary(
        branchIds: summaryBranchIds,
        monthKey: monthKey,
      );
      if (summaryBranchIds.isNotEmpty) {
        final requestedPnlKey = pnlScopeKey;
        unawaited(
          DashboardSummaryService.loadCachedPnlSummary(summaryBranchIds, monthKey)
              .then((cached) {
            if (mounted &&
                cached != null &&
                _lastMonthlyPnlScopeKey == requestedPnlKey &&
                _cachedMonthlyPnl == null) {
              setState(() => _cachedMonthlyPnl = cached);
            }
          }),
        );
      }
      _lastPnlDate = currentPnlDate;
    } else if (!access.financeReport) {
      _monthlyPnlStream = null;
      _cachedMonthlyPnl = null;
      _lastMonthlyPnlScopeKey = '';
    }

    _lastAccess = access;
  }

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
    widget.onTabChange(tab, rememberDashboardReturn: true);
  }

  void _openClockedInStaff(BuildContext context, UserScopeService userScope) {
    final target = userScope.can(Permissions.canManageAttendance)
        ? AppTab.attendance
        : AppTab.staffManagement;
    _openDashboardTarget(context, target);
  }

  static int _ordersStreamLimitForRange(_DashboardDateRange range) {
    return (range == _DashboardDateRange.today ||
            range == _DashboardDateRange.yesterday)
        ? 700
        : 1600;
  }

  // ─── Data Streams ───────────────────────────────────────────────────────
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _getOrdersStream(
    BuildContext context,
    _DashboardDateRange range,
  ) {
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final window = _dateWindow(range);
    final base = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('timestamp',
            isGreaterThanOrEqualTo: Timestamp.fromDate(window.start))
        .where('timestamp', isLessThan: Timestamp.fromDate(window.end))
        .orderBy('timestamp', descending: true)
        .limit(_ordersStreamLimitForRange(range));
    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: base,
      branchIds:
          filterBranchIds.isEmpty ? userScope.branchIds : filterBranchIds,
      isSuperAdmin: userScope.isSuperAdmin,
      operation: 'Dashboard ranged orders',
      sort: (a, b) {
        final aTs =
            _dateValue(a.data()['timestamp'])?.millisecondsSinceEpoch ?? 0;
        final bTs =
            _dateValue(b.data()['timestamp'])?.millisecondsSinceEpoch ?? 0;
        return bTs.compareTo(aTs);
      },
    ).map((snapshot) => snapshot.docs);
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _getExpensesStream(
    BuildContext context,
    _DashboardDateRange range,
  ) {
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final window = _dateWindow(range);
    final base = FirebaseFirestore.instance
        .collection(AppConstants.collectionExpenses)
        .where('startDate', isLessThan: Timestamp.fromDate(window.end))
        .orderBy('startDate', descending: true)
        .limit(400);
    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: base,
      branchIds:
          filterBranchIds.isEmpty ? userScope.branchIds : filterBranchIds,
      isSuperAdmin: userScope.isSuperAdmin,
      operation: 'Dashboard ranged expenses',
      sort: (a, b) {
        final aTs =
            _dateValue(a.data()['startDate'])?.millisecondsSinceEpoch ?? 0;
        final bTs =
            _dateValue(b.data()['startDate'])?.millisecondsSinceEpoch ?? 0;
        return bTs.compareTo(aTs);
      },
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
    final industry = context.watch<IndustryContextService>().currentIndustry;
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final colors = context.appColors;

    // ✅ Premium Layout Box Config
    final bool isDark = themeService.isDarkMode;
    final Color cardBg = colors.surface;
    final Color glassBorder = colors.border;
    final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final double pagePadding = compactLarge ? 16 : 28;
    final double sectionGap = compactLarge ? 18 : 28;
    final visibleTabs = _visibleDashboardTabs(access, industry);
    final activeTab = visibleTabs.contains(_selectedTab)
        ? _selectedTab
        : (visibleTabs.isEmpty ? _selectedTab : visibleTabs.first);
    if (activeTab != _selectedTab) {
      _recoverSelectedTabAfterBuild(activeTab);
    }
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: colors.shadow,
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    if (!access.needsOrderStream) {
      return _buildScaffold(
        context: context,
        orderState: const _DashboardOrderState(docs: [], isLoading: false),
        aggregatorConfigs: const <AggregatorConfig>[],
        access: access,
        userScope: userScope,
        branchFilter: branchFilter,
        primary: primary,
        isDark: isDark,
        cardBg: cardBg,
        glassBorder: glassBorder,
        premiumShadow: premiumShadow,
        pagePadding: pagePadding,
        sectionGap: sectionGap,
        compactLarge: compactLarge,
        visibleTabs: visibleTabs,
        activeTab: activeTab,
      );
    }

    return StreamBuilder<DashboardStatsModel>(
      stream: _dashboardStatsStream,
      builder: (context, statsSnapshot) {
        final stats = statsSnapshot.data;
        return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
          stream: _ordersStream,
          builder: (context, orderSnapshot) {
            final orderState = _DashboardOrderState.fromSnapshot(orderSnapshot);
            if (orderSnapshot.hasError) {
              LargeScreenErrorState.logTechnical(
                'DashboardScreenLarge.ordersStream',
                orderSnapshot.error,
              );
              _scheduleStreamErrorRecovery();
            }
            return StreamBuilder<List<AggregatorConfig>>(
              stream: _aggregatorConfigsStream,
              builder: (context, aggregatorSnapshot) {
                return _buildScaffold(
                  context: context,
                  orderState: orderState,
                  aggregatorConfigs: aggregatorSnapshot.data ?? const <AggregatorConfig>[],
                  stats: stats,
                  access: access,
                  userScope: userScope,
                  branchFilter: branchFilter,
                  primary: primary,
                  isDark: isDark,
                  cardBg: cardBg,
                  glassBorder: glassBorder,
                  premiumShadow: premiumShadow,
                  pagePadding: pagePadding,
                  sectionGap: sectionGap,
                  compactLarge: compactLarge,
                  visibleTabs: visibleTabs,
                  activeTab: activeTab,
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildScaffold({
    required BuildContext context,
    required _DashboardOrderState orderState,
    required List<AggregatorConfig> aggregatorConfigs,
    DashboardStatsModel? stats,
    required _DashboardAccess access,
    required UserScopeService userScope,
    required BranchFilterService branchFilter,
    required Color primary,
    required bool isDark,
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
    required double pagePadding,
    required double sectionGap,
    required bool compactLarge,
    required List<_DashboardLargeTab> visibleTabs,
    required _DashboardLargeTab activeTab,
  }) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          QoreTopLoadingBar(
            visible: _resumeRefreshing || (orderState.isLoading && stats != null),
            color: primary,
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                pagePadding,
                pagePadding,
                pagePadding,
                pagePadding + 12,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints:
                      BoxConstraints(maxWidth: compactLarge ? 1180 : 1400),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!access.hasAnyContent)
                        _buildTierEmptyState(context, primary, cardBg,
                            glassBorder, premiumShadow)
                      else ...[
                        _buildDashboardTabs(
                          context,
                          visibleTabs,
                          activeTab,
                          access,
                          primary,
                          glassBorder,
                          compactLarge,
                        ),
                        if (_resumeRefreshing) ...[
                          const SizedBox(height: 12),
                          _DashboardInlineNotice(
                            text: 'Refreshing dashboard after resume...',
                            color: primary,
                          ),
                        ],
                        SizedBox(height: sectionGap),
                        _buildDashboardTabBody(
                          context: context,
                          tab: activeTab,
                          access: access,
                          orderState: orderState,
                          aggregatorConfigs: aggregatorConfigs,
                          stats: stats,
                          userScope: userScope,
                          branchFilter: branchFilter,
                          primary: primary,
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                          sectionGap: sectionGap,
                        ),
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

  void _recoverSelectedTabAfterBuild(_DashboardLargeTab recoveredTab) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _selectedTab == recoveredTab) return;
      setState(() => _selectedTab = recoveredTab);
    });
  }

  void _selectVisibleDashboardTab(
    _DashboardLargeTab tab,
    List<_DashboardLargeTab> visibleTabs,
  ) {
    if (!mounted || _selectedTab == tab || !visibleTabs.contains(tab)) {
      return;
    }
    setState(() => _selectedTab = tab);
  }

  void _selectDashboardTabSafely(
    _DashboardLargeTab tab,
    _DashboardAccess access,
  ) {
    final industry = context.read<IndustryContextService>().currentIndustry;
    final visibleTabs = _visibleDashboardTabs(access, industry);
    if (!visibleTabs.contains(tab)) {
      debugPrint(
        'Dashboard tab selection ignored because ${tab.name} is not visible.',
      );
      return;
    }
    _selectVisibleDashboardTab(tab, visibleTabs);
  }

  List<_DashboardLargeTab> _visibleDashboardTabs(
    _DashboardAccess access,
    IndustryType industry,
  ) {
    return [
      if (access.hasKpis || access.dailyBriefing || access.aiInsights)
        _DashboardLargeTab.overview,
      if (access.salesReport || access.financeReport) _DashboardLargeTab.sales,
      if (access.aggregatorInsights && industry.supportsAggregators) _DashboardLargeTab.aggregators,
      if (access.orderHistory) _DashboardLargeTab.activity,
    ];
  }

  String _dashboardTabLabel(_DashboardLargeTab tab) {
    switch (tab) {
      case _DashboardLargeTab.overview:
        return 'Overview';
      case _DashboardLargeTab.sales:
        return 'Sales';
      case _DashboardLargeTab.aggregators:
        return 'Aggregators';
      case _DashboardLargeTab.activity:
        return 'Activity';
    }
  }

  List<String> _effectiveDashboardBranchIds(
    UserScopeService userScope,
    BranchFilterService branchFilter,
  ) {
    final filtered = branchFilter.getFilterBranchIds(userScope.branchIds);
    return filtered.isEmpty ? userScope.branchIds : filtered;
  }

  Widget _buildDashboardTabs(
    BuildContext context,
    List<_DashboardLargeTab> visibleTabs,
    _DashboardLargeTab activeTab,
    _DashboardAccess access,
    Color primary,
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
              child: Builder(builder: (context) {
                final tab = visibleTabs[index];
                final selected = tab == activeTab;
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  decoration: BoxDecoration(
                    color: selected ? primary : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    child: InkWell(
                      onTap: () => _selectDashboardTabSafely(tab, access),
                      borderRadius: BorderRadius.circular(10),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: compactLarge ? 8 : 12,
                          vertical: compactLarge ? 10 : 12,
                        ),
                        child: Text(
                          _dashboardTabLabel(tab).toUpperCase(),
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color:
                                selected ? Colors.white : colors.textSecondary,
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
              }),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDashboardTabBody({
    required BuildContext context,
    required _DashboardLargeTab tab,
    required _DashboardAccess access,
    required _DashboardOrderState orderState,
    required List<AggregatorConfig> aggregatorConfigs,
    DashboardStatsModel? stats,
    required UserScopeService userScope,
    required BranchFilterService branchFilter,
    required Color primary,
    required bool isDark,
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
    required double sectionGap,
  }) {
    final branchIds = _effectiveDashboardBranchIds(userScope, branchFilter);
    final textColor =
        Theme.of(context).textTheme.bodyLarge?.color ?? Colors.black;

    try {
      switch (tab) {
        case _DashboardLargeTab.overview:
          final aiService =
              access.aiInsights ? context.watch<AIInsightsService>() : null;
          final alerts = aiService?.anomalyAlerts
                  .where((a) => !a.isResolved)
                  .toList() ??
              const [];
          final showAlerts = access.aiInsights &&
              (alerts.isNotEmpty || (aiService?.isThrottled ?? false));

          return _buildDashboardSectionStack(
            sectionGap,
            [
              if (showAlerts)
                _buildSafeDashboardSection(
                  context: context,
                  source: 'DashboardScreenLarge.overview.alerts',
                  title: 'Alerts could not refresh',
                  builder: () => AnomalyAlertsBanner(
                    branchIds: branchIds,
                    margin: EdgeInsets.zero,
                  ),
                ),
              if (access.dailyBriefing)
                _buildSafeDashboardSection(
                  context: context,
                  source: 'DashboardScreenLarge.overview.daily_briefing',
                  title: 'Daily briefing could not refresh',
                  builder: () => _buildPremiumWrapper(
                    MorningBriefingCard(
                      branchIds: branchIds,
                      margin: EdgeInsets.zero,
                    ),
                    premiumShadow,
                    24,
                  ),
                ),
              if (access.hasKpis)
                _buildPerformanceIndicatorsSection(
                  context: context,
                  primary: primary,
                  isDark: isDark,
                  cardBg: cardBg,
                  glassBorder: glassBorder,
                  premiumShadow: premiumShadow,
                  orderState: orderState,
                  access: access,
                  aggregatorConfigs: aggregatorConfigs,
                  stats: stats,
                ),
            ],
          );
        case _DashboardLargeTab.sales:
          return _buildDashboardSectionStack(
            sectionGap,
            [
              if (access.salesReport)
                _buildSafeDashboardSection(
                  context: context,
                  source: 'DashboardScreenLarge.sales.chart',
                  title: 'Sales chart could not refresh',
                  builder: () => _buildChartSection(context, primary, isDark,
                      cardBg, glassBorder, premiumShadow, orderState, stats: stats),
                ),
              if (access.salesReport || access.financeReport)
                _buildSafeDashboardSection(
                  context: context,
                  source: 'DashboardScreenLarge.sales.kpis',
                  title: 'Sales snapshot could not refresh',
                  builder: () => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildSectionHeaderWithDateFilter(
                        context,
                        title: 'Sales Snapshot',
                        primary: primary,
                        compact: ResponsiveHelper.isCompactWithinLarge(context),
                      ),
                      const SizedBox(height: 14),
                      _buildKpiCardsRow(
                        context,
                        primary,
                        isDark,
                        cardBg,
                        glassBorder,
                        premiumShadow,
                        orderState,
                        access,
                        aggregatorConfigs: aggregatorConfigs,
                        stats: stats,
                        includeOperationsLogistics: false,
                      ),
                    ],
                  ),
                ),
              if (access.salesReport || access.financeReport)
                _buildSafeDashboardSection(
                  context: context,
                  source: 'DashboardScreenLarge.sales.performance',
                  title: 'Business performance could not refresh',
                  builder: () => _buildPremiumWrapper(
                    BusinessPerformancePanel(
                      branchIds: branchIds,
                      primaryColor: primary,
                      surfaceColor: cardBg,
                      textColor: textColor,
                      ordersOverride: orderState.docs,
                      isOrdersLoading: orderState.isLoading,
                      ordersError: orderState.error,
                      showSalesStats: access.salesReport,
                      showInventoryAlerts: false,
                      showMarginStats: access.financeReport,
                      periodLabel: _dateWindow(_selectedDateRange).label,
                    ),
                    premiumShadow,
                    24,
                  ),
                ),
            ],
          );
        case _DashboardLargeTab.aggregators:
          return _buildDashboardSectionStack(
            sectionGap,
            [
              _buildSafeDashboardSection(
                context: context,
                source: 'DashboardScreenLarge.aggregators',
                title: 'Aggregator data could not refresh',
                builder: () => _buildAggregatorDashboardSection(
                  context,
                  primary,
                  isDark,
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  orderState,
                  aggregatorConfigs,
                ),
              ),
            ],
          );
        case _DashboardLargeTab.activity:
          return _buildDashboardSectionStack(
            sectionGap,
            [
              _buildSafeDashboardSection(
                context: context,
                source: 'DashboardScreenLarge.activity',
                title: 'Order activity could not refresh',
                builder: () => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildSectionHeaderWithDateFilter(
                      context,
                      title: 'Live Operations',
                      primary: primary,
                      compact: ResponsiveHelper.isCompactWithinLarge(context),
                    ),
                    const SizedBox(height: 14),
                    _buildGroupedOrdersActivity(
                      context,
                      primary,
                      isDark,
                      cardBg,
                      glassBorder,
                      premiumShadow,
                      orderState,
                      aggregatorConfigs,
                    ),
                  ],
                ),
              ),
            ],
          );
      }
    } catch (error, stack) {
      LargeScreenErrorState.logTechnical(
        'DashboardScreenLarge.${tab.name}.tab',
        error,
        stack,
      );
      // ✅ FIX: Show a recoverable error state instead of permanently
      // rethrowing. The onRetry clears the orders stream cache so a fresh
      // Firestore stream is created on the next build.
      return LargeScreenErrorState(
        source: 'DashboardScreenLarge.${tab.name}',
        title: '${_dashboardTabLabel(tab)} could not refresh',
        message:
            'This dashboard tab could not update safely. Tap Retry or switch tabs to try again.',
        error: error,
        compact: false,
        onRetry: () {
          if (!mounted) return;
          setState(() {
            _ordersStream = null;
            _expensesStream = null;
            _liveSummaryStream = null;
            _monthlyPnlStream = null;
            _pendingTransfersCountFallback = null;
            _dashboardStatsStream = null;
            _lastPnlDate = null;
            _lastDateRange = null;
          });
          _updateStreamsAndFutures(context);
        },
      );
    }
  }

  Widget _buildPerformanceIndicatorsSection({
    required BuildContext context,
    required Color primary,
    required bool isDark,
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
    required _DashboardOrderState orderState,
    required _DashboardAccess access,
    required List<AggregatorConfig> aggregatorConfigs,
    DashboardStatsModel? stats,
  }) {
    Widget buildHeader() => _buildSectionHeaderWithDateFilter(
          context,
          title: 'Performance Indicators',
          primary: primary,
          compact: ResponsiveHelper.isCompactWithinLarge(context),
        );

    // ✅ FIX: Wrap in LargeScreenSafeSection so that if this section throws,
    // a retry button is shown instead of propagating the error upward to
    // Flutter's ErrorWidget.builder.
    return LargeScreenSafeSection(
      source: 'DashboardScreenLarge.kpi.layout',
      title: 'Performance Indicators could not refresh',
      message:
          'The KPI cards could not update. Tap Retry to reload.',
      compact: false,
      onRetry: () {
        if (!mounted) return;
        setState(() {
          _ordersStream = null;
          _expensesStream = null;
          _liveSummaryStream = null;
          _monthlyPnlStream = null;
          _pendingTransfersCountFallback = null;
          _dashboardStatsStream = null;
          _lastPnlDate = null;
          _lastDateRange = null;
        });
        _updateStreamsAndFutures(context);
      },
      childBuilder: () {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            buildHeader(),
            const SizedBox(height: 14),
            _buildKpiCardsRow(
              context,
              primary,
              isDark,
              cardBg,
              glassBorder,
              premiumShadow,
              orderState,
              access,
              aggregatorConfigs: aggregatorConfigs,
              stats: stats,
              mergeGroups: true,
            ),
          ],
        );
      },
    );
  }

  Widget _buildSafeDashboardSection({
    required BuildContext context,
    required String source,
    required String title,
    required Widget Function() builder,
  }) {
    return LargeScreenSafeSection(
      title: title,
      message:
          'This dashboard section could not update safely. Switch tabs or refresh the page to try again.',
      source: source,
      childBuilder: builder,
    );
  }

  Widget _buildDashboardSectionStack(double gap, List<Widget> sections) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (int index = 0; index < sections.length; index++) ...[
          if (index > 0) SizedBox(height: gap),
          sections[index],
        ],
      ],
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
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(compact ? 24 : 40),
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
              color: primary.withValues(alpha: 0.1),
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

  TextStyle _sectionTitleStyle(BuildContext context) {
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return TextStyle(
      fontSize: compact ? 17.5 : 20,
      fontWeight: FontWeight.w900,
      letterSpacing: -0.5,
      color: context.appColors.textPrimary,
    );
  }

  Widget _buildSectionHeaderWithDateFilter(
    BuildContext context, {
    required String title,
    required Color primary,
    required bool compact,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final showWrap = constraints.maxWidth < 680;
        final titleWidget = Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Text(
            title,
            style: _sectionTitleStyle(context),
          ),
        );
        final filter = _buildDateRangeFilter(primary, compact: compact);
        if (showWrap) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              titleWidget,
              const SizedBox(height: 10),
              filter,
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: titleWidget),
            filter,
          ],
        );
      },
    );
  }

  Widget _buildDateRangeFilter(Color primary, {required bool compact}) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: _DashboardDateRange.values.map((range) {
          final selected = range == _selectedDateRange;
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 1),
            child: InkWell(
              onTap: () {
                if (_selectedDateRange == range) return;
                setState(() {
                  _selectedDateRange = range;
                  _ordersStream = null;
                  _expensesStream = null;
                  _dashboardStatsStream = null;
                  _lastDateRange = null;
                });
                // ✅ FIX: _updateStreamsAndFutures is only called from
                // didChangeDependencies, which does NOT fire on setState.
                // We must call it explicitly here so new date-ranged streams
                // are created immediately after the filter changes.
                _updateStreamsAndFutures(context);
              },
              borderRadius: BorderRadius.circular(9),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 8 : 11,
                  vertical: compact ? 7 : 8,
                ),
                decoration: BoxDecoration(
                  color: selected ? primary : Colors.transparent,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(
                  _dateRangeChipLabel(range),
                  style: TextStyle(
                    color: selected ? Colors.white : colors.textSecondary,
                    fontSize: compact ? 11 : 12,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w700,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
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
    _DashboardAccess access, {
    List<AggregatorConfig> aggregatorConfigs = const [],
    DashboardStatsModel? stats,
    bool includeSalesRevenue = true,
    bool includeOperationsLogistics = true,
    bool mergeGroups = false,
  }) {
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);
    final effectiveBranchIds = branchFilter.getFilterBranchIds(
      userScope.branchIds,
    );

    final liveSummaryStream =
        (includeOperationsLogistics || includeSalesRevenue)
            ? _liveSummaryStream
            : null;
    final monthlyPnlStream =
        includeSalesRevenue && access.financeReport ? _monthlyPnlStream : null;

    final docs = orderState.docs;
    final isLoading = orderState.isLoading;
    final hasOrderError = orderState.hasError;
    final dateWindow = _dateWindow(_selectedDateRange);
    final windowLabel = dateWindow.shortLabel;
    final hasStatsData = stats != null &&
        !hasOrderError &&
        (stats.orderCount > 0 || (!isLoading && docs.isEmpty));
    final totalOrders = hasStatsData ? stats.orderCount : docs.length;
    final revenue = hasStatsData
        ? stats.totalRevenue
        : _safeDashboardValue<double>(
            'overview.revenue',
            0,
            () => hasOrderError ? 0.0 : _safeRevenue(docs),
          );
    // Prefer live order breakdown whenever docs are loaded so aggregator
    // active/delivered counts and per-company breakdowns stay 100% accurate.
    final aggregatorSummary = (hasStatsData && isLoading && docs.isEmpty)
        ? _AggregatorDashboardSummary(
            totalOrders: stats.aggregatorSummary.orderCount,
            activeOrders: 0,
            deliveredOrders: 0,
            grossSales: stats.aggregatorSummary.grossSales,
            deductions: stats.aggregatorSummary.aggregatorDeductions,
            netReceivable: stats.aggregatorSummary.netReceivable,
            companies: const [],
          )
        : _safeDashboardValue<_AggregatorDashboardSummary>(
            'overview.aggregatorSummary',
            const _AggregatorDashboardSummary(
              totalOrders: 0,
              activeOrders: 0,
              deliveredOrders: 0,
              grossSales: 0,
              deductions: 0,
              netReceivable: 0,
              companies: <_AggregatorCompanySummary>[],
            ),
            () => _buildAggregatorSummary(docs, aggregatorConfigs),
          );
    final bestSeller = (hasStatsData && stats.bestSeller.isNotEmpty && stats.bestSeller != 'No sales')
        ? stats.bestSeller
        : _safeDashboardValue<String>(
            'overview.bestSeller',
            'Unavailable',
            () => _bestSellerLabelCached(docs),
          );
    final delayedOrders = hasStatsData
        ? stats.delayedOrders
        : _safeDashboardValue<int>(
            'overview.delayedOrders',
            0,
            () => _delayedOrderCount(docs),
          );
    final walkInOrders = hasStatsData
        ? stats.walkInOrders
        : _safeDashboardValue<int>(
            'overview.walkInOrders',
            0,
            () => _walkInOrderCount(docs, aggregatorConfigs),
          );
    final onlineOrders = hasStatsData
        ? stats.onlineOrders
        : _safeDashboardValue<int>(
            'overview.onlineOrders',
            0,
            () => _onlineOrderCount(docs, aggregatorConfigs),
          );
    final takeawayOrders = hasStatsData
        ? stats.takeawayOrders
        : _safeDashboardValue<int>(
            'overview.takeawayOrders',
            0,
            () => _takeawayOrderCount(docs),
          );
    final pendingCount = _safeDashboardValue<int>(
      'overview.pendingOrders',
      0,
      () => hasOrderError
          ? 0
          : docs.where((d) {
              final st = SafeFirestoreValue.text(d.data()['status']);
              return st == AppConstants.statusPending;
            }).length,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 16.0;
        try {
          final industryCtx = context.watch<IndustryContextService>();
          final industry = industryCtx.currentIndustry;
          final strings = industryCtx.strings;

          final salesCards = <Widget>[
            if (includeSalesRevenue && access.salesReport) ...[
              _PremiumKpiCard(
                title: 'Revenue',
                value: hasOrderError
                    ? '--'
                    : (isLoading ? '...' : CurrencyFormatter.format(revenue)),
                icon: Icons.attach_money_rounded,
                color: Colors.green,
                badge: hasOrderError
                    ? 'Unavailable'
                    : (isLoading ? null : windowLabel),
                onTap: access.orderHistory
                    ? () => _openDashboardTarget(context, AppTab.orders)
                    : null,
                isDark: isDark,
                cardBg: cardBg,
                glassBorder: glassBorder,
                premiumShadow: premiumShadow,
              ),
      _PremiumKpiCard(
        title: strings.orders,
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
      ),
      _PremiumKpiCard(
        title: 'Pending ${strings.orders}',
        value: hasOrderError
            ? '--'
            : (isLoading ? '...' : pendingCount.toString()),
                icon: Icons.pending_actions_outlined,
                color: Colors.orange,
                badge: hasOrderError
                    ? 'Unavailable'
                    : isLoading
                        ? null
                        : (pendingCount > 0 ? 'Action needed' : 'Up to date'),
                onTap: access.orderHistory
                    ? () => _openDashboardTarget(context, AppTab.orders)
                    : null,
                isDark: isDark,
                cardBg: cardBg,
                glassBorder: glassBorder,
                premiumShadow: premiumShadow,
              ),
              if (industry.supportsAggregators)
                _PremiumKpiCard(
                  title: 'Aggregator Orders',
                  value: hasOrderError
                      ? '--'
                      : (isLoading
                          ? '...'
                          : aggregatorSummary.totalOrders.toString()),
                  icon: Icons.storefront_rounded,
                  color: const Color(0xFF7C3AED),
                  badge: hasOrderError
                      ? 'Unavailable'
                      : (isLoading ? null : windowLabel),
                  onTap: access.orderHistory
                      ? () => _selectDashboardTabSafely(
                            _DashboardLargeTab.aggregators,
                            access,
                          )
                      : null,
                  isDark: isDark,
                  cardBg: cardBg,
                  glassBorder: glassBorder,
                  premiumShadow: premiumShadow,
                ),
              _PremiumKpiCard(
                title: 'Walk-in ${strings.orders}',
                value: hasOrderError
                    ? '--'
                    : (isLoading ? '...' : walkInOrders.toString()),
                icon: industry.isFood ? Icons.restaurant_rounded : Icons.storefront_rounded,
                color: Colors.teal,
                badge: hasOrderError
                    ? 'Unavailable'
                    : (isLoading ? null : windowLabel),
                onTap: access.orderHistory
                    ? () => _openDashboardTarget(context, AppTab.orders)
                    : null,
                isDark: isDark,
                cardBg: cardBg,
                glassBorder: glassBorder,
                premiumShadow: premiumShadow,
              ),
              _PremiumKpiCard(
                title: 'Online ${strings.orders}',
                value: hasOrderError
                    ? '--'
                    : (isLoading ? '...' : onlineOrders.toString()),
                icon: Icons.language_rounded,
                color: Colors.indigo,
                badge: hasOrderError
                    ? 'Unavailable'
                    : (isLoading ? null : windowLabel),
                onTap: access.orderHistory
                    ? () => _openDashboardTarget(context, AppTab.orders)
                    : null,
                isDark: isDark,
                cardBg: cardBg,
                glassBorder: glassBorder,
                premiumShadow: premiumShadow,
              ),
              if (industry.supportsDineIn)
                _PremiumKpiCard(
                  title: 'Takeaway Orders',
                  value: hasOrderError
                      ? '--'
                      : (isLoading ? '...' : takeawayOrders.toString()),
                  icon: industry.isFood ? Icons.takeout_dining_rounded : Icons.shopping_bag_outlined,
                  color: Colors.deepOrange,
                  badge: hasOrderError
                      ? 'Unavailable'
                      : (isLoading ? null : windowLabel),
                  onTap: access.orderHistory
                      ? () => _openDashboardTarget(context, AppTab.orders)
                      : null,
                  isDark: isDark,
                  cardBg: cardBg,
                  glassBorder: glassBorder,
                  premiumShadow: premiumShadow,
                ),
              _PremiumKpiCard(
                title: 'Best Selling ${strings.menuItem}',
                value: hasOrderError ? '--' : (isLoading ? '...' : bestSeller),
                icon: Icons.workspace_premium_rounded,
                color: Colors.amber.shade700,
                badge: hasOrderError
                    ? 'Unavailable'
                    : (isLoading ? null : windowLabel),
                isDark: isDark,
                cardBg: cardBg,
                glassBorder: glassBorder,
                premiumShadow: premiumShadow,
              ),
              _PremiumKpiCard(
                title: 'Delayed ${strings.orders}',
                value: hasOrderError
                    ? '--'
                    : (isLoading ? '...' : delayedOrders.toString()),
                icon: Icons.timer_off_rounded,
                color: delayedOrders > 0 ? Colors.redAccent : Colors.grey,
                badge: hasOrderError
                    ? 'Unavailable'
                    : isLoading
                        ? null
                        : (delayedOrders > 0 ? '30+ min' : 'On time'),
                onTap: access.orderHistory
                    ? () => _openDashboardTarget(context, AppTab.orders)
                    : null,
                isDark: isDark,
                cardBg: cardBg,
                glassBorder: glassBorder,
                premiumShadow: premiumShadow,
              ),
            ],
            if (includeSalesRevenue &&
                access.expenses &&
                _expensesStream != null)
              StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
                stream: _expensesStream,
                builder: (context, snap) {
                  final hasError = snap.hasError;
                  if (hasError) _scheduleStreamErrorRecovery();
                  final loading = !snap.hasData && !hasError;
                  final total = _safeDashboardValue<double>(
                    'overview.totalExpenses',
                    0,
                    () => _expenseTotalForWindow(
                      snap.data ?? const [],
                      dateWindow,
                    ),
                  );
                  return _safeKpiCard(
                    source: 'DashboardScreenLarge.kpi.totalExpenses',
                    title: 'Total Expenses',
                    icon: Icons.payments_outlined,
                    color: Colors.pink,
                    isDark: isDark,
                    cardBg: cardBg,
                    glassBorder: glassBorder,
                    premiumShadow: premiumShadow,
                    builder: () => _PremiumKpiCard(
                      title: 'Total Expenses',
                      value: hasError
                          ? '--'
                          : (loading ? '...' : CurrencyFormatter.format(total)),
                      icon: Icons.payments_outlined,
                      color: Colors.pink,
                      badge: hasError
                          ? 'Unavailable'
                          : (loading ? null : windowLabel),
                      onTap: () =>
                          _openDashboardTarget(context, AppTab.expenses),
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                    ),
                  );
                },
              ),
            if (monthlyPnlStream != null) ...[
              StreamBuilder<BranchMonthlyPnlSummary>(
                stream: monthlyPnlStream,
                initialData: _cachedMonthlyPnl,
                builder: (context, snap) {
                  final noBranches = effectiveBranchIds.isEmpty;
                  final data = snap.hasData ? snap.data : _cachedMonthlyPnl;
                  final isPnlLoading = !noBranches &&
                      snap.connectionState == ConnectionState.waiting &&
                      data == null;
                  final hasDoc = !noBranches && data != null && data.exists;
                  final unavailable = snap.hasError && !hasDoc;
                  final profit = data?.netProfit ?? 0.0;
                  return ValueListenableBuilder<int>(
                    valueListenable: _clockTick,
                    builder: (_, __, ___) => _safeKpiCard(
                      source: 'DashboardScreenLarge.kpi.netProfit',
                      title: 'Net Profit (MTD)',
                      icon: Icons.account_balance_wallet_outlined,
                      color: unavailable
                          ? Colors.grey
                          : (!hasDoc
                              ? Colors.blueGrey
                              : (profit >= 0 ? Colors.teal : Colors.red)),
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                      builder: () => _PremiumKpiCard(
                        title: 'Net Profit (MTD)',
                        value: unavailable
                            ? '--'
                            : (isPnlLoading
                                ? '...'
                                : (hasDoc
                                    ? CurrencyFormatter.format(profit)
                                    : '--')),
                        icon: Icons.account_balance_wallet_outlined,
                        color: unavailable
                            ? Colors.grey
                            : (!hasDoc
                                ? Colors.blueGrey
                                : (profit >= 0 ? Colors.teal : Colors.red)),
                        badge: unavailable
                            ? 'Unavailable'
                            : (noBranches
                                ? 'No branch'
                                : (!hasDoc
                                    ? 'Syncing'
                                    : DashboardSummaryService.formatFreshness(
                                        data.updatedAt))),
                        subtitle: noBranches
                            ? 'Select a branch to view rollup'
                            : (!hasDoc
                                ? 'Server rollup runs every 30m'
                                : 'After COGS + ${CurrencyFormatter.format(data.totalOperatingExpenses + data.totalLabourCost)} expenses'),
                        onTap: () =>
                            _openDashboardTarget(context, AppTab.reportFinance),
                        isDark: isDark,
                        cardBg: cardBg,
                        glassBorder: glassBorder,
                        premiumShadow: premiumShadow,
                      ),
                    ),
                  );
                },
              ),
              StreamBuilder<BranchMonthlyPnlSummary>(
                stream: monthlyPnlStream,
                initialData: _cachedMonthlyPnl,
                builder: (context, snap) {
                  final noBranches = effectiveBranchIds.isEmpty;
                  final data = snap.hasData ? snap.data : _cachedMonthlyPnl;
                  final isPnlLoading = !noBranches &&
                      snap.connectionState == ConnectionState.waiting &&
                          data == null;
                  final hasDoc = !noBranches && data != null && data.exists;
                  final unavailable = snap.hasError && !hasDoc;
                  final fcPct = data?.foodCostPct ?? 0.0;
                  final isHealthy = fcPct > 0 && fcPct <= 35;
                  final costTitle = '${strings.stock} Cost (MTD)';
                  return _safeKpiCard(
                    source: 'DashboardScreenLarge.kpi.foodCost',
                    title: costTitle,
                    icon: industry.isFood
                        ? Icons.restaurant_menu_outlined
                        : Icons.inventory_2_outlined,
                    color: (!hasDoc || isPnlLoading || unavailable)
                        ? Colors.blueGrey
                        : (isHealthy ? Colors.teal : Colors.orange),
                    isDark: isDark,
                    cardBg: cardBg,
                    glassBorder: glassBorder,
                    premiumShadow: premiumShadow,
                    builder: () => _PremiumKpiCard(
                      title: costTitle,
                      value: unavailable
                          ? '--'
                          : (isPnlLoading
                              ? '...'
                              : (hasDoc
                                  ? '${fcPct.toStringAsFixed(1)}%'
                                  : '--')),
                      icon: industry.isFood
                          ? Icons.restaurant_menu_outlined
                          : Icons.inventory_2_outlined,
                      color: (!hasDoc || isPnlLoading || unavailable)
                          ? Colors.blueGrey
                          : (isHealthy ? Colors.teal : Colors.orange),
                      badge: unavailable
                          ? 'Unavailable'
                          : (noBranches
                              ? 'No branch'
                              : (!hasDoc ? 'Syncing' : 'Cost of Goods')),
                      onTap: () =>
                          _openDashboardTarget(context, AppTab.reportFinance),
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                    ),
                  );
                },
              ),
            ],
          ];

          final operationsCards = <Widget>[
            if (includeOperationsLogistics &&
                liveSummaryStream != null &&
                (access.attendance ||
                    access.stockManagement ||
                    access.centralKitchen)) ...[
              if (access.attendance)
                StreamBuilder<BranchDashboardLiveSummary>(
                  stream: liveSummaryStream,
                  initialData: _cachedLiveSummary,
                  builder: (context, snap) {
                    final noBranches = effectiveBranchIds.isEmpty;
                    final summary = snap.hasData ? snap.data : _cachedLiveSummary;
                    final hasDoc =
                        !noBranches && summary != null && summary.exists;
                    final hasError = snap.hasError && !hasDoc;
                    final count = summary?.clockedInStaffCount ?? 0;
                    return _safeKpiCard(
                      source: 'DashboardScreenLarge.kpi.clockedInStaff',
                      title: 'Clocked-In Staff',
                      icon: Icons.badge_outlined,
                      color: Colors.indigo,
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                      builder: () => _PremiumKpiCard(
                        title: 'Clocked-In Staff',
                        value: (hasError || noBranches)
                            ? '--'
                            : (!hasDoc &&
                                    snap.connectionState ==
                                        ConnectionState.waiting
                                ? '...'
                                : count.toString()),
                        icon: Icons.badge_outlined,
                        color: Colors.indigo,
                        badge: hasError
                            ? 'Unavailable'
                            : (noBranches
                                ? 'No branch'
                                : (hasDoc
                                    ? 'On shift'
                                    : 'Syncing')),
                        onTap: () => _openClockedInStaff(context, userScope),
                        isDark: isDark,
                        cardBg: cardBg,
                        glassBorder: glassBorder,
                        premiumShadow: premiumShadow,
                      ),
                    );
                  },
                ),
              if (access.stockManagement)
                StreamBuilder<BranchDashboardLiveSummary>(
                  stream: liveSummaryStream,
                  initialData: _cachedLiveSummary,
                  builder: (context, snap) {
                    final noBranches = effectiveBranchIds.isEmpty;
                    final summary = snap.hasData ? snap.data : _cachedLiveSummary;
                    final hasDoc =
                        !noBranches && summary != null && summary.exists;
                    final hasError = snap.hasError && !hasDoc;
                    final count = summary?.lowStockAlertCount ?? 0;
                    final alertTitle = 'Low ${strings.inventoryItems} Alerts';
                    return _safeKpiCard(
                      source: 'DashboardScreenLarge.kpi.lowStockAlerts',
                      title: alertTitle,
                      icon: Icons.warning_amber_rounded,
                      color: count > 0 ? Colors.redAccent : Colors.grey,
                      isDark: isDark,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                      builder: () => _PremiumKpiCard(
                        title: alertTitle,
                        value: (hasError || noBranches)
                            ? '--'
                            : (!hasDoc &&
                                    snap.connectionState ==
                                        ConnectionState.waiting
                                ? '...'
                                : count.toString()),
                        icon: Icons.warning_amber_rounded,
                        color: count > 0 ? Colors.redAccent : Colors.grey,
                        badge: hasError
                            ? 'Unavailable'
                            : (noBranches
                                ? 'No branch'
                                : (!hasDoc
                                    ? 'Syncing'
                                    : (count > 0 ? 'Needs refill' : 'Stock OK'))),
                        onTap: () =>
                            _openDashboardTarget(context, AppTab.inventory),
                        isDark: isDark,
                        cardBg: cardBg,
                        glassBorder: glassBorder,
                        premiumShadow: premiumShadow,
                      ),
                    );
                  },
                ),
              if (access.centralKitchen)
                StreamBuilder<BranchDashboardLiveSummary>(
                  stream: liveSummaryStream,
                  initialData: _cachedLiveSummary,
                  builder: (context, snap) {
                    final noBranches = effectiveBranchIds.isEmpty;
                    final summary = snap.hasData ? snap.data : _cachedLiveSummary;
                    final hasDoc =
                        !noBranches && summary != null && summary.exists;
                    final hasError = snap.hasError && !hasDoc;
                    final fallbackScope =
                        DashboardSummaryService.scopeKey(effectiveBranchIds);
                    final fallbackFuture = (!noBranches &&
                            !hasDoc &&
                            _pendingTransfersFallbackScopeKey == fallbackScope)
                        ? _pendingTransfersCountFallback
                        : null;
                    Widget buildCard(int count, String badge) => _safeKpiCard(
                          source: 'DashboardScreenLarge.kpi.pendingTransfers',
                          title: 'Pending Transfers',
                          icon: Icons.factory_outlined,
                          color: Colors.brown,
                          isDark: isDark,
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                          builder: () => _PremiumKpiCard(
                            title: 'Pending Transfers',
                            value: (hasError || noBranches) ? '--' : count.toString(),
                            icon: Icons.factory_outlined,
                            color: Colors.brown,
                            badge: hasError
                                ? 'Unavailable'
                                : (noBranches ? 'No branch' : badge),
                            onTap: () => _openDashboardTarget(
                                context, AppTab.centralKitchen),
                            isDark: isDark,
                            cardBg: cardBg,
                            glassBorder: glassBorder,
                            premiumShadow: premiumShadow,
                          ),
                        );

                    if (noBranches) {
                      return buildCard(0, 'No branch');
                    }
                    if (hasDoc) {
                      return buildCard(
                        summary.pendingTransferCount,
                        summary.pendingTransferCount > 0
                            ? 'Action needed'
                            : 'All clear',
                      );
                    }
                    return FutureBuilder<int>(
                      future: fallbackFuture,
                      builder: (context, countSnap) {
                        final count = countSnap.data ?? 0;
                        return buildCard(
                          count,
                          countSnap.hasData
                              ? (count > 0 ? 'Action needed' : 'All clear')
                              : '...',
                        );
                      },
                    );
                  },
                ),
            ],
          ];

          final shouldMergeGroups = mergeGroups &&
              salesCards.isNotEmpty &&
              operationsCards.isNotEmpty;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (shouldMergeGroups) ...[
                _buildKpiGroupLabel(
                    '${windowLabel.toUpperCase()} SNAPSHOT', primary),
                _buildBalancedKpiGrid(
                  maxWidth: constraints.maxWidth,
                  cards: [...salesCards, ...operationsCards],
                  gap: gap,
                ),
                const SizedBox(height: 24),
              ] else ...[
                if (salesCards.isNotEmpty) ...[
                  _buildKpiGroupLabel('SALES & REVENUE', primary),
                  _buildBalancedKpiGrid(
                    maxWidth: constraints.maxWidth,
                    cards: salesCards,
                    gap: gap,
                  ),
                  const SizedBox(height: 24),
                ],
                if (operationsCards.isNotEmpty) ...[
                  _buildKpiGroupLabel('OPERATIONS & LOGISTICS', primary),
                  _buildBalancedKpiGrid(
                    maxWidth: constraints.maxWidth,
                    cards: operationsCards,
                    gap: gap,
                  ),
                ],
              ],
            ],
          );
        } catch (error, stack) {
          LargeScreenErrorState.logTechnical(
            'DashboardScreenLarge.kpi.layout',
            error,
            stack,
          );
          return _buildBalancedKpiGrid(
            maxWidth: constraints.maxWidth,
            gap: gap,
            cards: [
              _unavailableKpiCard(
                title: 'Dashboard Metrics',
                icon: Icons.dashboard_customize_outlined,
                color: Colors.orange,
                isDark: isDark,
                cardBg: cardBg,
                glassBorder: glassBorder,
                premiumShadow: premiumShadow,
              ),
            ],
          );
        }
      },
    );
  }

  Widget _buildKpiGroupLabel(String title, Color primary) {
    return Padding(
      padding: const EdgeInsets.only(left: 8, bottom: 12),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          color: primary.withValues(alpha: 0.6),
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  T _safeDashboardValue<T>(
    String source,
    T fallback,
    T Function() compute,
  ) {
    try {
      return compute();
    } catch (error, stack) {
      debugPrint('[DashboardSafeValue][$source] $error');
      debugPrint('[DashboardSafeValue][$source] $stack');
      return fallback;
    }
  }

  Widget _unavailableKpiCard({
    required String title,
    required IconData icon,
    required Color color,
    required bool isDark,
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
  }) {
    return _PremiumKpiCard(
      title: title,
      value: '--',
      icon: icon,
      color: color,
      badge: 'Unavailable',
      subtitle: 'This metric could not refresh',
      isDark: isDark,
      cardBg: cardBg,
      glassBorder: glassBorder,
      premiumShadow: premiumShadow,
    );
  }

  Widget _safeKpiCard({
    required String source,
    required String title,
    required IconData icon,
    required Color color,
    required bool isDark,
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
    required Widget Function() builder,
  }) {
    return LargeScreenSafeSection(
      source: source,
      title: '$title unavailable',
      message:
          'This metric could not refresh. The rest of the dashboard is still available.',
      compact: true,
      fallbackBuilder: (_, __) => _unavailableKpiCard(
        title: title,
        icon: icon,
        color: color,
        isDark: isDark,
        cardBg: cardBg,
        glassBorder: glassBorder,
        premiumShadow: premiumShadow,
      ),
      childBuilder: builder,
    );
  }

  Widget _buildBalancedKpiGrid({
    required double maxWidth,
    required List<Widget> cards,
    required double gap,
  }) {
    if (cards.isEmpty) return const SizedBox.shrink();

    final columns = _balancedKpiColumnCount(maxWidth, cards.length);
    final usableWidth = columns == 1 ? math.min(maxWidth, 380.0) : maxWidth;
    final cardWidth = columns == 1
        ? usableWidth
        : (usableWidth - gap * (columns - 1)) / columns;

    final remainder = cards.length % columns;
    final fillers = (columns > 1 && remainder > 0) ? columns - remainder : 0;
    final paddedCards = [
      ...cards,
      for (int i = 0; i < fillers; i++) SizedBox(width: cardWidth),
    ];

    return Wrap(
      spacing: gap,
      runSpacing: gap,
      children: paddedCards
          .map((card) => SizedBox(width: cardWidth, child: card))
          .toList(),
    );
  }

  int _balancedKpiColumnCount(double maxWidth, int count) {
    if (count <= 1) return 1;
    if (count <= 4) {
      if (maxWidth >= ResponsiveHelper.desktopWidthBreakpoint) return count;
      if (maxWidth >= ResponsiveHelper.phoneWidthBreakpoint) return 2;
      return 1;
    }
    if (maxWidth >= ResponsiveHelper.desktopWidthBreakpoint) return math.min(5, count);
    if (maxWidth >= ResponsiveHelper.phoneWidthBreakpoint) return math.min(3, count);
    return math.min(2, count);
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
      _DashboardOrderState orderState,
      {DashboardStatsModel? stats}) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      padding: EdgeInsets.all(
        ResponsiveHelper.isCompactWithinLarge(context) ? 18 : 32,
      ),
      child: Builder(
        builder: (context) {
          final docs = orderState.docs;
          final dateWindow = _dateWindow(_selectedDateRange);
          final orderLimit = _ordersStreamLimitForRange(_selectedDateRange);
          final isTruncated = docs.length >= orderLimit;
          final hourlyData = <_HourlyOrderData>[];
          var totalRevenue = 0.0;
          var totalOrders = 0;
          var totalOrdersLabel = 'paid orders';
          final hourlyCount = <int, int>{};
          final hourlyRevenue = <int, double>{};

          final hasStatsData = stats != null &&
              !orderState.hasError &&
              (stats.orderCount > 0 || (!orderState.isLoading && docs.isEmpty));
          if (orderState.isLoading && !hasStatsData) {
            return const QoreChartSkeleton(height: 310);
          }
          if (hasStatsData) {
            totalOrders = stats.orderCount;
            totalOrdersLabel = 'orders';
            totalRevenue = stats.totalRevenue;
            for (final h in stats.hourlyData) {
              final hourInt =
                  (int.tryParse(h.hour.split(':').first.trim()) ?? 0)
                      .clamp(0, 23);
              hourlyRevenue[hourInt] = (hourlyRevenue[hourInt] ?? 0) + h.revenue;
              hourlyCount[hourInt] = (hourlyCount[hourInt] ?? 0) + h.orderCount;
            }
          } else if (!orderState.hasError && !orderState.isLoading) {
            final revenueDocs = docs
                .where((doc) => AppConstants.isRevenueOrder(doc.data()))
                .toList();
            totalOrders = revenueDocs.length;
            totalOrdersLabel = 'paid orders';
            totalRevenue = _safeRevenue(docs);
            for (final doc in revenueDocs) {
              final data = doc.data();
              final timestamp =
                  _dateValue(data['timestamp'] ?? data['createdAt']);
              if (timestamp != null) {
                final qatarTime = TimeUtils.getRestaurantTime(timestamp);
                final hour = qatarTime.hour;
                final amount = OrderService.orderRevenueAmount(data);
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

          final compactChart = ResponsiveHelper.isCompactWithinLarge(context);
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
                            fontSize: compactChart ? 17.5 : 20,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.5,
                            color: Theme.of(context).textTheme.bodyLarge?.color,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Revenue flow for ${_dateWindow(_selectedDateRange).label}.',
                          style: TextStyle(
                            fontSize: compactChart ? 13 : 14,
                            color: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.color
                                ?.withValues(alpha: 0.6),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          orderState.hasError
                              ? '--'
                              : (orderState.isLoading && !hasStatsData
                                  ? '...'
                                  : CurrencyFormatter.format(totalRevenue)),
                          style: TextStyle(
                            fontSize: compactChart ? 22 : 28,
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
                            Flexible(
                              child: Text(
                                orderState.hasError
                                    ? 'Orders unavailable'
                                    : '$totalOrders $totalOrdersLabel (${dateWindow.shortLabel})',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: compactChart ? 12 : 13,
                                  fontWeight: FontWeight.bold,
                                  color: totalOrders > 0 ? primary : Colors.grey,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (isTruncated && !hasStatsData) ...[
                          const SizedBox(height: 8),
                          _DashboardInlineNotice(
                            text:
                                'Showing latest $orderLimit orders. Open Reports for full totals.',
                            color: Colors.amber.shade800,
                          ),
                        ],
                        if (orderState.hasError) ...[
                          const SizedBox(height: 8),
                          _DashboardInlineNotice(
                            text: 'Order flow could not refresh.',
                            color: Colors.orange,
                          ),
                        ],
                        if (totalOrders > 0 && peakHourCount > 0) ...[
                          SizedBox(height: compactChart ? 8 : 12),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.orange.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                  color: Colors.orange.withValues(alpha: 0.3)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.local_fire_department_rounded,
                                    size: 14, color: Colors.orange[800]),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'Peak: ${peakHour.toString().padLeft(2, '0')}:00 - ${((peakHour + 1) % 24).toString().padLeft(2, '0')}:00 (${peakPercentage.toStringAsFixed(1)}%)',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.orange[800],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              SizedBox(height: compactChart ? 18 : 32),
              SizedBox(
                height: compactChart ? 190 : 240,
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
                    format: 'point.x\n${CurrencyFormatter.defaultSymbol.trim()} point.y',
                  ),
                  series: <CartesianSeries>[
                    SplineAreaSeries<_HourlyOrderData, String>(
                      dataSource: hourlyData,
                      xValueMapper: (data, _) => data.hour,
                      yValueMapper: (data, _) => data.revenue,
                      splineType: SplineType.monotonic,
                      color: primary.withValues(alpha: 0.4),
                      borderColor: primary,
                      borderWidth: 3,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          primary.withValues(alpha: 0.3),
                          primary.withValues(alpha: 0.0),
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
    return SafeFirestoreValue.timestamp(value);
  }

  double _doubleValue(dynamic value) {
    return SafeFirestoreValue.number(value);
  }

  _DashboardDateWindow _dateWindow(_DashboardDateRange range) {
    final todayStart = TimeUtils.getBusinessStartDateTime();
    final todayEnd = todayStart.add(const Duration(hours: 24));
    switch (range) {
      case _DashboardDateRange.today:
        return _DashboardDateWindow(
          start: todayStart,
          end: todayEnd,
          label: 'Today',
          shortLabel: 'Today',
        );
      case _DashboardDateRange.yesterday:
        return _DashboardDateWindow(
          start: todayStart.subtract(const Duration(days: 1)),
          end: todayStart,
          label: 'Yesterday',
          shortLabel: 'Yesterday',
        );
      case _DashboardDateRange.sevenDays:
        return _DashboardDateWindow(
          start: todayStart.subtract(const Duration(days: 6)),
          end: todayEnd,
          label: 'Last 7 Days',
          shortLabel: '7 Days',
        );
      case _DashboardDateRange.month:
        final monthStart = TimeUtils.restaurantDateTime(
          todayStart.year,
          todayStart.month,
          1,
          todayStart.hour,
        );
        return _DashboardDateWindow(
          start: monthStart,
          end: todayEnd,
          label: DateFormat('MMMM yyyy').format(todayStart),
          shortLabel: 'Month',
        );
    }
  }

  String _dateRangeChipLabel(_DashboardDateRange range) {
    switch (range) {
      case _DashboardDateRange.today:
        return 'Today';
      case _DashboardDateRange.yesterday:
        return 'Yesterday';
      case _DashboardDateRange.sevenDays:
        return '7 Days';
      case _DashboardDateRange.month:
        return 'Month';
    }
  }

  bool _isWithin(DateTime value, _DashboardDateWindow window) {
    return !value.isBefore(window.start) && value.isBefore(window.end);
  }

  String _normalizedOrderStatus(Map<String, dynamic> data) {
    return AppConstants.normalizeStatus(
      (data['status'] ?? data['orderStatus'] ?? '').toString(),
    ).toLowerCase().trim().replaceAll('-', '_').replaceAll(' ', '_');
  }

  bool _isActiveOrderStatus(Map<String, dynamic> data) {
    const inactive = {
      'cancelled',
      'canceled',
      'refunded',
      'voided',
      'rejected',
      'paid',
      'collected',
      'completed',
      'delivered',
      'closed',
    };
    return !inactive.contains(_normalizedOrderStatus(data));
  }

  bool _isDeliveredAggregatorStatus(Map<String, dynamic> data) {
    const delivered = {
      'delivered',
      'completed',
      'paid',
      'collected',
      'closed',
      'settled',
    };
    return delivered.contains(_normalizedOrderStatus(data));
  }

  int _delayedOrderCount(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    final now = TimeUtils.nowQatar();
    return docs.where((doc) {
      final data = doc.data();
      if (!_isActiveOrderStatus(data)) return false;
      final created = _dateValue(data['timestamp'] ?? data['createdAt']);
      if (created == null) return false;
      return now.difference(created).inMinutes >= 30;
    }).length;
  }

  int _takeawayOrderCount(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    return docs.where((doc) {
      final data = doc.data();
      return AppConstants.normalizeOrderType(
            (data['Order_type'] ?? data['orderType'] ?? '').toString(),
          ) ==
          AppConstants.orderTypeTakeaway;
    }).length;
  }

  int _walkInOrderCount(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    List<AggregatorConfig> configs,
  ) {
    return docs.where((doc) {
      final data = doc.data();
      if (AggregatorService.isAggregatorOrderData(data, configs: configs)) {
        return false;
      }
      final type = AppConstants.normalizeOrderType(
        (data['Order_type'] ?? data['orderType']).toString(),
      );
      final source = AggregatorService.normalizeSource(
        data['orderSource'] ?? data['source'] ?? data['Order_source'],
      );
      return type == AppConstants.orderTypeDineIn ||
          source == AppConstants.orderSourcePos;
    }).length;
  }

  int _onlineOrderCount(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    List<AggregatorConfig> configs,
  ) {
    return docs.where((doc) {
      final data = doc.data();
      final type = AppConstants.normalizeOrderType(
        (data['Order_type'] ?? data['orderType']).toString(),
      );
      if (type == AppConstants.orderTypeDineIn ||
          type == AppConstants.orderTypeTakeaway) {
        return false;
      }
      if (AggregatorService.isAggregatorOrderData(data, configs: configs)) {
        return false;
      }
      final source = AggregatorService.normalizeSource(
        data['orderSource'] ??
            data['source'] ??
            data['Order_source'] ??
            data['platform'] ??
            data['channel'],
      );
      return {
        AppConstants.orderSourceWebsite,
        AppConstants.orderSourceApp,
        AppConstants.orderSourceQr,
        'online',
        'web',
      }.contains(source);
    }).length;
  }

  String _bestSellerLabelCached(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    final firstId = docs.isEmpty ? '' : docs.first.id;
    if (_cachedBestSeller != null &&
        _cachedBestSellerDocCount == docs.length &&
        _cachedBestSellerFirstId == firstId) {
      return _cachedBestSeller!;
    }
    _cachedBestSellerDocCount = docs.length;
    _cachedBestSellerFirstId = firstId;
    _cachedBestSeller = _bestSellerLabel(docs);
    return _cachedBestSeller!;
  }

  String _bestSellerLabel(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    final quantities = <String, double>{};
    for (final doc in docs) {
      final data = doc.data();
      if (!AppConstants.isRevenueOrder(data)) continue;
      final rawItems = data['items'] ?? data['orderItems'] ?? data['cartItems'];
      if (rawItems is! Iterable) continue;
      for (final rawItem in rawItems) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        final name = (item['name'] ??
                item['itemName'] ??
                item['menuItemName'] ??
                item['dishName'] ??
                item['title'])
            ?.toString()
            .trim();
        if (name == null || name.isEmpty) continue;
        final qty = _doubleValue(item['quantity'] ?? item['qty'] ?? 1);
        quantities[name] = (quantities[name] ?? 0) + (qty <= 0 ? 1 : qty);
      }
    }
    if (quantities.isEmpty) return 'No sales';
    final entry = quantities.entries.reduce(
      (a, b) => a.value >= b.value ? a : b,
    );
    final qty = entry.value % 1 == 0
        ? entry.value.toInt().toString()
        : entry.value.toStringAsFixed(1);
    return '${entry.key} x$qty';
  }

  double _expenseShareFactor(Map<String, dynamic> data) {
    final raw = data['branchIds'];
    if (raw is! Iterable) return 1.0;
    final unique = raw
        .map((b) => b.toString().trim())
        .where((b) => b.isNotEmpty && b.toLowerCase() != 'all')
        .toSet();
    return unique.length > 1 ? 1.0 / unique.length : 1.0;
  }

  double _expenseTotalForWindow(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    _DashboardDateWindow window,
  ) {
    var total = 0.0;
    for (final doc in docs) {
      try {
        final expense = ExpenseModel.fromFirestore(doc);
        if (ExpenseService.isCancelledOrVoided(expense)) continue;
        final share = _expenseShareFactor(doc.data());
        final payments = expense.paymentHistory;
        final hasPaymentHistory = payments.isNotEmpty;
        if (hasPaymentHistory) {
          for (final payment in payments) {
            if (_isWithin(payment.paidAt, window)) {
              total += payment.amount * share;
            }
          }
        } else if (expense.isRecurring) {
          final startedBeforeEnd = expense.startDate.isBefore(window.end);
          final notEndedBeforeStart = expense.endDate == null ||
              !expense.endDate!.isBefore(window.start);
          if (startedBeforeEnd && notEndedBeforeStart) {
            total += expense.amount * share;
          }
        } else if (_isWithin(expense.startDate, window)) {
          total += expense.amount * share;
        }
      } catch (error) {
        debugPrint('Dashboard expense calculation skipped bad row: $error');
      }
    }
    return total;
  }

  _AggregatorDashboardSummary _buildAggregatorSummary(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    List<AggregatorConfig> configs,
  ) {
    final countByKey = <String, int>{};
    final activeByKey = <String, int>{};
    final deliveredByKey = <String, int>{};
    final grossByKey = <String, double>{};
    final deductionByKey = <String, double>{};
    final ownRiderByKey = <String, double>{};
    final netByKey = <String, double>{};
    final namesByKey = <String, String>{};

    for (final doc in docs) {
      try {
        final data = doc.data();
        final charge = AggregatorService.calculateOrderCharge(
          data,
          configs: configs,
        );
        if (!charge.isAggregator) continue;
        final key = AggregatorService.normalizeSource(
          charge.sourceKey.isNotEmpty ? charge.sourceKey : charge.displayName,
        );
        if (key.isEmpty) continue;
        namesByKey[key] = charge.displayName;
        countByKey[key] = (countByKey[key] ?? 0) + 1;
        if (_isActiveOrderStatus(data)) {
          activeByKey[key] = (activeByKey[key] ?? 0) + 1;
        }
        if (_isDeliveredAggregatorStatus(data)) {
          deliveredByKey[key] = (deliveredByKey[key] ?? 0) + 1;
        }
        if (AppConstants.isRevenueOrder(data)) {
          final gross = charge.grossOrderAmount;
          final rawRef = data['refundAmount'] ?? data['refundedAmount'];
          final refund = rawRef is num && rawRef.isFinite
              ? rawRef.toDouble().clamp(0.0, gross)
              : (double.tryParse(rawRef?.toString() ?? '')?.clamp(0.0, gross) ??
                  0.0);
          final scale = (refund > 0 && gross > 0) ? ((gross - refund) / gross) : 1.0;
          grossByKey[key] = (grossByKey[key] ?? 0) + (gross * scale);
          deductionByKey[key] =
              (deductionByKey[key] ?? 0) + (charge.totalAggregatorDeduction * scale);
          ownRiderByKey[key] = (ownRiderByKey[key] ?? 0) + charge.ownRiderCost;
          netByKey[key] =
              (netByKey[key] ?? 0) + (charge.netReceivableFromAggregator * scale);
        }
      } catch (error, stack) {
        debugPrint(
          '[DashboardAggregatorSummary] skipped malformed order ${doc.id}: $error',
        );
        debugPrint('[DashboardAggregatorSummary] $stack');
      }
    }

    final keys = _orderedAggregatorKeys(countByKey.keys.toSet(), configs);
    final companies = keys.map((key) {
      return _AggregatorCompanySummary(
        sourceKey: key,
        name: namesByKey[key] ??
            AggregatorService.displayNameForSource(key, configs: configs),
        totalOrders: countByKey[key] ?? 0,
        activeOrders: activeByKey[key] ?? 0,
        deliveredOrders: deliveredByKey[key] ?? 0,
        grossSales: grossByKey[key] ?? 0,
        deductions: deductionByKey[key] ?? 0,
        ownRiderCost: ownRiderByKey[key] ?? 0,
        netReceivable: netByKey[key] ?? 0,
      );
    }).toList();

    return _AggregatorDashboardSummary(
      totalOrders:
          companies.fold<int>(0, (total, item) => total + item.totalOrders),
      activeOrders:
          companies.fold<int>(0, (total, item) => total + item.activeOrders),
      deliveredOrders:
          companies.fold<int>(0, (total, item) => total + item.deliveredOrders),
      grossSales:
          companies.fold<double>(0, (total, item) => total + item.grossSales),
      deductions:
          companies.fold<double>(0, (total, item) => total + item.deductions),
      netReceivable: companies.fold<double>(
          0, (total, item) => total + item.netReceivable),
      companies: companies,
    );
  }

  List<String> _orderedAggregatorKeys(
    Set<String> keys,
    List<AggregatorConfig> configs,
  ) {
    final activeConfigKeys = configs
        .where((config) => config.isActive)
        .map((config) => AggregatorService.normalizeSource(config.sourceKey))
        .where((key) => key.isNotEmpty)
        .toList();
    final ordered = <String>[];
    for (final key in activeConfigKeys) {
      if (keys.contains(key) && !ordered.contains(key)) ordered.add(key);
    }
    final remaining = keys.where((key) => !ordered.contains(key)).toList()..sort();
    return [...ordered, ...remaining];
  }

  Widget _buildAggregatorDashboardSection(
    BuildContext context,
    Color primary,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    _DashboardOrderState orderState,
    List<AggregatorConfig> aggregatorConfigs, {
    _AggregatorDashboardSummary? precomputedSummary,
  }) {
    final summary = precomputedSummary ??
        _buildAggregatorSummary(orderState.docs, aggregatorConfigs);
    final windowLabel = _dateWindow(_selectedDateRange).shortLabel;

    if (orderState.isLoading) {
      return _buildDashboardLoadingCard(primary, cardBg, glassBorder,
          premiumShadow, 'Loading aggregator performance...');
    }

    if (orderState.hasError) {
      return _buildDashboardMessageCard(
        context,
        icon: Icons.cloud_off_rounded,
        title: 'Aggregator data could not refresh',
        message: 'Please check the connection and try again.',
        color: Colors.orange,
        cardBg: cardBg,
        glassBorder: glassBorder,
        premiumShadow: premiumShadow,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeaderWithDateFilter(
          context,
          title: 'Aggregator Performance',
          primary: primary,
          compact: ResponsiveHelper.isCompactWithinLarge(context),
        ),
        const SizedBox(height: 14),
        LargeKpiGrid(
          metrics: [
            LargeKpiMetric(
              label: 'Active Orders',
              value: summary.activeOrders.toString(),
              icon: Icons.pending_actions_rounded,
              color: Colors.orange,
              trend: windowLabel,
              progress: summary.totalOrders <= 0
                  ? 0.08
                  : (summary.activeOrders / summary.totalOrders)
                      .clamp(0.08, 1.0)
                      .toDouble(),
            ),
            LargeKpiMetric(
              label: 'Delivered Orders',
              value: summary.deliveredOrders.toString(),
              icon: Icons.verified_rounded,
              color: Colors.green,
              trend: windowLabel,
              progress: summary.totalOrders <= 0
                  ? 0.08
                  : (summary.deliveredOrders / summary.totalOrders)
                      .clamp(0.08, 1.0)
                      .toDouble(),
            ),
            LargeKpiMetric(
              label: 'Gross Sales',
              value: CurrencyFormatter.format(summary.grossSales),
              icon: Icons.payments_rounded,
              color: primary,
              trend: '${summary.totalOrders} orders',
              progress: summary.grossSales > 0 ? 1 : 0.08,
            ),
            LargeKpiMetric(
              label: 'Commission',
              value: CurrencyFormatter.format(summary.deductions),
              icon: Icons.percent_rounded,
              color: Colors.redAccent,
              trend: 'Deductions',
              progress: summary.grossSales <= 0
                  ? 0.08
                  : (summary.deductions / summary.grossSales)
                      .clamp(0.08, 1.0)
                      .toDouble(),
            ),
            LargeKpiMetric(
              label: 'Net Receivable',
              value: CurrencyFormatter.format(summary.netReceivable),
              icon: Icons.account_balance_wallet_rounded,
              color: Colors.teal,
              trend: 'After fees',
              progress: summary.grossSales <= 0
                  ? 0.08
                  : (summary.netReceivable / summary.grossSales)
                      .clamp(0.08, 1.0)
                      .toDouble(),
            ),
          ],
          cardBg: cardBg,
          glassBorder: glassBorder,
          premiumShadow: premiumShadow,
          appTextVariant: Theme.of(context).hintColor,
          appText: Theme.of(context).textTheme.bodyLarge?.color ??
              (isDark ? Colors.white : Colors.black87),
        ),
        const SizedBox(height: 22),
        if (summary.companies.isEmpty)
          _buildDashboardMessageCard(
            context,
            icon: Icons.storefront_outlined,
            title: 'No aggregator orders in this range',
            message:
                'Aggregator orders will appear here company-wise when they are received.',
            color: primary,
            cardBg: cardBg,
            glassBorder: glassBorder,
            premiumShadow: premiumShadow,
          )
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 860;
              final columns = compact ? 1 : 2;
              final gap = compact ? 14.0 : 16.0;
              final cardWidth =
                  (constraints.maxWidth - (gap * (columns - 1))) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: summary.companies
                    .map(
                      (company) => SizedBox(
                        width: cardWidth,
                        child: _buildAggregatorCompanyCard(
                          context,
                          company,
                          primary,
                          isDark,
                          cardBg,
                          glassBorder,
                          premiumShadow,
                        ),
                      ),
                    )
                    .toList(),
              );
            },
          ),
      ],
    );
  }

  Widget _buildAggregatorCompanyCard(
    BuildContext context,
    _AggregatorCompanySummary company,
    Color primary,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    final color = _aggregatorColor(company.sourceKey, primary);
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      padding: EdgeInsets.all(compact ? 16 : 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                height: compact ? 38 : 44,
                width: compact ? 38 : 44,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.storefront_rounded,
                    color: color, size: compact ? 20 : 22),
              ),
              SizedBox(width: compact ? 10 : 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      company.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Theme.of(context).textTheme.bodyLarge?.color,
                        fontSize: compact ? 16 : 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      company.sourceKey.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.color
                            ?.withValues(alpha: 0.56),
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: color.withValues(alpha: 0.2)),
                ),
                child: Text(
                  '${company.totalOrders} orders',
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 14 : 20),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              _buildAggregatorMiniMetric(
                  'Active', company.activeOrders.toString(), color, isDark),
              _buildAggregatorMiniMetric('Delivered',
                  company.deliveredOrders.toString(), Colors.green, isDark),
              _buildAggregatorMiniMetric(
                  'Gross',
                  CurrencyFormatter.format(company.grossSales),
                  primary,
                  isDark),
              _buildAggregatorMiniMetric(
                  'Commission',
                  CurrencyFormatter.format(company.deductions),
                  Colors.red,
                  isDark),
              _buildAggregatorMiniMetric(
                  'Rider Cost',
                  CurrencyFormatter.format(company.ownRiderCost),
                  Colors.orange,
                  isDark),
              _buildAggregatorMiniMetric(
                  'Net',
                  CurrencyFormatter.format(company.netReceivable),
                  Colors.teal,
                  isDark),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAggregatorMiniMetric(
    String label,
    String value,
    Color color,
    bool isDark,
  ) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 118, maxWidth: 180),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.16 : 0.08),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.18)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isDark ? Colors.white : Colors.black87,
                fontSize: 14,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Color _aggregatorColor(String sourceKey, Color fallback) {
    switch (AggregatorService.normalizeSource(sourceKey)) {
      case 'sendit':
        return const Color(0xFF2563EB);
      case 'talabat':
        return const Color(0xFFFF5A1F);
      case 'snoonu':
        return const Color(0xFF7C3AED);
      case 'rafeeq':
        return const Color(0xFF0891B2);
      case 'keeta':
        return const Color(0xFF16A34A);
      default:
        const palette = [
          Color(0xFF6366F1),
          Color(0xFFF59E0B),
          Color(0xFF10B981),
          Color(0xFF8B5CF6),
          Color(0xFFEC4899),
          Color(0xFF14B8A6),
        ];
        return palette[sourceKey.hashCode.abs() % palette.length];
    }
  }

  Widget _buildGroupedOrdersActivity(
    BuildContext context,
    Color primary,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    _DashboardOrderState orderState,
    List<AggregatorConfig> configs,
  ) {
    final groups = _buildOrderTypeGroups(orderState.docs, configs);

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
            return const Padding(
              padding: EdgeInsets.all(20),
              child: QoreListCardSkeleton(count: 4, padding: EdgeInsets.zero),
            );
          }

          if (orderState.hasError) {
            return _buildDashboardMessageCard(
              context,
              icon: Icons.cloud_off_rounded,
              title: 'Orders could not refresh',
              message: 'Please check the connection and try again.',
              color: Colors.orange,
              cardBg: Colors.transparent,
              glassBorder: Colors.transparent,
              premiumShadow: const [],
              innerOnly: true,
            );
          }

          if (groups.isEmpty) {
            return _buildDashboardMessageCard(
              context,
              icon: Icons.receipt_long_outlined,
              title: 'No orders in this range',
              message: 'Order activity will group here by type.',
              color: primary,
              cardBg: Colors.transparent,
              glassBorder: Colors.transparent,
              premiumShadow: const [],
              innerOnly: true,
            );
          }

          return Column(
            children: [
              for (int index = 0; index < groups.length; index++)
                _buildOrderTypeGroupSection(
                  context,
                  groups[index],
                  primary,
                  isDark,
                  glassBorder,
                  showTopBorder: index > 0,
                ),
              Container(
                decoration: BoxDecoration(
                  color: isDark
                      ? primary.withValues(alpha: 0.03)
                      : const Color(0xFFF9FAFB),
                  border: Border(top: BorderSide(color: glassBorder)),
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Text(
                        'Showing 5 per group · ${orderState.docs.length} orders total',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.color
                              ?.withValues(alpha: 0.65),
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () =>
                          _openDashboardTarget(context, AppTab.orders),
                      icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                      label: const Text('View All',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      style: TextButton.styleFrom(foregroundColor: primary),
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

  Widget _buildOrderTypeGroupSection(
    BuildContext context,
    _OrderTypeGroup group,
    Color primary,
    bool isDark,
    Color glassBorder, {
    required bool showTopBorder,
  }) {
    final total = group.orders.fold<double>(
      0,
      (amount, doc) => AppConstants.isRevenueOrder(doc.data())
          ? amount + OrderService.orderRevenueAmount(doc.data())
          : amount,
    );
    final visibleRows = group.orders.take(5).toList();
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      decoration: BoxDecoration(
        border:
            showTopBorder ? Border(top: BorderSide(color: glassBorder)) : null,
      ),
      child: Column(
        children: [
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 16 : 22,
              vertical: compact ? 12 : 16,
            ),
            color: group.color.withValues(alpha: isDark ? 0.12 : 0.06),
            child: Row(
              children: [
                Container(
                  height: 34,
                  width: 34,
                  decoration: BoxDecoration(
                    color: group.color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(group.icon, color: group.color, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    group.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Theme.of(context).textTheme.bodyLarge?.color,
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                Text(
                  '${group.orders.length} orders',
                  style: TextStyle(
                    color: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.color
                        ?.withValues(alpha: 0.7),
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(width: 14),
                Text(
                  CurrencyFormatter.format(total),
                  style: TextStyle(
                    color: group.color,
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
          ),
          ...visibleRows.map(
            (doc) => _buildOrderRow(context, doc, primary, isDark, glassBorder),
          ),
        ],
      ),
    );
  }

  List<_OrderTypeGroup> _buildOrderTypeGroups(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    List<AggregatorConfig> configs,
  ) {
    final grouped =
        <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
    final meta = <String, _OrderTypeGroup>{};

    void addGroup(
      String key,
      String title,
      IconData icon,
      Color color,
      QueryDocumentSnapshot<Map<String, dynamic>> doc,
    ) {
      grouped.putIfAbsent(key, () => []).add(doc);
      meta.putIfAbsent(
        key,
        () => _OrderTypeGroup(
          title: title,
          icon: icon,
          color: color,
          orders: const [],
        ),
      );
    }

    for (final doc in docs) {
      final data = doc.data();
      if (AggregatorService.isAggregatorOrderData(data, configs: configs)) {
        final charge = AggregatorService.calculateOrderCharge(
          data,
          configs: configs,
        );
        final key =
            'aggregator_${AggregatorService.normalizeSource(charge.sourceKey)}';
        addGroup(
          key,
          '${charge.displayName} Orders',
          Icons.storefront_rounded,
          _aggregatorColor(charge.sourceKey, const Color(0xFF7C3AED)),
          doc,
        );
        continue;
      }

      final type = AppConstants.normalizeOrderType(
        (data['Order_type'] ?? data['orderType'] ?? data['type'] ?? '').toString(),
      );
      final source = AggregatorService.normalizeSource(
        data['orderSource'] ??
            data['source'] ??
            data['Order_source'] ??
            data['platform'] ??
            data['channel'],
      );
      if (type == AppConstants.orderTypeDineIn) {
        addGroup('dine_in', 'Dine-in Orders', Icons.table_bar_rounded,
            Colors.teal, doc);
      } else if (type == AppConstants.orderTypeTakeaway) {
        addGroup('takeaway', 'Takeaway Orders', Icons.takeout_dining_rounded,
            Colors.deepOrange, doc);
      } else if (type == AppConstants.orderTypePickup) {
        addGroup('pickup', 'Pickup Orders', Icons.shopping_bag_rounded,
            Colors.blue, doc);
      } else if (type == AppConstants.orderTypeDelivery ||
          {
            AppConstants.orderSourceWebsite,
            AppConstants.orderSourceApp,
            AppConstants.orderSourceQr,
            'online',
            'web',
          }.contains(source)) {
        addGroup('delivery_online', 'Delivery / Online Orders',
            Icons.language_rounded, Colors.indigo, doc);
      } else {
        addGroup('other', 'Other Orders', Icons.receipt_long_rounded,
            Colors.blueGrey, doc);
      }
    }

    final orderedKeys = [
      'dine_in',
      'takeaway',
      'pickup',
      'delivery_online',
      ...(grouped.keys.where((key) => key.startsWith('aggregator_')).toList()
        ..sort()),
      'other',
    ];

    return orderedKeys
        .where((key) => grouped[key]?.isNotEmpty == true)
        .map((key) {
      final base = meta[key]!;
      return _OrderTypeGroup(
        title: base.title,
        icon: base.icon,
        color: base.color,
        orders: grouped[key]!,
      );
    }).toList();
  }

  Widget _buildDashboardLoadingCard(
    Color primary,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    String message,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation(primary),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  message,
                  style: TextStyle(
                    color: primary,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          const QoreKpiGridSkeleton(count: 4, cardHeight: 92),
          const SizedBox(height: 16),
          const QoreTableSkeleton(rows: 4, columns: 4),
        ],
      ),
    );
  }

  Widget _buildDashboardMessageCard(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String message,
    required Color color,
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
    bool innerOnly = false,
  }) {
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    final content = Padding(
      padding: EdgeInsets.all(compact ? 24 : 48),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: color),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context).textTheme.bodyLarge?.color,
                fontSize: 15,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.color
                    ?.withValues(alpha: 0.65),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );

    if (innerOnly) return content;
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: content,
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
    final rawCustomer = SafeFirestoreValue.text(data['customerName']);
    final customer = rawCustomer.isEmpty ? 'Guest' : rawCustomer;
    final rawStatus =
        SafeFirestoreValue.text(data['status'] ?? data['orderStatus']);
    final status = rawStatus.isEmpty ? 'pending' : rawStatus;
    final rawOrderType = SafeFirestoreValue.text(data['Order_type'] ?? data['orderType']);
    final orderType = rawOrderType.isEmpty ? 'delivery' : rawOrderType;
    final amount = OrderService.orderRevenueAmount(data);

    final statusColor = _getStatusColor(status, orderType: orderType);
    final typeIcon = _getOrderTypeIcon(orderType);

    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: glassBorder, width: 1)),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _openDashboardTarget(context, AppTab.orders),
          hoverColor: primary.withValues(alpha: 0.05),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 16 : 24,
              vertical: compact ? 12 : 16,
            ),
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
                          color: primary.withValues(alpha: 0.1),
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
                                    ?.withValues(alpha: 0.7),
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
                              ?.withValues(alpha: 0.6)),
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
                        color: statusColor.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        AppConstants.getStatusDisplayText(status, orderType: orderType).toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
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
                            ?.withValues(alpha: 0.6),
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

  Color _getStatusColor(String status, {String? orderType}) {
    final statusLower = status.toLowerCase();
    if (statusLower == 'needs_rider_assignment' &&
        orderType != null &&
        !AppConstants.isDeliveryOrder(orderType)) {
      return Colors.teal;
    }
    switch (statusLower) {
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
          Flexible(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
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
    try {
      return _buildCard(
        context,
        value: value,
        trend: badge ?? subtitle ?? 'Live',
        tooltip: subtitle,
        onTap: onTap,
      );
    } catch (error, stack) {
      debugPrint('[DashboardKpiCard][$title] $error');
      debugPrint('[DashboardKpiCard][$title] $stack');
      return _buildCard(
        context,
        value: '--',
        trend: 'Unavailable',
        tooltip: 'This metric could not refresh',
      );
    }
  }

  Widget _buildCard(
    BuildContext context, {
    required String value,
    required String trend,
    String? tooltip,
    VoidCallback? onTap,
  }) {
    final compact = MediaQuery.sizeOf(context).width < 1120;
    if (value == '...') {
      return QoreShimmer(
        child: Container(
          height: compact ? 102 : 114,
          padding: EdgeInsets.all(compact ? 14 : 18),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: glassBorder),
            boxShadow: premiumShadow,
          ),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: QoreSkeletonBox(width: 96, height: 12, radius: 6),
                  ),
                  SizedBox(width: 8),
                  QoreSkeletonBox(width: 30, height: 30, radius: 9),
                ],
              ),
              QoreSkeletonBox(width: 118, height: 22, radius: 7),
              QoreSkeletonBox(width: 72, height: 10, radius: 5),
            ],
          ),
        ),
      );
    }

    final metric = LargeKpiMetric(
      label: title,
      value: value,
      trend: trend,
      icon: icon,
      color: color,
      progress: value == '--' || value == '...' ? 0 : 1,
      onTap: onTap,
      tooltip: tooltip,
    );

    final theme = Theme.of(context);
    return LargeKpiCard(
      metric: metric,
      compact: compact,
      cardBg: cardBg,
      glassBorder: glassBorder,
      premiumShadow: premiumShadow,
      appTextVariant: theme.hintColor,
      appText: theme.textTheme.bodyLarge?.color ??
          (isDark ? Colors.white : Colors.black87),
    );
  }
}
