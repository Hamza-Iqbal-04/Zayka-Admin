import 'dart:io';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';
import 'package:syncfusion_flutter_charts/charts.dart';
import 'package:excel/excel.dart' as excel_lib;
import 'package:path_provider/path_provider.dart';
import 'package:open_file/open_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:csv/csv.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/spreadsheet_security.dart';
import '../large/analytics_screen_large.dart';
import '../../services/analytics/analytics_pdf_service.dart';
import '../../services/analytics/profit_loss_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/inventory/inventory_service.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../services/ingredients/recipe_service.dart';
import '../../services/inventory/purchase_order_service.dart';
import '../../services/inventory/waste_service.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/CashFlowPanel.dart';
import '../../Widgets/ExportReportDialog.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../theme/app_theme_tokens.dart';
import 'CashFlowFullScreen.dart';
import '../../main.dart';
import '../../constants.dart';

class AnalyticsScreen extends StatefulWidget {
  static bool autoShowExportDialog = false;

  const AnalyticsScreen({super.key, this.initialTabIndex = 0});

  final int initialTabIndex;

  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  DateTimeRange _dateRange = DateTimeRange(
    start: TimeUtils.startOfRestaurantDay(
      TimeUtils.nowQatar().subtract(const Duration(days: 7)),
    ),
    end: TimeUtils.endOfRestaurantDay(
      TimeUtils.nowQatar(),
    ),
  );
  String _selectedOrderType = 'all';
  Future<_InventoryAnalyticsData>? _inventoryAnalyticsFuture;
  Future<_FoodCostAnalyticsData>? _foodCostAnalyticsFuture;
  Future<_WasteAnalyticsData>? _wasteAnalyticsFuture;
  Future<_PurchasesAnalyticsData>? _purchasesAnalyticsFuture;
  String _inventoryAnalyticsKey = '';
  String _foodCostAnalyticsKey = '';
  String _wasteAnalyticsKey = '';
  String _purchasesAnalyticsKey = '';
  String? _selectedFoodIngredientId;
  String? _selectedPurchaseIngredientId;

  static double _extractOrderTotal(Map<String, dynamic> data) {
    final rawTotal = ((data['totalAmount'] ??
            data['grandTotal'] ??
            data['finalTotal'] ??
            data['amount'] ??
            data['total']) as num?)
        ?.toDouble() ??
        0.0;
    final subtotal = (data['subtotal'] as num?)?.toDouble() ?? 0.0;
    final discount = (data['discount'] as num? ?? data['discountAmount'] as num?)?.toDouble() ?? 0.0;
    final deliveryFee = ((data['deliveryFee'] ??
            data['deliveryCharge'] ??
            data['riderPaymentAmount'] ??
            data['delivery']) as num?)
        ?.toDouble() ??
        0.0;
    final orderTypeStr = data['Order_type']?.toString() ?? data['orderType']?.toString() ?? '';
    final isDelivery = AppConstants.isDeliveryOrder(orderTypeStr);
    double total;
    if (isDelivery && deliveryFee > 0 && (rawTotal - (subtotal - discount)).abs() < 0.01) {
      total = subtotal - discount + deliveryFee;
    } else {
      total = rawTotal > 0 ? rawTotal : subtotal - discount + (isDelivery ? deliveryFee : 0.0);
    }
    final safeTotal = total < 0 ? 0.0 : total;
    final refunded = ((data['refundAmount'] as num?)?.toDouble() ??
            (data['refundedAmount'] as num?)?.toDouble() ??
            0.0)
        .clamp(0.0, safeTotal);
    return (safeTotal - refunded).clamp(0.0, double.infinity);
  }

  static const Set<String> _billableStatuses = {
    'delivered',
    'paid',
    'completed',
    'collected',
    'done',
    'served',
    'settled',
    'closed',
    'pickedup',
    'picked_up',
    'pickedUp',
  };

  static bool _isBillableOrder(Map<String, dynamic> data) {
    final status = (data['status'] ?? data['orderStatus'] ?? '').toString().toLowerCase().trim();
    return _billableStatuses.contains(status) ||
        (data['isExchange'] == true && status == 'preparing');
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 6,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 5).toInt(),
    );

    // Load branch names if needed (for multi-branch users)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final userScope = context.read<UserScopeService>();
      final branchFilter = context.read<BranchFilterService>();
      if (userScope.branchIds.length > 1 && !branchFilter.isLoaded) {
        branchFilter.loadBranchNames(userScope.branchIds);
      }

      if (AnalyticsScreen.autoShowExportDialog) {
        AnalyticsScreen.autoShowExportDialog = false;
        _showExportDialog(context);
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  // Removed _handleTabSelection as tabs now control main sections
  // (Sales, Inventory, Food Cost, Waste, Purchases)

  @override
  Widget build(BuildContext context) {
    // ── Responsive routing ──────────────────────────────────────────────────
    if (ResponsiveHelper.isLargeWorkspace(context)) {
      return const AnalyticsScreenLarge();
    }
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final bool showBranchSelector = userScope.branchIds.length > 1;

    // Get effective branch IDs for filtering
    final effectiveBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    // Sync branch names if IDs changed
    if (userScope.branchIds.isNotEmpty) {
      branchFilter.loadBranchNames(userScope.branchIds);
    }

    return QoreMobileScaffold(
      child: Column(
        children: [
          QoreMobileHeader(
            title: 'Analytics & Reports',
            subtitle: 'Business intelligence and exports',
            icon: Icons.insights_rounded,
            actions: [
              if (showBranchSelector)
                _buildBranchSelectorButton(userScope, branchFilter),
              IconButton(
                tooltip: 'Export',
                onPressed: () => _showExportDialog(context),
                icon: const Icon(Icons.download_rounded),
              ),
            ],
          ),
          QoreMobileTabBar(
            controller: _tabController,
            tabs: const [
              Tab(icon: Icon(Icons.trending_up_rounded), text: 'Sales'),
              Tab(icon: Icon(Icons.inventory_2_rounded), text: 'Stock'),
              Tab(icon: Icon(Icons.restaurant_menu_rounded), text: 'Cost'),
              Tab(icon: Icon(Icons.delete_sweep_rounded), text: 'Waste'),
              Tab(icon: Icon(Icons.shopping_bag_rounded), text: 'POs'),
              Tab(icon: Icon(Icons.point_of_sale_rounded), text: 'Till'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildSalesTab(effectiveBranchIds, userScope, branchFilter),
                _buildInventoryTab(effectiveBranchIds, userScope, branchFilter),
                _buildFoodCostTab(effectiveBranchIds, userScope, branchFilter),
                _buildWasteTab(effectiveBranchIds, userScope, branchFilter),
                _buildPurchasesTab(effectiveBranchIds, userScope, branchFilter),
                _buildRegistersTab(effectiveBranchIds, userScope, branchFilter),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSalesTab(List<String> effectiveBranchIds,
      UserScopeService userScope, BranchFilterService branchFilter) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildDateRangeSelector(),
          const SizedBox(height: 16),
          _buildSalesOrderTypeFilter(),
          // ── Action Buttons Row ─────────────────────────────────────────────
          Row(
            children: [
              Expanded(
                flex: 3,
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.file_download_outlined, size: 20),
                  label: const Text(
                    'Export Report',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.deepPurple,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                    elevation: 4,
                    shadowColor: Colors.deepPurple.withValues(alpha: 0.4),
                  ),
                  onPressed: () => _showExportDialog(context),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.area_chart_outlined, size: 20),
                  label: const Text(
                    'Import Graph',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1A1A2E),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                    elevation: 4,
                    shadowColor: Colors.black.withValues(alpha: 0.3),
                  ),
                  onPressed: () => _showImportGraphDialog(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 32),
          _buildRevenueGrowthIndicator(effectiveBranchIds),
          const SizedBox(height: 32),
          _buildAnalyticsOverviewCards(effectiveBranchIds),
          const SizedBox(height: 16),
          _buildAOVCard(effectiveBranchIds),
          const SizedBox(height: 16),
          _buildCustomerRetentionCard(effectiveBranchIds),
          const SizedBox(height: 16),
          _buildDineInGuestStatsCard(effectiveBranchIds),
          const SizedBox(height: 32),
          if (ResponsiveHelper.isLargeWorkspace(context))
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 2,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      buildSectionHeader('Sales Trend', Icons.trending_up),
                      const SizedBox(height: 16),
                      _buildSalesChart(effectiveBranchIds),
                      const SizedBox(height: 32),
                      buildSectionHeader('Performance', Icons.star_border),
                      const SizedBox(height: 16),
                      _buildTopItemsList(effectiveBranchIds),
                    ],
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(
                  flex: 1,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      buildSectionHeader(
                          'Distribution', Icons.pie_chart_outline),
                      const SizedBox(height: 16),
                      _buildOrderTypeDistributionChart(effectiveBranchIds),
                    ],
                  ),
                ),
              ],
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                buildSectionHeader('Sales Trend', Icons.trending_up),
                const SizedBox(height: 16),
                _buildSalesChart(effectiveBranchIds),
                const SizedBox(height: 32),
                buildSectionHeader('Performance', Icons.star_border),
                const SizedBox(height: 16),
                _buildTopItemsList(effectiveBranchIds),
                const SizedBox(height: 32),
                buildSectionHeader('Distribution', Icons.pie_chart_outline),
                const SizedBox(height: 16),
                _buildOrderTypeDistributionChart(effectiveBranchIds),
              ],
            ),
          const SizedBox(height: 32),
          buildSectionHeader('Insights', Icons.lightbulb_outline),
          const SizedBox(height: 16),
          _buildPaymentMethodBreakdown(effectiveBranchIds),
          const SizedBox(height: 32),
          buildSectionHeader('Peak Hours Analysis', Icons.access_time_rounded),
          const SizedBox(height: 16),
          _buildPeakHoursChart(effectiveBranchIds),
          const SizedBox(height: 32),
          buildSectionHeader('Top Delivery Riders', Icons.delivery_dining),
          const SizedBox(height: 16),
          _buildTopRidersList(effectiveBranchIds),
          const SizedBox(height: 32),
          buildSectionHeader('Top Customers', Icons.people_outline),
          const SizedBox(height: 16),
          _buildTopCustomersList(effectiveBranchIds),
        ],
      ),
    );
  }

  Widget _buildInventoryTab(List<String> effectiveBranchIds,
      UserScopeService userScope, BranchFilterService branchFilter) {
    final future = _getInventoryAnalyticsFuture(effectiveBranchIds);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildDateRangeSelector(),
          const SizedBox(height: 24),
          buildSectionHeader('Inventory Analytics', Icons.inventory_2),
          const SizedBox(height: 16),
          FutureBuilder<_InventoryAnalyticsData>(
            future: future,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(
                  child: CircularProgressIndicator(color: Colors.deepPurple),
                );
              }
              if (!snapshot.hasData || snapshot.data!.ingredientCount == 0) {
                return _buildEmptyState(
                  icon: Icons.inventory_2_outlined,
                  message:
                      'No inventory data found for selected period/branch.',
                );
              }
              final data = snapshot.data!;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricCard(
                          'Total Value',
                          'QAR ${data.totalValue.toStringAsFixed(0)}',
                          Icons.account_balance_wallet,
                          Colors.blue,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildMetricCard(
                          'Low Stock Items',
                          data.lowStockCount.toString(),
                          Icons.warning_amber_rounded,
                          data.lowStockCount > 0 ? Colors.red : Colors.green,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricCard(
                          'Inventory Turnover',
                          data.turnoverRate != null
                              ? data.turnoverRate!.toStringAsFixed(2)
                              : 'N/A',
                          Icons.sync_alt,
                          Colors.deepPurple,
                        ),
                      ),
                    ],
                  ),
                  if (data.turnoverNote.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      data.turnoverNote,
                      style: TextStyle(color: Colors.grey[600], fontSize: 12),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricCard(
                          'Dead Stock Items',
                          '${data.deadStockRows.length}',
                          Icons.remove_circle_outline,
                          Colors.red,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildMetricCard(
                          'Stock Accuracy',
                          data.stockAccuracyPct != null
                              ? '${data.stockAccuracyPct!.toStringAsFixed(1)}%'
                              : 'N/A',
                          Icons.fact_check_outlined,
                          Colors.teal,
                        ),
                      ),
                    ],
                  ),
                  if (data.stockAccuracyNote.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      data.stockAccuracyNote,
                      style: TextStyle(color: Colors.grey[600], fontSize: 12),
                    ),
                  ],
                  const SizedBox(height: 24),
                  buildSectionHeader(
                    'Carrying Cost Over Time',
                    Icons.show_chart_rounded,
                  ),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    height: 300,
                    child: SfCartesianChart(
                      primaryXAxis: CategoryAxis(
                        majorGridLines: const MajorGridLines(width: 0),
                        axisLine: const AxisLine(width: 0),
                      ),
                      primaryYAxis: NumericAxis(
                        axisLine: const AxisLine(width: 0),
                        numberFormat:
                            NumberFormat.compactCurrency(
                                symbol: AppConstants.currencySymbol),
                        majorGridLines: const MajorGridLines(
                          width: 0.5,
                          color: Colors.grey,
                        ),
                      ),
                      tooltipBehavior: TooltipBehavior(enable: true),
                      series: <CartesianSeries<_TimeValuePoint, String>>[
                        LineSeries<_TimeValuePoint, String>(
                          dataSource: data.carryingCostSeries,
                          xValueMapper: (p, _) => p.label,
                          yValueMapper: (p, _) => p.value,
                          color: Colors.deepPurple,
                          markerSettings: const MarkerSettings(isVisible: true),
                          width: 3,
                        ),
                      ],
                    ),
                  ),
                  if (data.carryingCostNote.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      data.carryingCostNote,
                      style: TextStyle(color: Colors.grey[600], fontSize: 12),
                    ),
                  ],
                  const SizedBox(height: 24),
                  buildSectionHeader(
                    'Stock Distribution by Category',
                    Icons.pie_chart_rounded,
                  ),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    height: 300,
                    child: SfCircularChart(
                      legend: Legend(
                        isVisible: true,
                        overflowMode: LegendItemOverflowMode.wrap,
                        position: LegendPosition.bottom,
                      ),
                      tooltipBehavior: TooltipBehavior(enable: true),
                      series: <CircularSeries<MapEntry<String, double>,
                          String>>[
                        DoughnutSeries<MapEntry<String, double>, String>(
                          dataSource: data.stockByCategory.entries.toList(),
                          xValueMapper: (entry, _) => entry.key,
                          yValueMapper: (entry, _) => entry.value,
                          dataLabelSettings: const DataLabelSettings(
                            isVisible: true,
                            labelPosition: ChartDataLabelPosition.outside,
                          ),
                          enableTooltip: true,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  buildSectionHeader(
                      'Dead Stock Identification', Icons.inventory),
                  const SizedBox(height: 12),
                  if (data.deadStockRows.isEmpty)
                    _buildEmptyState(
                      icon: Icons.check_circle_outline,
                      message: 'No dead stock found in selected period.',
                    )
                  else
                    _buildChartCard(
                      child: ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: data.deadStockRows.length,
                        separatorBuilder: (_, __) =>
                            const Divider(height: 1, color: Color(0xFFEFEFEF)),
                        itemBuilder: (context, index) {
                          final row = data.deadStockRows[index];
                          return ListTile(
                            dense: true,
                            title: Text(
                              row.name,
                              style:
                                  const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Text(
                              'Stock: ${row.currentStock.toStringAsFixed(2)} | Value: QAR ${row.currentValue.toStringAsFixed(2)}',
                            ),
                            trailing: Text(
                              row.daysSinceLastUsed != null
                                  ? '${row.daysSinceLastUsed}d'
                                  : 'Never used',
                              style: TextStyle(color: Colors.grey[700]),
                            ),
                          );
                        },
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

  Widget _buildFoodCostTab(List<String> effectiveBranchIds,
      UserScopeService userScope, BranchFilterService branchFilter) {
    final future = _getFoodCostAnalyticsFuture(effectiveBranchIds);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildDateRangeSelector(),
          const SizedBox(height: 20),
          // ✅ Cash Flow & P&L Waterfall — full expense/salary deduction breakdown
          CashFlowPanel(
            branchIds: effectiveBranchIds,
            dateRange: _dateRange,
            isDark: isDark,
            cardBg: isDark ? const Color(0xFF1E1E2E) : Colors.white,
            innerBoxBg:
                isDark ? const Color(0xFF2A2A3E) : const Color(0xFFF8F8FC),
            glassBorder: isDark
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.black.withValues(alpha: 0.07),
            appText: isDark ? Colors.white : Colors.black87,
            appTextVariant: isDark ? Colors.white70 : Colors.black54,
            shadows: [
              BoxShadow(
                  color: Colors.black.withValues(alpha: 0.06),
                  blurRadius: 16,
                  offset: const Offset(0, 4))
            ],
            onExpand: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const CashFlowFullScreen(),
                ),
              );
            },
          ),
          const SizedBox(height: 24),
          buildSectionHeader('Food Cost Analytics', Icons.attach_money),
          const SizedBox(height: 16),
          FutureBuilder<_FoodCostAnalyticsData>(
            future: future,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(
                  child: CircularProgressIndicator(color: Colors.deepPurple),
                );
              }
              if (!snapshot.hasData || snapshot.data!.isEmpty) {
                return _buildEmptyState(
                  icon: Icons.attach_money,
                  message:
                      'No food cost data found for selected period/branch.',
                );
              }
              final data = snapshot.data!;
              final foodIngredientItems = SafeDropdown.uniqueItems(
                data.ingredients.map(
                  (i) => DropdownMenuItem<String>(
                    value: i.id,
                    child: Text(i.name),
                  ),
                ),
              );
              final safeFoodIngredientId = SafeDropdown.value(
                  _selectedFoodIngredientId, foodIngredientItems);
              if (safeFoodIngredientId == null &&
                  foodIngredientItems.isNotEmpty) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    final currentValue = SafeDropdown.value(
                      _selectedFoodIngredientId,
                      foodIngredientItems,
                    );
                    if (currentValue != null) return;
                    setState(() => _selectedFoodIngredientId =
                        SafeDropdown.fallbackValue(foodIngredientItems));
                  }
                });
              }

              final selectedIngredientId = safeFoodIngredientId;
              final ingredientPricePoints = selectedIngredientId == null
                  ? <_TimeValuePoint>[]
                  : (data.ingredientPriceHistory[selectedIngredientId] ?? []);

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricCard(
                          'Gross Profit',
                          'QAR ${(data.totalRevenue - data.totalCogs).toStringAsFixed(0)}',
                          Icons.account_balance_rounded,
                          Colors.deepPurple,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricCard(
                          'Avg Food Cost %',
                          '${data.averageFoodCostPercent.toStringAsFixed(1)}%',
                          Icons.percent_rounded,
                          Colors.blue,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildMetricCard(
                          'Avg Cost/Serving',
                          'QAR ${data.averageCostPerServing.toStringAsFixed(2)}',
                          Icons.restaurant_menu_rounded,
                          Colors.green,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  buildSectionHeader('Food Cost % Trend', Icons.show_chart),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    height: 300,
                    child: SfCartesianChart(
                      primaryXAxis: CategoryAxis(
                        majorGridLines: const MajorGridLines(width: 0),
                        axisLine: const AxisLine(width: 0),
                      ),
                      primaryYAxis: NumericAxis(
                        axisLine: const AxisLine(width: 0),
                        labelFormat: '{value}%',
                        majorGridLines: const MajorGridLines(
                            width: 0.5, color: Colors.grey),
                        plotBands: <PlotBand>[
                          PlotBand(
                            start: 30,
                            end: 30,
                            borderColor: Colors.orange,
                            borderWidth: 2,
                            dashArray: const <double>[6, 6],
                            text: '30% Benchmark',
                            textStyle: TextStyle(
                              color: Colors.orange.shade700,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                      tooltipBehavior: TooltipBehavior(enable: true),
                      series: <CartesianSeries<_TimeValuePoint, String>>[
                        LineSeries<_TimeValuePoint, String>(
                          dataSource: data.foodCostTrend,
                          xValueMapper: (p, _) => p.label,
                          yValueMapper: (p, _) => p.value,
                          color: Colors.deepPurple,
                          width: 3,
                          markerSettings: const MarkerSettings(isVisible: true),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 32),
                  buildSectionHeader('Menu Profitability', Icons.auto_awesome),
                  const SizedBox(height: 16),
                  _buildProfitabilityList(data.topProfitableItems),
                  const SizedBox(height: 32),
                  buildSectionHeader(
                    'Top 10 Most Expensive Ingredients',
                    Icons.bar_chart_rounded,
                  ),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    height: 320,
                    child: SfCartesianChart(
                      primaryXAxis: CategoryAxis(
                        majorGridLines: const MajorGridLines(width: 0),
                        axisLine: const AxisLine(width: 0),
                        labelRotation: -45,
                      ),
                      primaryYAxis: NumericAxis(
                        axisLine: const AxisLine(width: 0),
                        majorGridLines: const MajorGridLines(
                            width: 0.5, color: Colors.grey),
                        numberFormat:
                            NumberFormat.compactCurrency(
                                symbol: AppConstants.currencySymbol),
                      ),
                      tooltipBehavior: TooltipBehavior(enable: true),
                      series: <CartesianSeries<_NamedValue, String>>[
                        BarSeries<_NamedValue, String>(
                          dataSource: data.topIngredientSpend,
                          xValueMapper: (p, _) => p.name,
                          yValueMapper: (p, _) => p.value,
                          color: Colors.deepPurple.shade400,
                          dataLabelSettings: const DataLabelSettings(
                            isVisible: true,
                            textStyle: TextStyle(fontSize: 10),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    child: ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: data.topIngredientSpend.length,
                      separatorBuilder: (_, __) =>
                          const Divider(height: 1, color: Color(0xFFEFEFEF)),
                      itemBuilder: (context, index) {
                        final item = data.topIngredientSpend[index];
                        return ListTile(
                          leading: CircleAvatar(
                            backgroundColor: Colors.deepPurple.withValues(alpha: 0.1),
                            child: Text('${index + 1}'),
                          ),
                          title: Text(
                            item.name,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          trailing: Text(
                            'QAR ${item.value.toStringAsFixed(2)}',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 24),
                  buildSectionHeader('Cost Per Serving Trend', Icons.timeline),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    height: 300,
                    child: data.costPerServingTrend.isEmpty
                        ? _buildEmptyState(
                            icon: Icons.timeline,
                            message: 'No cost-per-serving data for this range.',
                          )
                        : SfCartesianChart(
                            primaryXAxis: CategoryAxis(
                              majorGridLines: const MajorGridLines(width: 0),
                              axisLine: const AxisLine(width: 0),
                            ),
                            primaryYAxis: NumericAxis(
                              axisLine: const AxisLine(width: 0),
                              numberFormat:
                                  NumberFormat.compactCurrency(
                                symbol: AppConstants.currencySymbol),
                              majorGridLines: const MajorGridLines(
                                width: 0.5,
                                color: Colors.grey,
                              ),
                            ),
                            tooltipBehavior: TooltipBehavior(enable: true),
                            series: <CartesianSeries<_TimeValuePoint, String>>[
                              LineSeries<_TimeValuePoint, String>(
                                dataSource: data.costPerServingTrend,
                                xValueMapper: (p, _) => p.label,
                                yValueMapper: (p, _) => p.value,
                                color: Colors.green.shade600,
                                width: 3,
                                markerSettings:
                                    const MarkerSettings(isVisible: true),
                              ),
                            ],
                          ),
                  ),
                  const SizedBox(height: 24),
                  buildSectionHeader(
                    'Ingredient Price Tracking',
                    Icons.price_change_outlined,
                  ),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    child: Column(
                      children: [
                        DropdownButtonFormField<String>(
                          value: selectedIngredientId,
                          decoration: const InputDecoration(
                            labelText: 'Select Ingredient',
                            border: OutlineInputBorder(),
                          ),
                          items: foodIngredientItems,
                          onChanged: (v) =>
                              setState(() => _selectedFoodIngredientId = v),
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          height: 280,
                          child: ingredientPricePoints.isEmpty
                              ? _buildEmptyState(
                                  icon: Icons.price_change_outlined,
                                  message:
                                      'No receiving price data for selected ingredient.',
                                )
                              : SfCartesianChart(
                                  primaryXAxis: CategoryAxis(
                                    majorGridLines:
                                        const MajorGridLines(width: 0),
                                    axisLine: const AxisLine(width: 0),
                                  ),
                                  primaryYAxis: NumericAxis(
                                    axisLine: const AxisLine(width: 0),
                                    numberFormat: NumberFormat.currency(
                                      symbol: AppConstants.currencySymbol,
                                      decimalDigits: 2,
                                    ),
                                  ),
                                  tooltipBehavior:
                                      TooltipBehavior(enable: true),
                                  series: <CartesianSeries<_TimeValuePoint,
                                      String>>[
                                    LineSeries<_TimeValuePoint, String>(
                                      dataSource: ingredientPricePoints,
                                      xValueMapper: (p, _) => p.label,
                                      yValueMapper: (p, _) => p.value,
                                      color: Colors.deepPurple,
                                      markerSettings:
                                          const MarkerSettings(isVisible: true),
                                      width: 3,
                                    ),
                                  ],
                                ),
                        ),
                        if (ingredientPricePoints.length == 1)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              'More data points will appear with future purchases.',
                              style: TextStyle(
                                color: Colors.grey[600],
                                fontSize: 12,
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

  Widget _buildWasteTab(List<String> effectiveBranchIds,
      UserScopeService userScope, BranchFilterService branchFilter) {
    final future = _getWasteAnalyticsFuture(effectiveBranchIds);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildDateRangeSelector(),
          const SizedBox(height: 24),
          buildSectionHeader('Waste Analytics', Icons.delete_outline),
          const SizedBox(height: 16),
          FutureBuilder<_WasteAnalyticsData>(
            future: future,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(
                  child: CircularProgressIndicator(color: Colors.deepPurple),
                );
              }
              if (!snapshot.hasData || snapshot.data!.wasteCount == 0) {
                return _buildEmptyState(
                  icon: Icons.delete_outline,
                  message: 'No waste recorded for selected period/branch.',
                );
              }
              final data = snapshot.data!;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricCard(
                          'Total Waste Cost',
                          'QAR ${data.totalWasteCost.toStringAsFixed(2)}',
                          Icons.trending_down,
                          Colors.red,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildMetricCard(
                          'Waste as % Food Cost',
                          '${data.wastePct.toStringAsFixed(1)}%',
                          data.wastePctDelta > 0
                              ? Icons.trending_up
                              : Icons.trending_down,
                          data.wastePctColor,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'vs previous period: ${data.wastePctDelta >= 0 ? '+' : ''}${data.wastePctDelta.toStringAsFixed(1)}%',
                    style: TextStyle(color: Colors.grey[600], fontSize: 12),
                  ),
                  const SizedBox(height: 24),
                  buildSectionHeader('Total Waste Cost Trend', Icons.bar_chart),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    height: 300,
                    child: SfCartesianChart(
                      primaryXAxis: CategoryAxis(
                        majorGridLines: const MajorGridLines(width: 0),
                        axisLine: const AxisLine(width: 0),
                      ),
                      primaryYAxis: NumericAxis(
                        axisLine: const AxisLine(width: 0),
                        numberFormat:
                            NumberFormat.compactCurrency(
                                symbol: AppConstants.currencySymbol),
                        majorGridLines: const MajorGridLines(
                            width: 0.5, color: Colors.grey),
                      ),
                      tooltipBehavior: TooltipBehavior(enable: true),
                      series: <CartesianSeries<_TimeValuePoint, String>>[
                        ColumnSeries<_TimeValuePoint, String>(
                          dataSource: data.groupedWasteSeries,
                          xValueMapper: (p, _) => p.label,
                          yValueMapper: (p, _) => p.value,
                          color: Colors.red.shade400,
                          borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(8)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  buildSectionHeader(
                    'Waste by Reason Breakdown',
                    Icons.donut_large_outlined,
                  ),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    child: Column(
                      children: [
                        SizedBox(
                          height: 320,
                          child: SfCircularChart(
                            legend: const Legend(
                              isVisible: false,
                            ),
                            tooltipBehavior: TooltipBehavior(enable: true),
                            series: <CircularSeries<_NamedValue, String>>[
                              DoughnutSeries<_NamedValue, String>(
                                dataSource: data.reasonBreakdown,
                                xValueMapper: (p, _) => p.name,
                                yValueMapper: (p, _) => p.value,
                                pointColorMapper: (p, idx) =>
                                    _reasonColor(p.name),
                                dataLabelSettings:
                                    const DataLabelSettings(isVisible: true),
                                innerRadius: '60%',
                              ),
                            ],
                          ),
                        ),
                        ...data.reasonBreakdown.map((reason) {
                          final pct = data.totalWasteCost > 0
                              ? (reason.value / data.totalWasteCost) * 100
                              : 0.0;
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3),
                            child: Row(
                              children: [
                                Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: _reasonColor(reason.name),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(child: Text(reason.name)),
                                Text(
                                  'QAR ${reason.value.toStringAsFixed(2)} (${pct.toStringAsFixed(1)}%)',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                  const SizedBox(height: 32),
                  buildSectionHeader(
                      'Top Wasted Ingredients', Icons.playlist_remove_rounded),
                  const SizedBox(height: 16),
                  _buildChartCard(
                    child: Column(
                      children: data.topWastedItems.map((item) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                    color: Colors.red, shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(item.name,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w600)),
                              ),
                              Text(
                                'QAR ${item.value.toStringAsFixed(2)}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: Colors.red),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  const SizedBox(height: 32),
                  buildSectionHeader('Waste Trend Analysis', Icons.timeline),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    height: 320,
                    child: SfCartesianChart(
                      primaryXAxis: CategoryAxis(
                        majorGridLines: const MajorGridLines(width: 0),
                        axisLine: const AxisLine(width: 0),
                      ),
                      primaryYAxis: NumericAxis(
                        axisLine: const AxisLine(width: 0),
                        numberFormat:
                            NumberFormat.compactCurrency(
                                symbol: AppConstants.currencySymbol),
                      ),
                      legend: const Legend(
                        isVisible: true,
                        position: LegendPosition.bottom,
                      ),
                      tooltipBehavior: TooltipBehavior(enable: true),
                      series: <CartesianSeries<_TimeValuePoint, String>>[
                        LineSeries<_TimeValuePoint, String>(
                          name: 'Daily Waste',
                          dataSource: data.dailyWasteSeries,
                          xValueMapper: (p, _) => p.label,
                          yValueMapper: (p, _) => p.value,
                          color: Colors.deepOrange.shade200,
                          width: 2,
                          markerSettings: const MarkerSettings(isVisible: true),
                        ),
                        LineSeries<_TimeValuePoint, String>(
                          name: '7-day Moving Avg',
                          dataSource: data.movingAverageSeries,
                          xValueMapper: (p, _) => p.label,
                          yValueMapper: (p, _) => p.value,
                          color: Colors.deepOrange.shade700,
                          width: 3,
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

  Widget _buildPurchasesTab(List<String> effectiveBranchIds,
      UserScopeService userScope, BranchFilterService branchFilter) {
    final future = _getPurchasesAnalyticsFuture(effectiveBranchIds);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildDateRangeSelector(),
          const SizedBox(height: 24),
          buildSectionHeader(
              'Purchase Analytics', Icons.shopping_cart_outlined),
          const SizedBox(height: 16),
          FutureBuilder<_PurchasesAnalyticsData>(
            future: future,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(
                  child: CircularProgressIndicator(color: Colors.deepPurple),
                );
              }
              if (!snapshot.hasData || snapshot.data!.poCount == 0) {
                return _buildEmptyState(
                  icon: Icons.shopping_cart_outlined,
                  message:
                      'No purchase orders found for selected period/branch.',
                );
              }
              final data = snapshot.data!;
              final purchaseIngredientItems = SafeDropdown.uniqueItems(
                data.ingredients.map(
                  (i) => DropdownMenuItem<String>(
                    value: i.id,
                    child: Text(i.name),
                  ),
                ),
              );
              final safePurchaseIngredientId = SafeDropdown.value(
                _selectedPurchaseIngredientId,
                purchaseIngredientItems,
              );
              if (safePurchaseIngredientId == null &&
                  purchaseIngredientItems.isNotEmpty) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    final currentValue = SafeDropdown.value(
                      _selectedPurchaseIngredientId,
                      purchaseIngredientItems,
                    );
                    if (currentValue != null) return;
                    setState(() => _selectedPurchaseIngredientId =
                        SafeDropdown.fallbackValue(purchaseIngredientItems));
                  }
                });
              }

              final selectedIngredientId = safePurchaseIngredientId;
              final ingredientSupplierCosts = selectedIngredientId == null
                  ? <_SupplierCostPoint>[]
                  : (data.ingredientPriceBySupplier[selectedIngredientId] ??
                      []);

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricCard(
                          'Total Purchases',
                          'QAR ${data.totalPurchases.toStringAsFixed(2)}',
                          Icons.account_balance_wallet,
                          Colors.blue,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildMetricCard(
                          'PO Count',
                          '${data.poCount}',
                          Icons.receipt,
                          Colors.purple,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricCard(
                          'Pending POs',
                          '${data.pendingCount}',
                          Icons.pending_actions,
                          Colors.orange,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildMetricCard(
                          'Received/Partial',
                          '${data.receivedOrPartialCount}',
                          Icons.check_circle_outline,
                          Colors.teal,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  buildSectionHeader(
                    'Total Spend by Supplier',
                    Icons.bar_chart_rounded,
                  ),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    height: 320,
                    child: SfCartesianChart(
                      primaryXAxis: CategoryAxis(
                        majorGridLines: const MajorGridLines(width: 0),
                        axisLine: const AxisLine(width: 0),
                        labelRotation: -35,
                      ),
                      primaryYAxis: NumericAxis(
                        axisLine: const AxisLine(width: 0),
                        numberFormat:
                            NumberFormat.compactCurrency(
                                symbol: AppConstants.currencySymbol),
                      ),
                      tooltipBehavior: TooltipBehavior(enable: true),
                      series: <CartesianSeries<_NamedValue, String>>[
                        BarSeries<_NamedValue, String>(
                          dataSource: data.supplierSpend,
                          xValueMapper: (p, _) => p.name,
                          yValueMapper: (p, _) => p.value,
                          color: Colors.deepPurple.shade400,
                          dataLabelSettings:
                              const DataLabelSettings(isVisible: true),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  buildSectionHeader(
                    'Average Delivery Time by Supplier',
                    Icons.local_shipping_outlined,
                  ),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    height: 300,
                    child: data.supplierLeadTimes.isEmpty
                        ? _buildEmptyState(
                            icon: Icons.local_shipping_outlined,
                            message:
                                'No received purchase orders with delivery dates.',
                          )
                        : SfCartesianChart(
                            primaryXAxis: CategoryAxis(
                              majorGridLines: const MajorGridLines(width: 0),
                              axisLine: const AxisLine(width: 0),
                              labelRotation: -35,
                            ),
                            primaryYAxis: NumericAxis(
                              axisLine: const AxisLine(width: 0),
                              labelFormat: '{value}d',
                            ),
                            tooltipBehavior: TooltipBehavior(enable: true),
                            series: <CartesianSeries<_SupplierLeadTime,
                                String>>[
                              BarSeries<_SupplierLeadTime, String>(
                                dataSource: data.supplierLeadTimes,
                                xValueMapper: (p, _) => p.supplierName,
                                yValueMapper: (p, _) => p.avgDays,
                                color: Colors.teal.shade400,
                                dataLabelSettings:
                                    const DataLabelSettings(isVisible: true),
                              ),
                            ],
                          ),
                  ),
                  const SizedBox(height: 24),
                  buildSectionHeader('Order Frequency', Icons.timeline),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    height: 300,
                    child: SfCartesianChart(
                      primaryXAxis: CategoryAxis(
                        majorGridLines: const MajorGridLines(width: 0),
                        axisLine: const AxisLine(width: 0),
                      ),
                      primaryYAxis: NumericAxis(
                        axisLine: const AxisLine(width: 0),
                      ),
                      tooltipBehavior: TooltipBehavior(enable: true),
                      series: <CartesianSeries<_TimeValuePoint, String>>[
                        ColumnSeries<_TimeValuePoint, String>(
                          dataSource: data.orderFrequencySeries,
                          xValueMapper: (p, _) => p.label,
                          yValueMapper: (p, _) => p.value,
                          color: Colors.deepPurple.shade300,
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  buildSectionHeader(
                    'Price Comparison Per Ingredient',
                    Icons.compare_arrows_outlined,
                  ),
                  const SizedBox(height: 12),
                  _buildChartCard(
                    child: Column(
                      children: [
                        DropdownButtonFormField<String>(
                          value: selectedIngredientId,
                          decoration: const InputDecoration(
                            labelText: 'Select Ingredient',
                            border: OutlineInputBorder(),
                          ),
                          items: purchaseIngredientItems,
                          onChanged: (v) =>
                              setState(() => _selectedPurchaseIngredientId = v),
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          height: 280,
                          child: ingredientSupplierCosts.isEmpty
                              ? _buildEmptyState(
                                  icon: Icons.compare_arrows_outlined,
                                  message:
                                      'No supplier price data for selected ingredient.',
                                )
                              : SfCartesianChart(
                                  primaryXAxis: CategoryAxis(
                                    majorGridLines:
                                        const MajorGridLines(width: 0),
                                    axisLine: const AxisLine(width: 0),
                                  ),
                                  primaryYAxis: NumericAxis(
                                    axisLine: const AxisLine(width: 0),
                                    numberFormat: NumberFormat.currency(
                                      symbol: AppConstants.currencySymbol,
                                      decimalDigits: 2,
                                    ),
                                  ),
                                  tooltipBehavior:
                                      TooltipBehavior(enable: true),
                                  series: <CartesianSeries<_SupplierCostPoint,
                                      String>>[
                                    BarSeries<_SupplierCostPoint, String>(
                                      dataSource: ingredientSupplierCosts,
                                      xValueMapper: (p, _) => p.supplierName,
                                      yValueMapper: (p, _) => p.unitCost,
                                      pointColorMapper: (p, _) => p.isCheapest
                                          ? Colors.green
                                          : Colors.deepPurple,
                                      dataLabelSettings:
                                          const DataLabelSettings(
                                        isVisible: true,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                        if (ingredientSupplierCosts.length == 1)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              'Only one supplier on record',
                              style: TextStyle(
                                color: Colors.grey[600],
                                fontSize: 12,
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

  Future<_InventoryAnalyticsData> _getInventoryAnalyticsFuture(
    List<String> branchIds,
  ) {
    final key = _analyticsKey(branchIds);
    if (_inventoryAnalyticsFuture == null || _inventoryAnalyticsKey != key) {
      _inventoryAnalyticsKey = key;
      _inventoryAnalyticsFuture = _loadInventoryAnalytics(branchIds);
    }
    return _inventoryAnalyticsFuture!;
  }

  Future<_FoodCostAnalyticsData> _getFoodCostAnalyticsFuture(
    List<String> branchIds,
  ) {
    final key = _analyticsKey(branchIds);
    if (_foodCostAnalyticsFuture == null || _foodCostAnalyticsKey != key) {
      _foodCostAnalyticsKey = key;
      _foodCostAnalyticsFuture = _loadFoodCostAnalytics(branchIds);
    }
    return _foodCostAnalyticsFuture!;
  }

  Future<_WasteAnalyticsData> _getWasteAnalyticsFuture(
    List<String> branchIds,
  ) {
    final key = _analyticsKey(branchIds);
    if (_wasteAnalyticsFuture == null || _wasteAnalyticsKey != key) {
      _wasteAnalyticsKey = key;
      _wasteAnalyticsFuture = _loadWasteAnalytics(branchIds);
    }
    return _wasteAnalyticsFuture!;
  }

  Future<_PurchasesAnalyticsData> _getPurchasesAnalyticsFuture(
    List<String> branchIds,
  ) {
    final key = _analyticsKey(branchIds);
    if (_purchasesAnalyticsFuture == null || _purchasesAnalyticsKey != key) {
      _purchasesAnalyticsKey = key;
      _purchasesAnalyticsFuture = _loadPurchasesAnalytics(branchIds);
    }
    return _purchasesAnalyticsFuture!;
  }

  String _analyticsKey(List<String> branchIds) {
    final sorted = [...branchIds]..sort();
    return '${sorted.join(",")}|${_dateRange.start.millisecondsSinceEpoch}|${_dateRange.end.millisecondsSinceEpoch}';
  }

  Widget _buildChartCard({required Widget child, double? height}) {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 16, y: 6),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child:
              height != null ? SizedBox(height: height, child: child) : child,
        ),
      ),
    );
  }

  Color _reasonColor(String reason) {
    switch (reason.toLowerCase()) {
      case 'expired':
        return Colors.red.shade400;
      case 'spilled':
        return Colors.orange.shade400;
      case 'damaged':
        return Colors.deepOrange.shade400;
      case 'overproduction':
        return Colors.amber.shade600;
      case 'returned':
        return Colors.blue.shade400;
      case 'quality':
        return Colors.purple.shade400;
      case 'contamination':
        return Colors.brown.shade400;
      default:
        return Colors.grey.shade500;
    }
  }

  Future<List<Map<String, dynamic>>> _getOrdersForRange(
    List<String> branchIds, {
    required DateTime start,
    required DateTime end,
  }) async {
    if (branchIds.isEmpty) return [];
    final docs = await _getOrderDocsForRange(branchIds, start, end);
    return docs.map((d) => {'id': d.id, ...d.data()}).toList();
  }

  Future<_InventoryAnalyticsData> _loadInventoryAnalytics(
    List<String> branchIds,
  ) async {
    if (branchIds.isEmpty) return _InventoryAnalyticsData.empty();
    final inventoryService =
        Provider.of<InventoryService>(context, listen: false);

    final ingredients = await inventoryService.getIngredients(branchIds);
    final movements = await inventoryService.getStockMovements(
      branchIds,
      start: _dateRange.start,
      end: _dateRange.end,
    );
    final allDeductions = await inventoryService.getStockMovements(
      branchIds,
      movementType: 'order_deduction',
    );

    final ingredientById = {for (final i in ingredients) i.id: i};
    int lowStockCount = 0;
    final Map<String, double> stockByCategory = {};

    final totalValue = ingredients.fold<double>(
      0.0,
      (sum, i) {
        final currentStock =
            i.getStock(branchIds.isNotEmpty ? branchIds.first : "default");
        final value = currentStock * i.costPerUnit;

        final threshold = i.getMinThreshold(
            branchIds.isNotEmpty ? branchIds.first : "default");
        if (currentStock <= threshold) {
          lowStockCount++;
        }

        final category = i.category ?? 'Uncategorized';
        stockByCategory[category] = (stockByCategory[category] ?? 0) + value;

        return sum + value;
      },
    );

    final usedCost = movements.where((m) {
      return (m['movementType'] ?? '').toString() == 'order_deduction';
    }).fold<double>(0.0, (sum, m) {
      final id = (m['ingredientId'] ?? '').toString();
      final qty = (m['quantity'] as num?)?.toDouble() ?? 0.0;
      final unitCost = ingredientById[id]?.costPerUnit ?? 0.0;
      return sum + qty.abs() * unitCost;
    });

    final turnoverRate =
        usedCost > 0 && totalValue > 0 ? usedCost / totalValue : null;
    final turnoverNote = turnoverRate == null
        ? 'N/A: no order-deduction movements in selected period.'
        : '';

    final stocktakes = movements.where((m) {
      return (m['movementType'] ?? '').toString() == 'stocktake';
    }).toList();
    double? stockAccuracyPct;
    String stockAccuracyNote = '';
    if (stocktakes.isEmpty) {
      stockAccuracyNote = 'No stocktakes recorded in selected period.';
    } else {
      final accurate = stocktakes.where((m) {
        final before = (m['balanceBefore'] as num?)?.toDouble() ?? 0.0;
        final after = (m['balanceAfter'] as num?)?.toDouble() ?? 0.0;
        return (before - after).abs() < 0.0001;
      }).length;
      stockAccuracyPct = (accurate / stocktakes.length) * 100;
    }

    final latestDeduction = <String, DateTime>{};
    for (final m in allDeductions) {
      final id = (m['ingredientId'] ?? '').toString();
      if (id.isEmpty) continue;
      final dt = (m['createdAt'] as Timestamp?)?.toDate();
      if (dt == null) continue;
      final existing = latestDeduction[id];
      if (existing == null || dt.isAfter(existing)) {
        latestDeduction[id] = dt;
      }
    }

    final usedInRange = movements
        .where((m) => (m['movementType'] ?? '').toString() == 'order_deduction')
        .map((m) => (m['ingredientId'] ?? '').toString())
        .where((id) => id.isNotEmpty)
        .toSet();

    final deadStockRows = ingredients
        .where((i) =>
            i.getStock(branchIds.isNotEmpty ? branchIds.first : "default") >
                0 &&
            !usedInRange.contains(i.id))
        .map((i) {
      final lastUsed = latestDeduction[i.id];
      final days = lastUsed == null
          ? null
          : TimeUtils.nowQatar().difference(lastUsed).inDays;
      return _DeadStockRow(
        name: i.name,
        currentStock:
            i.getStock(branchIds.isNotEmpty ? branchIds.first : "default"),
        currentValue:
            i.getStock(branchIds.isNotEmpty ? branchIds.first : "default") *
                i.costPerUnit,
        daysSinceLastUsed: days,
      );
    }).toList()
      ..sort((a, b) => b.currentValue.compareTo(a.currentValue));

    final rangeDays = _dateRange.end.difference(_dateRange.start).inDays + 1;
    final carryingCostSeries = <_TimeValuePoint>[];
    final step = rangeDays <= 30 ? 1 : 7;
    DateTime cursor = DateTime(
        _dateRange.start.year, _dateRange.start.month, _dateRange.start.day);
    final endDate =
        DateTime(_dateRange.end.year, _dateRange.end.month, _dateRange.end.day);
    while (!cursor.isAfter(endDate)) {
      carryingCostSeries.add(
        _TimeValuePoint(
          date: cursor,
          label:
              DateFormat(rangeDays <= 30 ? 'dd MMM' : 'dd MMM').format(cursor),
          value: totalValue,
        ),
      );
      // DST-safe calendar increment: DateTime constructor rolls over months/years
      // automatically, unlike Duration(days:) which counts milliseconds and can
      // stall on DST transition days (e.g., 25-hour day in some timezones).
      cursor = cursor.isUtc
          ? DateTime.utc(cursor.year, cursor.month, cursor.day + step)
          : DateTime(cursor.year, cursor.month, cursor.day + step);
    }

    return _InventoryAnalyticsData(
      ingredientCount: ingredients.length,
      totalValue: totalValue,
      turnoverRate: turnoverRate,
      turnoverNote: turnoverNote,
      stockAccuracyPct: stockAccuracyPct,
      stockAccuracyNote: stockAccuracyNote,
      deadStockRows: deadStockRows.take(20).toList(),
      carryingCostSeries: carryingCostSeries,
      carryingCostNote: 'Historical tracking starts from today.',
      lowStockCount: lowStockCount,
      stockByCategory: stockByCategory,
    );
  }

  Future<_FoodCostAnalyticsData> _loadFoodCostAnalytics(
    List<String> branchIds,
  ) async {
    if (branchIds.isEmpty) return _FoodCostAnalyticsData.empty();
    final ingredientService =
        Provider.of<IngredientService>(context, listen: false);
    final recipeService = Provider.of<RecipeService>(context, listen: false);
    final purchaseService =
        Provider.of<PurchaseOrderService>(context, listen: false);

    final ingredients =
        await ingredientService.streamIngredients(branchIds).first;
    final orders = await _getOrdersForRange(
      branchIds,
      start: _dateRange.start,
      end: _dateRange.end,
    );
    final menuItemDocs = await _getDocsForBranchScope(
      FirebaseFirestore.instance.collection('menu_items'),
      branchIds,
    );
    final menuById = <String, Map<String, dynamic>>{
      for (final d in menuItemDocs) d.id: d.data(),
    };

    final recipeIds = menuById.values
        .map((m) => (m['recipeId'] ?? '').toString())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final recipes = await recipeService.getRecipesByIds(recipeIds);
    final recipeById = {for (final r in recipes) r.id: r};

    if (!mounted) return _FoodCostAnalyticsData.empty();
    final wasteService = Provider.of<WasteService>(context, listen: false);
    final wasteEntries = await wasteService.getWasteEntriesByRange(
      branchIds,
      start: _dateRange.start,
      end: _dateRange.end,
    );

    final wasteCostByDay = <DateTime, double>{};
    for (final entry in wasteEntries) {
      final ts = entry['wasteDate'] as Timestamp?;
      if (ts == null) continue;
      final d = TimeUtils.getRestaurantTime(ts.toDate());
      final day = TimeUtils.restaurantDateTime(d.year, d.month, d.day);
      final recordedLoss = ((entry['estimatedLoss'] ??
              entry['totalCost'] ??
              entry['lossAmount'] ??
              0.0) as num)
          .toDouble();
      final qty = (entry['quantity'] as num?)?.toDouble() ?? 0.0;
      final unitCost =
          ((entry['unitCost'] ?? entry['costPerUnit'] ?? 0.0) as num).toDouble();
      final loss = recordedLoss > 0 ? recordedLoss : (qty * unitCost);
      wasteCostByDay[day] = (wasteCostByDay[day] ?? 0.0) + loss;
    }

    const completedStatuses = {
      'delivered',
      'paid',
      'completed',
      'collected',
      'done',
      'served',
      'pickedup',
      'picked_up',
      'settled',
      'closed',
    };
    final foodCostByDay = <DateTime, double>{};
    final revenueByDay = <DateTime, double>{};
    final qtyByDay = <DateTime, double>{};

    final profitabilityByItem = <String, double>{};
    for (final order in orders) {
      final status = (order['status'] ?? '').toString().toLowerCase();
      final isExchange = order['isExchange'] == true;
      final isBillable = completedStatuses.contains(status) ||
          (isExchange && status == 'preparing');
      if (!isBillable) continue;

      final ts = order['timestamp'] as Timestamp?;
      if (ts == null) continue;
      final d = TimeUtils.getRestaurantTime(ts.toDate());
      final day = TimeUtils.restaurantDateTime(d.year, d.month, d.day);
      final items = List<Map<String, dynamic>>.from(order['items'] ?? const []);
      for (final item in items) {
        final menuItemId =
            (item['menuItemId'] ?? item['itemId'] ?? '').toString().trim();
        final itemName = (item['name'] ?? 'Unknown').toString();
        final qty = (item['quantity'] as num?)?.toDouble() ?? 1.0;
        final unitPrice = (item['discountedPrice'] as num?)?.toDouble() ??
            (item['price'] as num?)?.toDouble() ??
            0.0;
        final menu = menuById[menuItemId];

        // Check if order item has snapshotted cost
        double itemCost = 0.0;
        final snapshotFields = [
          'dishCost',
          'recipeCost',
          'costOfDish',
          'foodCost',
          'unitCost',
          'costPerUnit',
          'cost',
        ];
        for (final field in snapshotFields) {
          if (item.containsKey(field) && item[field] is num) {
            final val = (item[field] as num).toDouble();
            if (val > 0) {
              itemCost = val;
              break;
            }
          }
        }

        if (itemCost <= 0) {
          // Fallback to menu dishCost/costPrice or recipe totalCost (never stop at dishCost: 0)
          final menuDishCost = ((menu?['dishCost'] as num?)?.toDouble() ?? 0.0);
          final menuCostPrice = ((menu?['costPrice'] as num?)?.toDouble() ?? 0.0);
          if (menuDishCost > 0) {
            itemCost = menuDishCost;
          } else if (menuCostPrice > 0) {
            itemCost = menuCostPrice;
          } else {
            final recipeId = (menu?['recipeId'] ?? '').toString();
            if (recipeId.isNotEmpty && recipeById.containsKey(recipeId)) {
              itemCost = recipeById[recipeId]!.totalCost;
            }
          }
        }
        final recipeCost = itemCost * qty;

        final revenue = unitPrice * qty;
        foodCostByDay[day] = (foodCostByDay[day] ?? 0.0) + recipeCost;
        revenueByDay[day] = (revenueByDay[day] ?? 0.0) + revenue;
        qtyByDay[day] = (qtyByDay[day] ?? 0) + qty;

        final profit = revenue - recipeCost;
        profitabilityByItem[itemName] =
            (profitabilityByItem[itemName] ?? 0) + profit;
      }
    }

    final allDays = _allDaysInRange(_dateRange.start, _dateRange.end);
    final foodCostTrend = <_TimeValuePoint>[];
    final costPerServingTrend = <_TimeValuePoint>[];
    double totalCost = 0.0;
    double totalRevenue = 0.0;
    double totalItems = 0.0;
    for (final day in allDays) {
      final wasteCost = wasteCostByDay[day] ?? 0.0;
      final c = (foodCostByDay[day] ?? 0.0) + wasteCost;
      final r = revenueByDay[day] ?? 0.0;
      final q = qtyByDay[day] ?? 0.0;
      totalCost += c;
      totalRevenue += r;
      totalItems += q;
      foodCostTrend.add(
        _TimeValuePoint(
          date: day,
          label: DateFormat('dd MMM').format(day),
          value: r > 0 ? (c / r) * 100 : 0.0,
        ),
      );
      costPerServingTrend.add(
        _TimeValuePoint(
          date: day,
          label: DateFormat('dd MMM').format(day),
          value: q > 0 ? c / q : 0.0,
        ),
      );
    }

    final pos = await purchaseService.getPurchaseOrdersByRange(
      branchIds,
      start: _dateRange.start,
      end: _dateRange.end,
      statuses: const ['received', 'partial'],
    );
    final spendByIngredient = <String, double>{};
    final ingredientPriceHistory = <String, List<_TimeValuePoint>>{};
    for (final po in pos) {
      final orderDate = po.orderDate;
      for (final line in po.lineItems) {
        final ingredientName = line.ingredientName;
        final ingredientId = line.ingredientId;
        if (ingredientName.isEmpty) continue;
        final lineTotal = line.lineTotal;
        spendByIngredient[ingredientName] =
            (spendByIngredient[ingredientName] ?? 0.0) + lineTotal;

        final unitCost = line.unitCost;
        if (ingredientId.isNotEmpty && unitCost > 0) {
          ingredientPriceHistory.putIfAbsent(ingredientId, () => []);
          ingredientPriceHistory[ingredientId]!.add(
            _TimeValuePoint(
              date: orderDate,
              label: DateFormat('dd MMM').format(orderDate),
              value: unitCost,
            ),
          );
        }
      }
    }

    final topIngredientSpend = spendByIngredient.entries
        .map((e) => _NamedValue(name: e.key, value: e.value))
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    for (final list in ingredientPriceHistory.values) {
      list.sort((a, b) => a.date.compareTo(b.date));
    }

    final topProfitableItems = profitabilityByItem.entries
        .map((e) => _NamedValue(name: e.key, value: e.value))
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return _FoodCostAnalyticsData(
      isEmpty: orders.isEmpty && pos.isEmpty,
      averageFoodCostPercent:
          totalRevenue > 0 ? (totalCost / totalRevenue) * 100 : 0.0,
      averageCostPerServing: totalItems > 0 ? totalCost / totalItems : 0.0,
      foodCostTrend: foodCostTrend,
      costPerServingTrend:
          costPerServingTrend.where((e) => e.value > 0).toList(),
      topIngredientSpend: topIngredientSpend.take(10).toList(),
      ingredients: ingredients
          .map((i) => _IngredientOption(id: i.id, name: i.name))
          .toList(),
      ingredientPriceHistory: ingredientPriceHistory,
      totalRevenue: totalRevenue,
      totalCogs: totalCost,
      topProfitableItems: topProfitableItems.take(5).toList(),
    );
  }

  Future<_WasteAnalyticsData> _loadWasteAnalytics(
    List<String> branchIds,
  ) async {
    if (branchIds.isEmpty) return _WasteAnalyticsData.empty();
    final wasteService = Provider.of<WasteService>(context, listen: false);
    final wasteEntries = await wasteService.getWasteEntriesByRange(
      branchIds,
      start: _dateRange.start,
      end: _dateRange.end,
    );

    double resolveWasteLoss(Map<String, dynamic> w) {
      final recorded = ((w['estimatedLoss'] ??
              w['totalCost'] ??
              w['lossAmount'] ??
              0.0) as num)
          .toDouble();
      if (recorded > 0) return recorded;
      final qty = (w['quantity'] as num?)?.toDouble() ?? 0.0;
      final unitCost =
          ((w['unitCost'] ?? w['costPerUnit'] ?? 0.0) as num).toDouble();
      return qty * unitCost;
    }

    final totalWasteCost = wasteEntries.fold<double>(
      0.0,
      (sum, w) => sum + resolveWasteLoss(w),
    );
    final wasteCount = wasteEntries.length;

    final rangeDays = _dateRange.end.difference(_dateRange.start).inDays + 1;
    final grouping = rangeDays <= 30
        ? _Grouping.daily
        : rangeDays <= 90
            ? _Grouping.weekly
            : _Grouping.monthly;

    final groupedWaste = <DateTime, double>{};
    final dailyWaste = <DateTime, double>{};
    final reasons = <String, double>{};
    final itemWaste = <String, double>{};
    for (final w in wasteEntries) {
      final date = (w['wasteDate'] as Timestamp?)?.toDate();
      if (date == null) continue;
      final value = resolveWasteLoss(w);
      final reason = (w['reason'] ?? 'other').toString();
      final itemName = (w['ingredientName'] ?? 'Unknown').toString();
      final groupDate = _bucketDate(date, grouping);
      groupedWaste[groupDate] = (groupedWaste[groupDate] ?? 0.0) + value;
      final day = DateTime(date.year, date.month, date.day);
      dailyWaste[day] = (dailyWaste[day] ?? 0.0) + value;
      reasons[reason] = (reasons[reason] ?? 0.0) + value;
      itemWaste[itemName] = (itemWaste[itemName] ?? 0.0) + value;
    }

    final groupedWasteSeries = groupedWaste.entries
        .map(
          (e) => _TimeValuePoint(
            date: e.key,
            label: _bucketLabel(e.key, grouping),
            value: e.value,
          ),
        )
        .toList()
      ..sort((a, b) => a.date.compareTo(b.date));

    final allDays = _allDaysInRange(_dateRange.start, _dateRange.end);
    final dailyWasteSeries = allDays
        .map(
          (d) => _TimeValuePoint(
            date: d,
            label: DateFormat('dd MMM').format(d),
            value: dailyWaste[d] ?? 0.0,
          ),
        )
        .toList();
    final movingAverageSeries = <_TimeValuePoint>[];
    for (int i = 0; i < dailyWasteSeries.length; i++) {
      final start = i - 6 < 0 ? 0 : i - 6;
      final window = dailyWasteSeries.sublist(start, i + 1);
      final avg =
          window.fold<double>(0.0, (s, p) => s + p.value) / window.length;
      movingAverageSeries.add(
        _TimeValuePoint(
          date: dailyWasteSeries[i].date,
          label: dailyWasteSeries[i].label,
          value: avg,
        ),
      );
    }

    final reasonBreakdown = reasons.entries
        .map((e) => _NamedValue(name: e.key, value: e.value))
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final topWastedItems = itemWaste.entries
        .map((e) => _NamedValue(name: e.key, value: e.value))
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final currentFoodCostSummary = await _computeFoodCostSummary(
      branchIds,
      _dateRange.start,
      _dateRange.end,
    );
    final wastePct = currentFoodCostSummary.foodCostTotal > 0
        ? (totalWasteCost / currentFoodCostSummary.foodCostTotal) * 100
        : 0.0;

    final period = _dateRange.end.difference(_dateRange.start);
    final prevStart = _dateRange.start.subtract(period);
    final prevEnd = _dateRange.end.subtract(period);
    final prevWaste = await wasteService.getWasteEntriesByRange(
      branchIds,
      start: prevStart,
      end: prevEnd,
    );
    final prevWasteCost = prevWaste.fold<double>(
      0.0,
      (sum, w) => sum + ((w['estimatedLoss'] as num?)?.toDouble() ?? 0.0),
    );
    final prevFoodCostSummary = await _computeFoodCostSummary(
      branchIds,
      prevStart,
      prevEnd,
    );
    final prevWastePct = prevFoodCostSummary.foodCostTotal > 0
        ? (prevWasteCost / prevFoodCostSummary.foodCostTotal) * 100
        : 0.0;
    final delta = wastePct - prevWastePct;

    final wastePctColor = wastePct <= 5
        ? Colors.green
        : wastePct <= 10
            ? Colors.orange
            : Colors.red;

    return _WasteAnalyticsData(
      totalWasteCost: totalWasteCost,
      wasteCount: wasteCount,
      wastePct: wastePct,
      wastePctDelta: delta,
      wastePctColor: wastePctColor,
      groupedWasteSeries: groupedWasteSeries,
      reasonBreakdown: reasonBreakdown,
      dailyWasteSeries: dailyWasteSeries,
      movingAverageSeries: movingAverageSeries,
      topWastedItems: topWastedItems.take(5).toList(),
    );
  }

  Future<_PurchasesAnalyticsData> _loadPurchasesAnalytics(
    List<String> branchIds,
  ) async {
    if (branchIds.isEmpty) return _PurchasesAnalyticsData.empty();
    final purchaseService =
        Provider.of<PurchaseOrderService>(context, listen: false);
    final ingredientService =
        Provider.of<IngredientService>(context, listen: false);

    final pos = await purchaseService.getPurchaseOrdersByRange(
      branchIds,
      start: _dateRange.start,
      end: _dateRange.end,
    );
    final receivedOrPartial = pos.where((po) {
      return po.status == 'received' || po.status == 'partial';
    }).toList();
    final pendingCount = pos.where((po) => po.status == 'pending').length;

    final supplierSpendMap = <String, double>{};
    final leadTimeMap = <String, List<double>>{};
    final frequencyMap = <DateTime, int>{};
    final ingredientLatestSupplierPrice =
        <String, Map<String, _SupplierCostPoint>>{};

    for (final po in pos) {
      final orderDate = po.orderDate;
      final receivedDate = po.receivedDate;
      final supplierName = po.supplierName;
      final status = po.status;
      final total = po.totalAmount;

      if (status == 'received' || status == 'partial') {
        supplierSpendMap[supplierName] =
            (supplierSpendMap[supplierName] ?? 0.0) + total;
      }
      if (status == 'received' && receivedDate != null) {
        final days = receivedDate.difference(orderDate).inHours / 24.0;
        leadTimeMap.putIfAbsent(supplierName, () => []).add(days);
      }
      final bucket = _bucketDate(orderDate, _Grouping.weekly);
      frequencyMap[bucket] = (frequencyMap[bucket] ?? 0) + 1;

      for (final item in po.lineItems) {
        final ingredientId = item.ingredientId;
        if (ingredientId.isEmpty) continue;
        final unitCost = item.unitCost;
        if (unitCost <= 0) continue;
        ingredientLatestSupplierPrice.putIfAbsent(ingredientId, () => {});
        final current =
            ingredientLatestSupplierPrice[ingredientId]![supplierName];
        if (current == null || orderDate.isAfter(current.date)) {
          ingredientLatestSupplierPrice[ingredientId]![supplierName] =
              _SupplierCostPoint(
            supplierName: supplierName,
            unitCost: unitCost,
            date: orderDate,
          );
        }
      }
    }

    final supplierSpend = supplierSpendMap.entries
        .map((e) => _NamedValue(name: e.key, value: e.value))
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final supplierLeadTimes = leadTimeMap.entries
        .map(
          (e) => _SupplierLeadTime(
            supplierName: e.key,
            avgDays: e.value.reduce((a, b) => a + b) / e.value.length,
          ),
        )
        .toList()
      ..sort((a, b) => a.avgDays.compareTo(b.avgDays));

    final orderFrequencySeries = frequencyMap.entries
        .map(
          (e) => _TimeValuePoint(
            date: e.key,
            label: _bucketLabel(e.key, _Grouping.weekly),
            value: e.value.toDouble(),
          ),
        )
        .toList()
      ..sort((a, b) => a.date.compareTo(b.date));

    final ingredients =
        await ingredientService.streamIngredients(branchIds).first;
    final ingredientOptions = ingredients
        .map((i) => _IngredientOption(id: i.id, name: i.name))
        .toList();

    final ingredientPriceBySupplier = <String, List<_SupplierCostPoint>>{};
    ingredientLatestSupplierPrice.forEach((ingredientId, supplierMap) {
      final list = supplierMap.values.toList()
        ..sort((a, b) => a.unitCost.compareTo(b.unitCost));
      if (list.isNotEmpty) {
        final cheapest = list.first.unitCost;
        for (final point in list) {
          point.isCheapest = (point.unitCost - cheapest).abs() < 0.0001;
        }
      }
      ingredientPriceBySupplier[ingredientId] = list;
    });

    return _PurchasesAnalyticsData(
      totalPurchases: pos.fold<double>(
        0.0,
        (sum, po) => sum + po.totalAmount,
      ),
      poCount: pos.length,
      pendingCount: pendingCount,
      receivedOrPartialCount: receivedOrPartial.length,
      supplierSpend: supplierSpend.take(10).toList(),
      supplierLeadTimes: supplierLeadTimes,
      orderFrequencySeries: orderFrequencySeries,
      ingredients: ingredientOptions,
      ingredientPriceBySupplier: ingredientPriceBySupplier,
    );
  }

  Future<_FoodCostSummary> _computeFoodCostSummary(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    if (branchIds.isEmpty) return const _FoodCostSummary(foodCostTotal: 0.0);
    final recipeService = Provider.of<RecipeService>(context, listen: false);
    final orders = await _getOrdersForRange(branchIds, start: start, end: end);
    final menuItemDocs = await _getDocsForBranchScope(
      FirebaseFirestore.instance.collection('menu_items'),
      branchIds,
    );
    final menuById = <String, Map<String, dynamic>>{
      for (final d in menuItemDocs) d.id: d.data(),
    };
    final recipeIds = menuById.values
        .map((m) => (m['recipeId'] ?? '').toString())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final recipes = await recipeService.getRecipesByIds(recipeIds);
    final recipeById = {for (final r in recipes) r.id: r};
    const completedStatuses = {'delivered', 'paid', 'collected', 'served'};
    double total = 0.0;
    for (final order in orders) {
      final status = (order['status'] ?? '').toString().toLowerCase();
      if (!completedStatuses.contains(status)) continue;
      final items = List<Map<String, dynamic>>.from(order['items'] ?? const []);
      for (final item in items) {
        final menuItemId =
            (item['menuItemId'] ?? item['itemId'] ?? '').toString();
        final qty = (item['quantity'] as num?)?.toDouble() ?? 1.0;
        final menu = menuById[menuItemId];

        // ✅ Use persisted dishCost if available
        if (menu != null && menu.containsKey('dishCost')) {
          total += ((menu['dishCost'] as num?)?.toDouble() ?? 0.0) * qty;
        } else {
          final recipeId = (menu?['recipeId'] ?? '').toString();
          if (recipeId.isNotEmpty && recipeById.containsKey(recipeId)) {
            total += recipeById[recipeId]!.totalCost * qty;
          }
        }
      }
    }
    return _FoodCostSummary(foodCostTotal: total);
  }

  List<DateTime> _allDaysInRange(DateTime start, DateTime end) {
    final list = <DateTime>[];
    var cursor = DateTime(start.year, start.month, start.day);
    final last = DateTime(end.year, end.month, end.day);
    while (!cursor.isAfter(last)) {
      list.add(cursor);
      cursor = cursor.isUtc
          ? DateTime.utc(cursor.year, cursor.month, cursor.day + 1)
          : DateTime(cursor.year, cursor.month, cursor.day + 1);
    }
    return list;
  }

  DateTime _bucketDate(DateTime date, _Grouping grouping) {
    switch (grouping) {
      case _Grouping.daily:
        return DateTime(date.year, date.month, date.day);
      case _Grouping.weekly:
        final monday = date.subtract(Duration(days: date.weekday - 1));
        return DateTime(monday.year, monday.month, monday.day);
      case _Grouping.monthly:
        return DateTime(date.year, date.month, 1);
    }
  }

  String _bucketLabel(DateTime date, _Grouping grouping) {
    switch (grouping) {
      case _Grouping.daily:
        return DateFormat('dd MMM').format(date);
      case _Grouping.weekly:
        return 'Wk ${DateFormat('dd MMM').format(date)}';
      case _Grouping.monthly:
        return DateFormat('MMM yyyy').format(date);
    }
  }

  Widget _buildMainAnalyticsTabs() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(30),
      ),
      child: TabBar(
        controller: _tabController,
        isScrollable: false,
        indicator: BoxDecoration(
          borderRadius: BorderRadius.circular(25),
          color: Colors.white,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.15),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        indicatorSize: TabBarIndicatorSize.tab,
        labelColor: Theme.of(context).colorScheme.primary,
        unselectedLabelColor: Colors.white.withValues(alpha: 0.85),
        labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
        unselectedLabelStyle:
            const TextStyle(fontWeight: FontWeight.w500, fontSize: 12),
        dividerColor: Colors.transparent,
        padding: EdgeInsets.zero,
        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
        tabs: const [
          Tab(
            icon: Icon(Icons.trending_up, size: 16),
            text: 'Sales',
            iconMargin: EdgeInsets.only(bottom: 2),
          ),
          Tab(
            icon: Icon(Icons.inventory_2_outlined, size: 16),
            text: 'Inventory',
            iconMargin: EdgeInsets.only(bottom: 2),
          ),
          Tab(
            icon: Icon(Icons.attach_money, size: 16),
            text: 'Food Cost',
            iconMargin: EdgeInsets.only(bottom: 2),
          ),
          Tab(
            icon: Icon(Icons.delete_outline, size: 16),
            text: 'Waste',
            iconMargin: EdgeInsets.only(bottom: 2),
          ),
          Tab(
            icon: Icon(Icons.shopping_cart_outlined, size: 16),
            text: 'Purchases',
            iconMargin: EdgeInsets.only(bottom: 2),
          ),
          Tab(
            icon: Icon(Icons.point_of_sale, size: 16),
            text: 'Registers',
            iconMargin: EdgeInsets.only(bottom: 2),
          ),
        ],
      ),
    );
  }

  /// Compact branch selector for the AppBar
  Widget _buildBranchSelectorButton(
      UserScopeService userScope, BranchFilterService branchFilter) {
    return PopupMenuButton<String?>(
      offset: const Offset(0, 50),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      color: Colors.white,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.location_on_rounded,
                size: 16, color: Colors.white),
            const SizedBox(width: 6),
            Text(
              branchFilter.selectedBranchId == null
                  ? 'All Branches'
                  : branchFilter.getBranchName(branchFilter.selectedBranchId!),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(width: 4),
            const Icon(Icons.expand_more, size: 16, color: Colors.white70),
          ],
        ),
      ),
      itemBuilder: (context) => [
        PopupMenuItem<String?>(
          value: null,
          child: Row(children: [
            Icon(
              branchFilter.selectedBranchId == null
                  ? Icons.check_circle
                  : Icons.circle_outlined,
              size: 18,
              color: branchFilter.selectedBranchId == null
                  ? Colors.deepPurple
                  : Colors.grey,
            ),
            const SizedBox(width: 12),
            const Text('All Branches',
                style: TextStyle(fontWeight: FontWeight.w600)),
          ]),
        ),
        const PopupMenuDivider(),
        ...userScope.branchIds.map((branchId) => PopupMenuItem<String?>(
              value: branchId,
              child: Row(children: [
                Icon(
                  branchFilter.selectedBranchId == branchId
                      ? Icons.check_circle
                      : Icons.circle_outlined,
                  size: 18,
                  color: branchFilter.selectedBranchId == branchId
                      ? Colors.deepPurple
                      : Colors.grey,
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    branchFilter.getBranchName(branchId),
                    style: const TextStyle(fontSize: 14),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ]),
            )),
      ],
      onSelected: (value) => branchFilter.selectBranch(value),
    );
  }

  Widget _buildSalesOrderTypeFilter() {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _buildSalesOrderFilterChip(
                'all', 'All Orders', Icons.dashboard_outlined),
            _buildSalesOrderFilterChip(
                'delivery', 'Delivery', Icons.delivery_dining_outlined),
            _buildSalesOrderFilterChip(
                'takeaway', 'Takeaway', Icons.shopping_bag_outlined),
            _buildSalesOrderFilterChip(
                'pickup', 'Pickup', Icons.storefront_outlined),
            _buildSalesOrderFilterChip(
                'dine_in', 'Dine In', Icons.table_bar_outlined),
            _buildSalesOrderFilterChip(
                'kiosk', 'Kiosk', Icons.touch_app_outlined),
          ],
        ),
      ),
    );
  }

  Widget _buildSalesOrderFilterChip(String value, String label, IconData icon) {
    final isSelected = _selectedOrderType == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: FilterChip(
        selected: isSelected,
        label: Text(label),
        avatar: Icon(icon,
            size: 18, color: isSelected ? Colors.white : Colors.deepPurple),
        selectedColor: Colors.deepPurple,
        labelStyle: TextStyle(
          color: isSelected ? Colors.white : Colors.deepPurple,
          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
        ),
        onSelected: (bool selected) {
          if (selected) {
            setState(() {
              _selectedOrderType = value;
            });
          }
        },
      ),
    );
  }

  // Branch selector dropdown (kept for reference, not used currently)
  Widget _buildBranchSelector(
      UserScopeService userScope, BranchFilterService branchFilter) {
    return Container(
      margin: const EdgeInsets.only(right: 16),
      child: PopupMenuButton<String>(
        offset: const Offset(0, 50),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.deepPurple.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(25),
            border: Border.all(
                color: Colors.deepPurple.withValues(alpha: 0.4), width: 1.5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.store_rounded, size: 20, color: Colors.deepPurple),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 150),
                child: Text(
                  branchFilter.selectedBranchId == null
                      ? 'All Branches'
                      : branchFilter
                          .getBranchName(branchFilter.selectedBranchId!),
                  style: const TextStyle(
                    color: Colors.deepPurple,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.keyboard_arrow_down_rounded,
                  color: Colors.deepPurple, size: 24),
            ],
          ),
        ),
        itemBuilder: (context) => [
          PopupMenuItem<String>(
            value: BranchFilterService.allBranchesValue,
            child: Row(children: [
              Icon(
                  branchFilter.selectedBranchId == null
                      ? Icons.check_circle
                      : Icons.circle_outlined,
                  size: 20,
                  color: branchFilter.selectedBranchId == null
                      ? Colors.deepPurple
                      : Colors.grey),
              const SizedBox(width: 12),
              const Text('All Branches', style: TextStyle(fontSize: 15)),
            ]),
          ),
          const PopupMenuDivider(),
          ...userScope.branchIds.map((branchId) => PopupMenuItem<String>(
                value: branchId,
                child: Row(children: [
                  Icon(
                      branchFilter.selectedBranchId == branchId
                          ? Icons.check_circle
                          : Icons.circle_outlined,
                      size: 20,
                      color: branchFilter.selectedBranchId == branchId
                          ? Colors.deepPurple
                          : Colors.grey),
                  const SizedBox(width: 12),
                  Flexible(
                      child: Text(branchFilter.getBranchName(branchId),
                          style: const TextStyle(fontSize: 15),
                          overflow: TextOverflow.ellipsis)),
                ]),
              )),
        ],
        onSelected: (value) => branchFilter.selectBranch(value),
      ),
    );
  }

  Widget _buildDateRangeSelector() {
    return Column(
      children: [
        // Quick Presets Row
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _buildDatePresetChip('Last 24h', const Duration(hours: 24)),
              const SizedBox(width: 8),
              _buildDatePresetChip('Last 7 Days', const Duration(days: 7)),
              const SizedBox(width: 8),
              _buildDatePresetChip('Last 15 Days', const Duration(days: 15)),
              const SizedBox(width: 8),
              _buildDatePresetChip('Last 30 Days', const Duration(days: 30)),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // Custom Date Range Selector
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [Colors.deepPurple.shade400, Colors.deepPurple.shade600],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: Colors.deepPurple.withValues(alpha: 0.3),
                blurRadius: 15,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () async {
                    final newRange = await showDateRangePicker(
                      context: context,
                      initialDateRange: _dateRange,
                      firstDate: DateTime(2020),
                      lastDate:
                          TimeUtils.nowQatar().add(const Duration(days: 1)),
                      builder: (context, child) {
                        return Theme(
                          data: Theme.of(context).copyWith(
                            colorScheme: const ColorScheme.light(
                              primary: Colors.deepPurple,
                              onPrimary: Colors.white,
                              onSurface: Colors.black87,
                            ),
                          ),
                          child: child!,
                        );
                      },
                    );
                    if (newRange != null) {
                      setState(() {
                        _dateRange = DateTimeRange(
                          start: TimeUtils.startOfRestaurantDay(newRange.start),
                          end: TimeUtils.endOfRestaurantDay(newRange.end),
                        );
                      });
                    }
                  },
                  child: Row(
                    children: [
                      const Icon(Icons.calendar_today_outlined,
                          color: Colors.white, size: 20),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Custom Range',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${DateFormat('MMM dd, yyyy').format(_dateRange.start)} - ${DateFormat('MMM dd, yyyy').format(_dateRange.end)}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: InkWell(
                  onTap: () {
                    setState(() {
                      final now = TimeUtils.nowQatar();
                      _dateRange = DateTimeRange(
                        start: TimeUtils.startOfRestaurantDay(
                            now.subtract(const Duration(days: 7))),
                        end: TimeUtils.endOfRestaurantDay(now),
                      );
                    });
                  },
                  child: const Icon(
                    Icons.refresh_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDatePresetChip(String label, Duration duration) {
    final now = TimeUtils.nowQatar();
    final presetStart = now.subtract(duration);
    final isSelected = _dateRange.start.day == presetStart.day &&
        _dateRange.start.month == presetStart.month &&
        _dateRange.start.year == presetStart.year;

    return ActionChip(
      label: Text(label),
      backgroundColor: isSelected ? Colors.deepPurple : Colors.grey[200],
      labelStyle: TextStyle(
        color: isSelected ? Colors.white : Colors.deepPurple,
        fontWeight: FontWeight.w600,
        fontSize: 12,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: isSelected ? Colors.deepPurple : Colors.grey.shade300,
        ),
      ),
      onPressed: () {
        setState(() {
          _dateRange = DateTimeRange(
            start: TimeUtils.startOfRestaurantDay(presetStart),
            end: TimeUtils.endOfRestaurantDay(now),
          );
        });
      },
    );
  }

  Widget _buildAOVCard(List<String> branchIds) {
    return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
      stream: _getOrderDocsStream(branchIds),
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const SizedBox.shrink();
        final orders = snapshot.data ?? [];

        if (orders.isEmpty) return const SizedBox.shrink();

        double totalRevenue = 0;
        int billableOrders = 0;
        for (var doc in orders) {
          final data = doc.data();
          if (!AppConstants.isRevenueOrder(data)) continue;
          totalRevenue += _extractOrderTotal(data);
          billableOrders++;
        }

        final aov = billableOrders > 0 ? totalRevenue / billableOrders : 0.0;

        return _buildMetricCard(
          'Average Order Value (AOV)',
          'QAR ${aov.toStringAsFixed(2)}',
          Icons.shopping_bag_outlined,
          Colors.orange,
        );
      },
    );
  }

  Widget _buildAnalyticsOverviewCards(List<String> branchIds) {
    return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
      stream: _getOrderDocsStream(branchIds),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }

        final orders = snapshot.data ?? [];
        final totalOrders = orders.length;

        // Align completed/billable status set with AppConstants.isRevenueOrder
        const completedStatuses = {
          'delivered',
          'paid',
          'collected',
          'served',
          'completed',
          'done',
          'settled',
          'closed',
          'pickedup',
          'picked_up',
        };

        // Count orders by status and collect them for detail view
        int cancelledCount = 0;
        int refundedCount = 0;
        int completedCount = 0;
        List<QueryDocumentSnapshot<Map<String, dynamic>>> cancelledOrders = [];
        List<QueryDocumentSnapshot<Map<String, dynamic>>> refundedOrders = [];
        List<QueryDocumentSnapshot<Map<String, dynamic>>> completedOrders = [];

        for (var doc in orders) {
          final data = doc.data();
          final status = (data['status'] as String?)?.toLowerCase() ?? '';
          if (status == 'cancelled') {
            cancelledCount++;
            cancelledOrders.add(doc);
          } else if (status == 'refunded') {
            refundedCount++;
            refundedOrders.add(doc);
          } else if (completedStatuses.contains(status)) {
            completedCount++;
            completedOrders.add(doc);
          }
        }

        // Calculate revenue only from completed orders
        final totalRevenue = orders.fold<double>(
          0,
          (sum, doc) {
            final data = doc.data();
            final status = (data['status'] as String?)?.toLowerCase() ?? '';
            if (completedStatuses.contains(status)) {
              return sum + _extractOrderTotal(data);
            }
            return sum;
          },
        );
        final avgOrderValue =
            completedCount > 0 ? totalRevenue / completedCount : 0;

        return Column(
          children: [
            // First row: Total Orders, Revenue, Avg Order
            Row(
              children: [
                Expanded(
                  child: _buildMetricCard(
                    'Total Orders',
                    totalOrders.toString(),
                    Icons.receipt_long_outlined,
                    Colors.blue,
                    onTap: () => _showOrdersDetailDialog(
                      context,
                      'All Orders',
                      orders,
                      Colors.blue,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: _buildMetricCard(
                    'Revenue',
                    'QAR ${totalRevenue.toStringAsFixed(0)}',
                    Icons.attach_money_outlined,
                    Colors.green,
                    onTap: () => _showOrdersDetailDialog(
                      context,
                      'Completed Orders',
                      completedOrders,
                      Colors.green,
                      showRevenue: true,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: _buildMetricCard(
                    'Avg Order',
                    'QAR ${avgOrderValue.toStringAsFixed(0)}',
                    Icons.trending_up_outlined,
                    Colors.orange,
                    onTap: () => _showOrdersDetailDialog(
                      context,
                      'Completed Orders',
                      completedOrders,
                      Colors.orange,
                      showRevenue: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            // Second row: Cancelled and Refunded Orders
            Row(
              children: [
                Expanded(
                  child: _buildMetricCard(
                    'Cancelled',
                    cancelledCount.toString(),
                    Icons.cancel_outlined,
                    Colors.red,
                    onTap: () => _showOrdersDetailDialog(
                      context,
                      'Cancelled Orders',
                      cancelledOrders,
                      Colors.red,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: _buildMetricCard(
                    'Refunded',
                    refundedCount.toString(),
                    Icons.money_off_outlined,
                    Colors.purple,
                    onTap: () => _showOrdersDetailDialog(
                      context,
                      'Refunded Orders',
                      refundedOrders,
                      Colors.purple,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                // Percentage of problematic orders
                Expanded(
                  child: _buildMetricCard(
                    'Problem Rate',
                    totalOrders > 0
                        ? '${((cancelledCount + refundedCount) / totalOrders * 100).toStringAsFixed(1)}%'
                        : '0%',
                    Icons.warning_amber_outlined,
                    Colors.amber,
                    onTap: () => _showOrdersDetailDialog(
                      context,
                      'Problematic Orders',
                      [...cancelledOrders, ...refundedOrders],
                      Colors.amber,
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _buildRevenueGrowthIndicator(List<String> branchIds) {
    final duration = _dateRange.end.difference(_dateRange.start);
    final prevStart = _dateRange.start.subtract(duration);
    final prevEnd = _dateRange.start;

    return FutureBuilder<double>(
      future: _getTotalRevenueForRange(branchIds, prevStart, prevEnd),
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const SizedBox.shrink();

        final prevRevenue = snapshot.data!;
        return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
          stream: _getOrderDocsStream(branchIds),
          builder: (context, currentSnap) {
            final currentRevenue =
                (currentSnap.data ?? []).fold<double>(0, (sum, doc) {
              final data = doc.data();
              final status = (data['status'] as String?)?.toLowerCase() ?? '';
              const completedStatuses = {
                'delivered',
                'paid',
                'collected',
                'served'
              };
              if (!completedStatuses.contains(status)) return sum;
              return sum + _extractOrderTotal(data);
            });

            double growth = 0;
            if (prevRevenue > 0) {
              growth = ((currentRevenue - prevRevenue) / prevRevenue) * 100;
            }

            final isPositive = growth >= 0;
            return Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: isPositive
                      ? [Colors.green.shade700, Colors.green.shade500]
                      : [Colors.red.shade700, Colors.red.shade500],
                ),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: (isPositive ? Colors.green : Colors.red)
                        .withValues(alpha: 0.3),
                    blurRadius: 12,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      isPositive ? Icons.trending_up : Icons.trending_down,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Revenue Growth',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.9),
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${isPositive ? '+' : ''}${growth.toStringAsFixed(1)}%',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 28,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        'vs Prev Period',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.7),
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'QAR ${prevRevenue.toStringAsFixed(0)}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildCustomerRetentionCard(List<String> branchIds) {
    return _buildChartCard(
      height: 200,
      child: StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
        stream: _getOrderDocsStream(branchIds),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final orders = snapshot.data ?? [];
          final userOrderCounts = <String, int>{};

          for (var doc in orders) {
            final data = doc.data();
            final userId = data['userId'] as String? ??
                data['customerPhone'] as String? ??
                data['userEmail'] as String? ??
                '';
            if (userId.isNotEmpty) {
              userOrderCounts[userId] = (userOrderCounts[userId] ?? 0) + 1;
            }
          }

          int repeatCount = 0;
          int newCount = 0;
          userOrderCounts.forEach((_, count) {
            if (count > 1)
              repeatCount++;
            else
              newCount++;
          });

          final total = repeatCount + newCount;
          final retentionRate = total > 0 ? (repeatCount / total * 100) : 0;

          return Row(
            children: [
              Expanded(
                flex: 3,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Customer Retention',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${retentionRate.toStringAsFixed(1)}% of customers returned',
                      style: TextStyle(color: Colors.grey[600], fontSize: 13),
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        _buildRetentionMetric('New', newCount, Colors.blue),
                        const SizedBox(width: 24),
                        _buildRetentionMetric(
                            'Returning', repeatCount, Colors.deepPurple),
                      ],
                    ),
                  ],
                ),
              ),
              Expanded(
                flex: 2,
                child: SfCircularChart(
                  series: <CircularSeries>[
                    PieSeries<_PieData, String>(
                      dataSource: [
                        _PieData('New', newCount.toDouble(), Colors.blue),
                        _PieData('Returning', repeatCount.toDouble(),
                            Colors.deepPurple),
                      ],
                      xValueMapper: (_PieData data, _) => data.xData,
                      yValueMapper: (_PieData data, _) => data.yData,
                      pointColorMapper: (_PieData data, _) => data.color,
                      radius: '80%',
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

  Widget _buildRetentionMetric(String label, int value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
              color: Colors.grey[500],
              fontSize: 11,
              fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 4),
        Text(
          value.toString(),
          style: TextStyle(
              color: color, fontSize: 20, fontWeight: FontWeight.w900),
        ),
      ],
    );
  }

  Widget _buildDineInGuestStatsCard(List<String> branchIds) {
    return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
      stream: _getOrderDocsStream(branchIds),
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const SizedBox.shrink();
        final orders = snapshot.data ?? [];

        if (orders.isEmpty) return const SizedBox.shrink();

        int totalGuests = 0;
        double totalRevenue = 0.0;
        int dineInOrders = 0;

        for (var doc in orders) {
          final data = doc.data();
          if (data['status'] == 'cancelled') continue;

          final type = AppConstants.normalizeOrderType(data['Order_type']?.toString()).toLowerCase();
          if (type == AppConstants.orderTypeDineIn) {
            dineInOrders++;

            // Extract guest count
            final rawGuest = data['guestCount'] ?? data['numberOfGuests'];
            int count = 0;
            if (rawGuest is num) {
              count = rawGuest.toInt();
            } else if (rawGuest is String) {
              count = int.tryParse(rawGuest) ?? 0;
            }
            final gCount = count > 0 ? count : 1;
            totalGuests += gCount;
            totalRevenue += (data['totalAmount'] as num?)?.toDouble() ?? 0.0;
          }
        }

        if (dineInOrders == 0) return const SizedBox.shrink();

        final avgSpend = totalGuests > 0 ? totalRevenue / totalGuests : 0.0;

        return _buildChartCard(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.indigo.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(Icons.people_outline_rounded, color: Colors.indigo, size: 20),
                    ),
                    const SizedBox(width: 12),
                    const Text(
                      'Dine-in Customer Stats',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'TOTAL GUESTS',
                            style: TextStyle(
                              fontSize: 10,
                              color: Colors.grey[500],
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '$totalGuests',
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Across $dineInOrders orders',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey[600],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(width: 1, height: 40, color: Colors.grey[200]),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'AVG SPEND / GUEST',
                            style: TextStyle(
                              fontSize: 10,
                              color: Colors.grey[500],
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'QAR ${avgSpend.toStringAsFixed(2)}',
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Revenue: QAR ${totalRevenue.toStringAsFixed(0)}',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey[600],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<double> _getTotalRevenueForRange(
      List<String> branchIds, DateTime start, DateTime end) async {
    final orders = await _getOrderDocsForRange(branchIds, start, end);
    return orders.fold<double>(0, (sum, doc) {
      final data = doc.data();
      final status = (data['status'] as String?)?.toLowerCase() ?? '';
      const completedStatuses = {'delivered', 'paid', 'collected', 'served'};
      if (!completedStatuses.contains(status)) return sum;
      return sum + ((data['totalAmount'] as num?)?.toDouble() ?? 0);
    });
  }

  Widget _buildPaymentMethodBreakdown(List<String> branchIds) {
    return _buildChartCard(
      height: 350,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Revenue by Payment Method',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: StreamBuilder<
                List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
              stream: _getOrderDocsStream(branchIds),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                final methodCounts = <String, double>{};
                double totalRev = 0;

                for (var doc in snapshot.data ?? []) {
                  final data = doc.data();
                  final status =
                      (data['status'] as String?)?.toLowerCase() ?? '';
                  const completedStatuses = {
                    'delivered',
                    'paid',
                    'collected',
                    'served',
                    'completed',
                    'done',
                    'settled',
                    'closed',
                    'pickedup',
                    'picked_up',
                  };
                  if (!completedStatuses.contains(status)) continue;

                  final orderNetTotal = _extractOrderTotal(data);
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
                  final rawPayments = data['payments'];
                  final slices = <MapEntry<String, double>>[];
                  if (rawPayments is List && rawPayments.isNotEmpty) {
                    for (final rawP in rawPayments) {
                      if (rawP is! Map) continue;
                      final p = Map<String, dynamic>.from(rawP);
                      final ps = (p['status'] ?? '').toString().toLowerCase().trim();
                      if (inactiveStates.contains(ps)) continue;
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
                        final pm = Map<String, dynamic>.from(part);
                        final pms = (pm['status'] ?? '').toString().toLowerCase().trim();
                        if (inactiveStates.contains(pms)) continue;
                        var m = (pm['method'] ?? pm['paymentMethod'] ?? 'other')
                            .toString()
                            .toLowerCase()
                            .trim();
                        if (ProfitLossService.isPointsOrLoyaltyMethod(m)) {
                          m = 'points';
                        }
                        final applied = (pm['appliedAmount'] as num?)?.toDouble();
                        final amt = (pm['amount'] as num?)?.toDouble() ?? 0.0;
                        final chg = (pm['change'] as num?)?.toDouble() ?? 0.0;
                        final slice = (applied != null && applied.isFinite)
                            ? applied
                            : ((amt.isFinite ? amt : 0.0) - (chg.isFinite ? chg : 0.0));
                        if (slice > 0) slices.add(MapEntry(m, slice));
                      }
                    }
                  }
                  if (slices.isNotEmpty) {
                    final sum = slices.fold<double>(0.0, (a, e) => a + e.value);
                    final scale = (orderNetTotal > 0 && sum > orderNetTotal + 0.01 && sum > 0)
                        ? orderNetTotal / sum
                        : 1.0;
                    for (final s in slices) {
                      final adj = s.value * scale;
                      methodCounts[s.key] = (methodCounts[s.key] ?? 0) + adj;
                      totalRev += adj;
                    }
                  } else {
                    var method =
                        (data['paymentMethod'] as String?)?.toLowerCase() ??
                            'unknown';
                    if (ProfitLossService.isPointsOrLoyaltyMethod(method)) {
                      method = 'points';
                    }
                    if (orderNetTotal > 0) {
                      methodCounts[method] =
                          (methodCounts[method] ?? 0) + orderNetTotal;
                      totalRev += orderNetTotal;
                    }
                  }
                }

                if (totalRev == 0) {
                  return _buildEmptyState(
                    icon: Icons.payments_outlined,
                    message: 'No payment data found.',
                  );
                }

                final chartData = methodCounts.entries
                    .map((e) => _PieData(
                        e.key.toUpperCase(), e.value, _getPaymentColor(e.key)))
                    .toList();

                return SfCircularChart(
                  legend: const Legend(
                      isVisible: true, position: LegendPosition.right),
                  series: <CircularSeries>[
                    DoughnutSeries<_PieData, String>(
                      dataSource: chartData,
                      xValueMapper: (_PieData data, _) => data.xData,
                      yValueMapper: (_PieData data, _) => data.yData,
                      pointColorMapper: (_PieData data, _) => data.color,
                      dataLabelMapper: (_PieData data, _) =>
                          '${(data.yData / totalRev * 100).toStringAsFixed(0)}%',
                      dataLabelSettings:
                          const DataLabelSettings(isVisible: true),
                      innerRadius: '65%',
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeakHoursChart(List<String> branchIds) {
    return _buildChartCard(
      height: 300,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Order Volume by Hour',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: StreamBuilder<
                List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
              stream: _getOrderDocsStream(branchIds),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                final hourlyCounts = List.generate(24, (index) => 0);
                for (var doc in snapshot.data ?? []) {
                  final data = doc.data();
                  final timestamp = data['timestamp'] as Timestamp?;
                  if (timestamp != null) {
                    final hour = timestamp.toDate().hour;
                    hourlyCounts[hour]++;
                  }
                }

                final chartData = List.generate(
                    24,
                    (i) => _TimeValuePoint(
                        date: TimeUtils.nowQatar(),
                        label: '${i.toString().padLeft(2, '0')}:00',
                        value: hourlyCounts[i].toDouble()));

                return SfCartesianChart(
                  plotAreaBorderWidth: 0,
                  primaryXAxis: CategoryAxis(
                      majorGridLines: const MajorGridLines(width: 0)),
                  primaryYAxis: NumericAxis(
                      majorGridLines: const MajorGridLines(width: 0.5)),
                  series: <CartesianSeries>[
                    ColumnSeries<_TimeValuePoint, String>(
                      dataSource: chartData,
                      xValueMapper: (p, _) => p.label,
                      yValueMapper: (p, _) => p.value,
                      color: Colors.deepPurple,
                      borderRadius:
                          const BorderRadius.vertical(top: Radius.circular(4)),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInventoryCategoryChart(Map<String, double> categoryData) {
    final total = categoryData.values.fold<double>(0, (sum, v) => sum + v);
    if (total == 0) return const SizedBox.shrink();

    final chartData = categoryData.entries
        .map((e) => _PieData(e.key, e.value, _getCategoryColor(e.key)))
        .toList();

    return _buildChartCard(
      height: 350,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Stock Value by Category',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: SfCircularChart(
              legend:
                  const Legend(isVisible: true, position: LegendPosition.right),
              series: <CircularSeries>[
                DoughnutSeries<_PieData, String>(
                  dataSource: chartData,
                  xValueMapper: (_PieData data, _) => data.xData,
                  yValueMapper: (_PieData data, _) => data.yData,
                  pointColorMapper: (_PieData data, _) => data.color,
                  dataLabelMapper: (_PieData data, _) =>
                      '${(data.yData / total * 100).toStringAsFixed(0)}%',
                  dataLabelSettings: const DataLabelSettings(isVisible: true),
                  innerRadius: '65%',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Color _getPaymentColor(String method) {
    switch (method.toLowerCase()) {
      case 'cash':
        return Colors.green.shade400;
      case 'card':
      case 'visa':
      case 'mastercard':
        return Colors.blue.shade400;
      case 'online':
        return Colors.purple.shade400;
      case 'points':
      case 'wallet':
      case 'points / wallet':
      case 'wallet_points':
        return const Color(0xFFF59E0B);
      default:
        return Colors.grey.shade400;
    }
  }

  Color _getCategoryColor(String category) {
    final colors = [
      Colors.blue,
      Colors.green,
      Colors.orange,
      Colors.purple,
      Colors.teal,
      Colors.pink,
      Colors.indigo,
      Colors.amber
    ];
    return colors[category.hashCode % colors.length];
  }

  Widget _buildMetricCard(
      String title, String value, IconData icon, Color color,
      {VoidCallback? onTap}) {
    final colors = context.appColors;

    final Widget frontCard = Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.18)),
        boxShadow: colors.panelShadow(blur: 14, y: 5),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  color.withValues(alpha: 0.15),
                  color.withValues(alpha: 0.05),
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(height: 10),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              textAlign: TextAlign.center,
              overflow: TextOverflow.visible,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: color,
                letterSpacing: -0.5,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11,
              color: colors.textMuted,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );

    final Widget backCard = Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.18)),
        boxShadow: colors.panelShadow(blur: 14, y: 5),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            title.toUpperCase(),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.bold,
              color: color,
              letterSpacing: 1.0,
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: Text(
                  _getMobileCardExplanation(title),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10,
                    color: colors.textSecondary,
                    height: 1.3,
                  ),
                ),
              ),
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 24,
              child: TextButton(
                onPressed: onTap,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  backgroundColor: color.withValues(alpha: 0.1),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  'View Details',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    color: color,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    return SizedBox(
      height: 135,
      child: FlippableCard(
        front: frontCard,
        back: backCard,
      ),
    );
  }

  /// Shows a professional dialog with filtered order details
  void _showOrdersDetailDialog(
    BuildContext context,
    String title,
    List<QueryDocumentSnapshot> orders,
    Color themeColor, {
    bool showRevenue = false,
  }) {
    // Sort orders by timestamp (most recent first)
    final sortedOrders = List<QueryDocumentSnapshot>.from(orders);
    sortedOrders.sort((a, b) {
      final aTime =
          (a.data() as Map<String, dynamic>)['timestamp'] as Timestamp?;
      final bTime =
          (b.data() as Map<String, dynamic>)['timestamp'] as Timestamp?;
      if (aTime == null || bTime == null) return 0;
      return bTime.compareTo(aTime);
    });

    // Calculate total if showing revenue
    double totalAmount = 0;
    if (showRevenue) {
      for (var doc in sortedOrders) {
        final data = doc.data() as Map<String, dynamic>;
        totalAmount += (data['totalAmount'] as num?)?.toDouble() ?? 0;
      }
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.75,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        builder: (context, scrollController) => Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            children: [
              // Handle bar
              Container(
                margin: const EdgeInsets.only(top: 12),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              // Header
              Padding(
                padding: const EdgeInsets.all(20),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: themeColor.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(Icons.receipt_long_rounded,
                          color: themeColor, size: 24),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                              color: themeColor,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${sortedOrders.length} orders',
                            style: TextStyle(
                              fontSize: 14,
                              color: Colors.grey[600],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (showRevenue)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 8),
                        decoration: BoxDecoration(
                          color: themeColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          'QAR ${totalAmount.toStringAsFixed(2)}',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: themeColor,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(Icons.close_rounded, color: Colors.grey[600]),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              // Orders list
              Expanded(
                child: sortedOrders.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.inbox_outlined,
                                size: 64, color: Colors.grey[300]),
                            const SizedBox(height: 16),
                            Text(
                              'No orders found',
                              style: TextStyle(
                                  color: Colors.grey[500], fontSize: 16),
                            ),
                          ],
                        ),
                      )
                    : ListView.builder(
                        controller: scrollController,
                        padding: const EdgeInsets.all(16),
                        itemCount: sortedOrders.length,
                        itemBuilder: (context, index) {
                          final doc = sortedOrders[index];
                          final data = doc.data() as Map<String, dynamic>;
                          return _buildOrderDetailCard(
                              data, themeColor, doc.id);
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Builds a professional order detail card
  Widget _buildOrderDetailCard(
      Map<String, dynamic> data, Color themeColor, String orderId) {
    final status = (data['status'] as String?) ?? 'unknown';
    final orderType = (data['Order_type'] as String?) ?? 'unknown';
    final totalAmount = (data['totalAmount'] as num?)?.toDouble() ?? 0;
    final timestamp = data['timestamp'] as Timestamp?;
    final dailyOrderNumber =
        OrderNumberHelper.getDisplayNumber(data, orderId: orderId);
    final items = List<Map<String, dynamic>>.from(data['items'] ?? []);
    final customerName = data['customerName'] as String? ?? '';
    final customerPhone = data['customerPhone'] as String? ?? '';

    // Format date
    String formattedDate = 'N/A';
    String formattedTime = 'N/A';
    if (timestamp != null) {
      final date = timestamp.toDate();
      formattedDate = DateFormat('MMM dd, yyyy').format(date);
      formattedTime = DateFormat('hh:mm a').format(date);
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey[200]!),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          leading: Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              color: _getStatusColor(status).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Center(
              child: Text(
                dailyOrderNumber == OrderNumberHelper.loadingText ||
                        dailyOrderNumber.startsWith('#')
                    ? dailyOrderNumber
                    : '#$dailyOrderNumber',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  color: _getStatusColor(status),
                ),
              ),
            ),
          ),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  'QAR ${totalAmount.toStringAsFixed(2)}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
              _buildStatusBadge(status),
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.access_time, size: 14, color: Colors.grey[500]),
                    const SizedBox(width: 4),
                    Text(
                      '$formattedDate • $formattedTime',
                      style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                    ),
                  ],
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.grey[100],
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _formatOrderType(orderType),
                    style: TextStyle(fontSize: 11, color: Colors.grey[700]),
                  ),
                ),
              ],
            ),
          ),
          children: [
            // Customer info
            if (customerName.isNotEmpty || customerPhone.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey[50],
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(Icons.person_outline,
                        size: 18, color: Colors.grey[600]),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        customerName.isNotEmpty ? customerName : 'Customer',
                        style: const TextStyle(fontWeight: FontWeight.w500),
                      ),
                    ),
                    if (customerPhone.isNotEmpty)
                      Text(
                        customerPhone,
                        style: TextStyle(color: Colors.grey[600], fontSize: 13),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            // Items list
            Container(
              decoration: BoxDecoration(
                color: Colors.grey[50],
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                    child: Row(
                      children: [
                        Icon(Icons.shopping_bag_outlined,
                            size: 16, color: Colors.grey[600]),
                        const SizedBox(width: 8),
                        Text(
                          'Items (${items.length})',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                            color: Colors.grey[700],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  ...items.map((item) => Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        child: Row(
                          children: [
                            Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: themeColor.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Center(
                                child: Text(
                                  '${item['quantity'] ?? 1}x',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: themeColor,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                item['name'] ?? 'Unknown Item',
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                            Builder(
                              builder: (context) {
                                // Use discountedPrice if available for accurate display
                                final originalPrice =
                                    (item['price'] as num?)?.toDouble() ?? 0;
                                final discountedPrice =
                                    (item['discountedPrice'] as num?)
                                        ?.toDouble();
                                final effectivePrice =
                                    (discountedPrice != null &&
                                            discountedPrice > 0)
                                        ? discountedPrice
                                        : originalPrice;
                                final quantity =
                                    (item['quantity'] as num?)?.toInt() ?? 1;
                                return Text(
                                  'QAR ${(effectivePrice * quantity).toStringAsFixed(2)}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey[700],
                                    fontWeight: FontWeight.w500,
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      )),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Returns color based on order status
  Color _getStatusColor(String status) {
    final s = AppConstants.normalizeStatus(status);
    switch (s) {
      case AppConstants.statusDelivered:
      case AppConstants.statusPaid:
      case AppConstants.statusCollected:
      case AppConstants.statusServed:
        return Colors.green;
      case AppConstants.statusPreparing:
        return Colors.orange;
      case AppConstants.statusPrepared:
        return Colors.blue;
      case AppConstants.statusCancelled:
        return Colors.red;
      case AppConstants.statusRefunded:
        return Colors.purple;
      case AppConstants.statusPending:
        return Colors.amber;
      default:
        return Colors.grey;
    }
  }

  /// Builds a status badge widget
  Widget _buildStatusBadge(String status) {
    final color = _getStatusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        status.toUpperCase(),
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
  }

  /// Formats order type for display
  String _formatOrderType(String type) {
    if (type.toLowerCase() == 'dine_in') return 'Dine In';
    if (type.toLowerCase() == 'kiosk') return 'Kiosk';
    return type.isNotEmpty
        ? type[0].toUpperCase() + type.substring(1).toLowerCase()
        : 'Unknown';
  }

  Widget _buildProfitabilityList(List<_NamedValue> items) {
    if (items.isEmpty) {
      return _buildEmptyState(
        icon: Icons.restaurant_menu_rounded,
        message: 'No sales data to calculate profitability.',
      );
    }

    return _buildChartCard(
      child: Column(
        children: items.map((item) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.star_rounded,
                      color: Colors.green, size: 16),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.name,
                          style: const TextStyle(fontWeight: FontWeight.bold),),
                      Text('Net Profit Contribution',
                          style:
                              TextStyle(color: Colors.grey[500], fontSize: 11),),
                    ],
                  ),
                ),
                Text(
                  'QAR ${item.value.toStringAsFixed(0)}',
                  style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      color: Colors.green,
                      fontSize: 16),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget buildSectionHeader(String title, IconData icon) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF7C4DFF), Color(0xFF4A148C)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(12),
            boxShadow: [
              BoxShadow(
                color: Colors.deepPurple.withValues(alpha: 0.25),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Icon(icon, color: Colors.white, size: 20),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF1A1A2E),
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 4),
              Container(
                height: 3,
                width: 40,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF7C4DFF), Color(0xFFB388FF)],
                  ),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSalesChart(List<String> branchIds) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: SizedBox(
          height: 300,
          child:
              StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
            stream: _getOrderDocsStream(branchIds),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }

              final orders = snapshot.data ?? [];
              if (orders.isEmpty) {
                return _buildEmptyState(
                  icon: Icons.bar_chart_outlined,
                  message: 'No sales data available for this range.',
                );
              }

              // Aggregate sales by day
              final ordersByDay = orders.fold<Map<DateTime, double>>(
                {},
                (map, doc) {
                  final data = doc.data();
                  final timestamp = data['timestamp'] as Timestamp;
                  final date = timestamp.toDate();
                  final day = DateTime(date.year, date.month, date.day);
                  final total = (data['totalAmount'] as num?)?.toDouble() ?? 0;
                  map[day] = (map[day] ?? 0) + total;
                  return map;
                },
              );

              // Generate all days in the range
              final List<DateTime> allDays = [];
              DateTime current = DateTime(_dateRange.start.year,
                  _dateRange.start.month, _dateRange.start.day);
              final end = DateTime(_dateRange.end.year, _dateRange.end.month,
                      _dateRange.end.day)
                  .add(const Duration(days: 1));

              while (current.isBefore(end)) {
                allDays.add(current);
                current = current.isUtc
                    ? DateTime.utc(current.year, current.month, current.day + 1)
                    : DateTime(current.year, current.month, current.day + 1);
              }

              // Prepare chart data
              final chartData = allDays.map((day) {
                return SalesData(
                  day,
                  ordersByDay[day] ?? 0,
                  DateFormat('MMM dd').format(day),
                );
              }).toList();

              return SfCartesianChart(
                primaryXAxis: CategoryAxis(
                  majorGridLines: const MajorGridLines(width: 0),
                  axisLine: const AxisLine(width: 0),
                  labelStyle: TextStyle(color: Colors.black87, fontSize: 12),
                ),
                primaryYAxis: NumericAxis(
                  title: AxisTitle(
                    text: 'Sales Amount (QAR)',
                    textStyle: TextStyle(
                        color: Colors.black87, fontWeight: FontWeight.bold),
                  ),
                  majorGridLines:
                      const MajorGridLines(width: 0.5, color: Colors.grey),
                  axisLine: const AxisLine(width: 0),
                  labelStyle: TextStyle(color: Colors.black87, fontSize: 12),
                ),
                tooltipBehavior: TooltipBehavior(
                  enable: true,
                  header: '',
                  canShowMarker: false,
                  animationDuration: 0,
                  color: Colors.deepPurpleAccent,
                  textStyle: const TextStyle(color: Colors.white, fontSize: 14),
                  format: 'QAR point.y',
                ),
                series: <CartesianSeries<SalesData, String>>[
                  ColumnSeries<SalesData, String>(
                    dataSource: chartData,
                    xValueMapper: (SalesData sales, _) => sales.label,
                    yValueMapper: (SalesData sales, _) => sales.amount,
                    gradient: LinearGradient(
                      colors: [
                        Colors.deepPurple.shade300,
                        Colors.deepPurple.shade600,
                      ],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                    borderRadius: BorderRadius.circular(8),
                    width: 0.7,
                    animationDuration: 1000,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildTopItemsList(List<String> branchIds) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
          stream: _getOrderDocsStream(branchIds),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }

            final orders = snapshot.data ?? [];
            if (orders.isEmpty) {
              return _buildEmptyState(
                icon: Icons.restaurant_menu_outlined,
                message: 'No items sold in selected range.',
              );
            }

            // Only count items from completed orders
            const completedStatuses = {
              'delivered',
              'paid',
              'collected',
              'served'
            };
            final itemCounts = <String, int>{};
            final itemRevenue = <String, double>{};

            for (var doc in orders) {
              final data = doc.data();
              final status = (data['status'] as String?)?.toLowerCase() ?? '';

              // Skip non-completed orders
              if (!completedStatuses.contains(status)) continue;

              final items =
                  List<Map<String, dynamic>>.from(data['items'] ?? []);

              for (var item in items) {
                final itemName = item['name'] ?? 'Unknown Item';
                final quantity = (item['quantity'] as num?)?.toInt() ?? 1;
                // Use discountedPrice if available, otherwise fall back to regular price
                // This ensures revenue calculations match actual amounts charged
                final originalPrice = (item['price'] as num?)?.toDouble() ?? 0;
                final discountedPrice =
                    (item['discountedPrice'] as num?)?.toDouble();
                final effectivePrice =
                    (discountedPrice != null && discountedPrice > 0)
                        ? discountedPrice
                        : originalPrice;

                itemCounts.update(itemName, (value) => value + quantity,
                    ifAbsent: () => quantity);
                itemRevenue.update(
                  itemName,
                  (value) => value + (effectivePrice * quantity),
                  ifAbsent: () => effectivePrice * quantity,
                );
              }
            }

            if (itemCounts.isEmpty) {
              return _buildEmptyState(
                icon: Icons.restaurant_menu_outlined,
                message: 'No items sold in selected range.',
              );
            }

            final sortedItems = itemCounts.entries.toList()
              ..sort((a, b) => b.value.compareTo(a.value));
            final topItems = sortedItems.take(5).toList();

            return ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: topItems.length,
              itemBuilder: (context, index) {
                final item = topItems[index];
                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.grey[50],
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: Colors.deepPurple.withValues(alpha: 0.1),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(
                            colors: [
                              Colors.deepPurple.shade300,
                              Colors.deepPurple.shade500,
                            ],
                          ),
                        ),
                        child: Center(
                          child: Text(
                            '#${index + 1}',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.key,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                                color: Colors.black87,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Revenue: QAR ${itemRevenue[item.key]?.toStringAsFixed(2) ?? '0.00'}',
                              style: TextStyle(
                                color: Colors.grey[600],
                                fontSize: 14,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            '${item.value}',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 18,
                              color: Colors.green,
                            ),
                          ),
                          Text(
                            'sold',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[600],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildOrderTypeDistributionChart(List<String> branchIds) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: SizedBox(
          height: 300,
          child:
              StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
            stream: _getOrderDocsStream(branchIds),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }

              final orders = snapshot.data ?? [];
              if (orders.isEmpty) {
                return _buildEmptyState(
                  icon: Icons.pie_chart_outline,
                  message: 'No order type data for the selected range.',
                );
              }

              final orderTypeCounts = <String, int>{
                'delivery': 0,
                'takeaway': 0,
                'pickup': 0,
                'dine_in': 0,
                'qr_table': 0,
                'whatsapp': 0,
                'kiosk': 0,
              };
              int totalOrders = 0;

              for (var doc in orders) {
                final data = doc.data();
                String rawOrderType =
                    (data['Order_type'] as String?) ?? 'unknown';
                String orderSource = (data['orderSource'] as String?) ?? '';
                String cleanedRaw = rawOrderType.trim().toLowerCase();
                String normalizedKey;

                if (orderSource == 'qr_table') {
                  normalizedKey = 'qr_table';
                } else if (cleanedRaw == 'delivery') {
                  normalizedKey = 'delivery';
                } else if (cleanedRaw == 'takeaway' ||
                    cleanedRaw == 'take_away') {
                  normalizedKey = 'takeaway';
                } else if (cleanedRaw == 'pickup') {
                  normalizedKey = 'pickup';
                } else if (cleanedRaw == 'dine_in') {
                  normalizedKey = 'dine_in';
                } else if (cleanedRaw == 'kiosk') {
                  normalizedKey = 'kiosk';
                } else if (orderSource == 'whatsapp') {
                  normalizedKey = 'whatsapp';
                } else {
                  normalizedKey = 'unknown';
                }

                if (orderTypeCounts.containsKey(normalizedKey)) {
                  orderTypeCounts[normalizedKey] =
                      orderTypeCounts[normalizedKey]! + 1;
                  totalOrders++;
                }
              }

              final chartData = orderTypeCounts.entries
                  .where((entry) => entry.value > 0)
                  .map((entry) => OrderTypeData(
                        entry.key,
                        entry.value,
                        _getOrderTypeColor(entry.key),
                      ))
                  .toList();

              if (chartData.isEmpty) {
                return _buildEmptyState(
                  icon: Icons.pie_chart_outline,
                  message: 'No order type data for the selected range.',
                );
              }

              return SfCircularChart(
                legend: Legend(
                  isVisible: true,
                  overflowMode: LegendItemOverflowMode.wrap,
                  position: LegendPosition.bottom,
                  // ✅ IMPROVED: Better legend styling
                  textStyle: TextStyle(
                      color: Colors.grey[800],
                      fontSize: 13,
                      fontWeight: FontWeight.w500),
                  iconHeight: 12,
                  iconWidth: 12,
                  padding: 16,
                ),
                series: <PieSeries<OrderTypeData, String>>[
                  PieSeries<OrderTypeData, String>(
                    dataSource: chartData,
                    // ✅ FIXED: Legend now shows formatted text (e.g. "Dine In") instead of keys
                    xValueMapper: (OrderTypeData data, _) =>
                        _formatOrderTypeForPieLabel(data.orderType),
                    yValueMapper: (OrderTypeData data, _) => data.count,
                    pointColorMapper: (OrderTypeData data, _) => data.color,
                    dataLabelMapper: (OrderTypeData data, _) {
                      final percentage =
                          (data.count / totalOrders * 100).toStringAsFixed(1);
                      return '${_formatOrderTypeForPieLabel(data.orderType)}\n$percentage%';
                    },
                    dataLabelSettings: const DataLabelSettings(
                      isVisible: true,
                      labelPosition: ChartDataLabelPosition.inside,
                      // ✅ IMPROVED: High contrast black labels
                      textStyle: TextStyle(
                          fontSize: 11,
                          color: Colors.black87,
                          fontWeight: FontWeight.bold),
                      connectorLineSettings:
                          ConnectorLineSettings(type: ConnectorType.curve),
                    ),
                    explode: true,
                    explodeIndex: 0,
                    radius: '75%', // Slightly smaller to give breathing room
                    strokeWidth: 2, // ✅ IMPROVED: White separation lines
                    strokeColor: Colors.white,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState({required IconData icon, required String message}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Colors.deepPurple.withValues(alpha: 0.06),
                    Colors.deepPurple.withValues(alpha: 0.02),
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.deepPurple.withValues(alpha: 0.1)),
              ),
              child: Icon(icon,
                  size: 44, color: Colors.deepPurple.withValues(alpha: 0.3)),
            ),
            const SizedBox(height: 20),
            Text(
              message,
              style: TextStyle(
                color: Colors.grey[500],
                fontSize: 15,
                fontWeight: FontWeight.w500,
                height: 1.4,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Query<Map<String, dynamic>> _buildOrdersBaseQuery(
      {DateTime? start, DateTime? end}) {
    Query<Map<String, dynamic>> query = FirebaseFirestore.instance
        .collection('Orders')
        .where('timestamp',
            isGreaterThanOrEqualTo:
                Timestamp.fromDate(start ?? _dateRange.start))
        .where('timestamp',
            isLessThanOrEqualTo: Timestamp.fromDate(end ?? _dateRange.end));

    if (_selectedOrderType != 'all') {
      query = query.where('Order_type', isEqualTo: _selectedOrderType);
    }

    return query;
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _getOrderDocsStream(
      List<String> branchIds) {
    final normalizedBranchIds = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final baseQuery = _buildOrdersBaseQuery();

    if (normalizedBranchIds.isEmpty) {
      return baseQuery
          .orderBy('timestamp', descending: true)
          .snapshots()
          .map((snapshot) => snapshot.docs);
    }

    if (normalizedBranchIds.length == 1) {
      return baseQuery
          .where('branchIds', arrayContains: normalizedBranchIds.first)
          .orderBy('timestamp', descending: true)
          .snapshots()
          .map((snapshot) => snapshot.docs);
    }

    final streams =
        <Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>>[];
    for (var i = 0; i < normalizedBranchIds.length; i += 10) {
      final end = (i + 10) > normalizedBranchIds.length
          ? normalizedBranchIds.length
          : i + 10;
      final chunk = normalizedBranchIds.sublist(i, end);
      streams.add(
        baseQuery
            .where('branchIds', arrayContainsAny: chunk)
            .orderBy('timestamp', descending: true)
            .snapshots()
            .map((snapshot) => snapshot.docs),
      );
    }

    return Rx.combineLatestList(streams).map((chunks) {
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      for (final docs in chunks) {
        for (final doc in docs) {
          docsById[doc.id] = doc;
        }
      }
      final docs = docsById.values.toList()
        ..sort((a, b) => _compareOrderDocsByTimestamp(a, b));
      return docs;
    });
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _getOrderDocsForRange(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    final normalizedBranchIds = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final baseQuery = _buildOrdersBaseQuery(start: start, end: end);

    if (normalizedBranchIds.isEmpty) {
      final snapshot =
          await baseQuery.orderBy('timestamp', descending: true).get();
      return snapshot.docs;
    }

    if (normalizedBranchIds.length == 1) {
      final snapshot = await baseQuery
          .where('branchIds', arrayContains: normalizedBranchIds.first)
          .orderBy('timestamp', descending: true)
          .get();
      return snapshot.docs;
    }

    final futures = <Future<QuerySnapshot<Map<String, dynamic>>>>[];
    for (var i = 0; i < normalizedBranchIds.length; i += 10) {
      final endIndex = (i + 10) > normalizedBranchIds.length
          ? normalizedBranchIds.length
          : i + 10;
      futures.add(
        baseQuery
            .where('branchIds',
                arrayContainsAny: normalizedBranchIds.sublist(i, endIndex))
            .orderBy('timestamp', descending: true)
            .get(),
      );
    }

    final snapshots = await Future.wait(futures);
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    for (final snapshot in snapshots) {
      for (final doc in snapshot.docs) {
        docsById[doc.id] = doc;
      }
    }
    final docs = docsById.values.toList()
      ..sort((a, b) => _compareOrderDocsByTimestamp(a, b));
    return docs;
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _getDocsForBranchScope(
    Query<Map<String, dynamic>> baseQuery,
    List<String> branchIds,
  ) async {
    final normalizedBranchIds = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    if (normalizedBranchIds.isEmpty) {
      final snapshot = await baseQuery.get();
      return snapshot.docs;
    }

    if (normalizedBranchIds.length == 1) {
      final snapshot = await baseQuery
          .where('branchIds', arrayContains: normalizedBranchIds.first)
          .get();
      return snapshot.docs;
    }

    final futures = <Future<QuerySnapshot<Map<String, dynamic>>>>[];
    for (var i = 0; i < normalizedBranchIds.length; i += 10) {
      final endIndex = (i + 10) > normalizedBranchIds.length
          ? normalizedBranchIds.length
          : i + 10;
      futures.add(baseQuery
          .where('branchIds',
              arrayContainsAny: normalizedBranchIds.sublist(i, endIndex))
          .get());
    }

    final snapshots = await Future.wait(futures);
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    for (final snapshot in snapshots) {
      for (final doc in snapshot.docs) {
        docsById[doc.id] = doc;
      }
    }
    return docsById.values.toList();
  }

  int _compareOrderDocsByTimestamp(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b,
  ) {
    final aTimestamp = a.data()['timestamp'];
    final bTimestamp = b.data()['timestamp'];
    final aDate = aTimestamp is Timestamp
        ? aTimestamp.toDate()
        : DateTime.fromMillisecondsSinceEpoch(0);
    final bDate = bTimestamp is Timestamp
        ? bTimestamp.toDate()
        : DateTime.fromMillisecondsSinceEpoch(0);
    return bDate.compareTo(aDate);
  }

  Color _getOrderTypeColor(String orderType) {
    switch (orderType.toLowerCase()) {
      case 'delivery':
        return Colors.blue;
      case 'pickup':
        return Colors.green;
      case 'takeaway':
        return Colors.orange;
      case 'dine_in':
        return Colors.purple;
      case 'kiosk':
        return Colors.teal;
      default:
        return Colors.grey;
    }
  }

  String _formatOrderTypeForPieLabel(String normalizedKey) {
    switch (normalizedKey) {
      case 'all':
        return 'All Orders';
      case 'delivery':
        return 'Delivery';
      case 'takeaway':
        return 'Take Away';
      case 'pickup':
        return 'Pick Up';
      case 'dine_in':
        return 'Dine In';
      case 'qr_table':
        return 'QR Table';
      case 'whatsapp':
        return 'WhatsApp';
      case 'kiosk':
        return 'Kiosk';
      default:
        return 'Other';
    }
  }

  Widget _buildTopRidersList(List<String> branchIds) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
          // Use branch-filtered query for consistency
          stream: _getOrderDocsStream(branchIds),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              LargeScreenErrorState.logTechnical(
                'AnalyticsScreen.deliveryData',
                snapshot.error,
              );
              return _buildEmptyState(
                icon: Icons.error_outline,
                message:
                    'Delivery analytics could not refresh. Try again or adjust the filters.',
              );
            }
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }

            final orders = snapshot.data ?? [];
            if (orders.isEmpty) {
              return _buildEmptyState(
                icon: Icons.delivery_dining_outlined,
                message: 'No delivery data for this range.',
              );
            }

            // Aggregate by riderId - only count delivery orders with assigned riders
            final riderCounts = <String, int>{};
            for (var doc in orders) {
              final data = doc.data();

              // Use standardized normalization logic
              final rawType =
                  (data['Order_type'] ?? data['order_type'] ?? '').toString();
              if (!AppConstants.isDeliveryOrder(rawType)) continue;

              // Greedy extraction for rider ID
              final riderIdRaw = (data['riderId'] ??
                  data['rider_id'] ??
                  data['driverId'] ??
                  data['driver_id'] ??
                  data['assignedRiderId'] ??
                  (data['rider_info'] is Map
                      ? data['rider_info']['id']
                      : null));

              final riderId = riderIdRaw?.toString().trim();

              if (riderId != null && riderId.isNotEmpty) {
                riderCounts.update(riderId, (v) => v + 1, ifAbsent: () => 1);
              }
            }

            if (riderCounts.isEmpty) {
              return _buildEmptyState(
                icon: Icons.delivery_dining_outlined,
                message: 'No rider data available.',
              );
            }

            final sortedRiders = riderCounts.entries.toList()
              ..sort((a, b) => b.value.compareTo(a.value));
            final topRiders = sortedRiders.take(5).toList();

            // Fetch rider names from staff collection
            return FutureBuilder<List<Map<String, dynamic>>>(
              future: _fetchRiderNames(topRiders),
              builder: (context, riderSnapshot) {
                if (riderSnapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                final ridersWithNames = riderSnapshot.data ?? [];

                if (ridersWithNames.isEmpty) {
                  return _buildEmptyState(
                    icon: Icons.delivery_dining_outlined,
                    message: 'Could not load rider data.',
                  );
                }

                return ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: ridersWithNames.length,
                  itemBuilder: (context, index) {
                    final rider = ridersWithNames[index];
                    return Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.blue.shade50,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.blue.withValues(alpha: 0.2)),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 50,
                            height: 50,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: LinearGradient(
                                colors: [
                                  Colors.blue.shade300,
                                  Colors.blue.shade500,
                                ],
                              ),
                            ),
                            child: Center(
                              child: Text(
                                '#${index + 1}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Text(
                              rider['name'] ?? 'Unknown Rider',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                                color: Colors.black87,
                              ),
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                '${rider['count']}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 18,
                                  color: Colors.blue,
                                ),
                              ),
                              Text(
                                'deliveries',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey[600],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            );
          },
        ),
      ),
    );
  }

  Future<List<Map<String, dynamic>>> _fetchRiderNames(
      List<MapEntry<String, int>> riderEntries) async {
    final results = <Map<String, dynamic>>[];
    for (var entry in riderEntries) {
      try {
        final driverDoc = await FirebaseFirestore.instance
            .collection('staff')
            .doc(entry.key)
            .get();
        final name = driverDoc.data()?['name'] as String? ?? 'Unknown Rider';
        results.add({'name': name, 'count': entry.value, 'id': entry.key});
      } catch (e) {
        results.add({
          'name': 'Rider ${entry.key.substring(0, 6)}...',
          'count': entry.value,
          'id': entry.key
        });
      }
    }
    return results;
  }

  Widget _buildTopCustomersList(List<String> branchIds) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
          stream: _getOrderDocsStream(branchIds),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }

            final orders = snapshot.data ?? [];
            if (orders.isEmpty) {
              return _buildEmptyState(
                icon: Icons.people_outline,
                message: 'No customer data for this range.',
              );
            }

            final customerData = <String, Map<String, dynamic>>{};
            for (var doc in orders) {
              final data = doc.data();
              final customerName = data['customerName'] as String? ??
                  data['customer_name'] as String? ??
                  'Unknown';
              final amount = (data['totalAmount'] as num?)?.toDouble() ?? 0;
              customerData.update(
                customerName,
                (v) => {
                  'orderCount': (v['orderCount'] as int) + 1,
                  'totalSpend': (v['totalSpend'] as double) + amount
                },
                ifAbsent: () => {'orderCount': 1, 'totalSpend': amount},
              );
            }

            if (customerData.isEmpty) {
              return _buildEmptyState(
                icon: Icons.people_outline,
                message: 'No customer data available.',
              );
            }

            final sortedCustomers = customerData.entries.toList()
              ..sort((a, b) => (b.value['orderCount'] as int)
                  .compareTo(a.value['orderCount'] as int));
            final topCustomers = sortedCustomers.take(5).toList();

            return ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: topCustomers.length,
              itemBuilder: (context, index) {
                final customer = topCustomers[index];
                final orderCount = customer.value['orderCount'] as int;
                final totalSpend = customer.value['totalSpend'] as double;
                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.green.shade50,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.green.withValues(alpha: 0.2)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(
                            colors: [
                              Colors.green.shade300,
                              Colors.green.shade500,
                            ],
                          ),
                        ),
                        child: Center(
                          child: Text(
                            '#${index + 1}',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              customer.key,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                                color: Colors.black87,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Total Spend: QAR ${totalSpend.toStringAsFixed(2)}',
                              style: TextStyle(
                                color: Colors.grey[600],
                                fontSize: 14,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            '$orderCount',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 18,
                              color: Colors.green,
                            ),
                          ),
                          Text(
                            'orders',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[600],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }

  // ── Import Graphs Feature ─────────────────────────────────────────────────
  /// Lets the user pick a CSV/Excel file and renders it as an interactive chart.
  Future<void> _showImportGraphDialog(BuildContext context) async {
    final List<_ChartDataPoint> dataPoints = [];

    double? parseGraphValue(dynamic raw) {
      final text = raw?.toString().trim() ?? '';
      if (text.isEmpty) return null;
      final cleaned = text
          .replaceAll(',', '')
          .replaceAll(RegExp(r'[%\s]'), '')
          .replaceAll(RegExp(r'[^0-9.\-]'), '');
      if (cleaned.isEmpty || cleaned == '-' || cleaned == '.') return null;
      return double.tryParse(cleaned);
    }

    void addImportedRows(Iterable<List<dynamic>> rows) {
      for (final row in rows) {
        if (row.length < 2) continue;
        final label = row[0].toString().trim();
        final value = parseGraphValue(row[1]);
        if (label.isNotEmpty && value != null) {
          dataPoints.add(_ChartDataPoint(label, value));
        }
      }
    }

    // ── Step 1: Pick file ────────────────────────────────────────────────────
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['csv', 'xlsx', 'xls'],
        withData: true,
      );
    } catch (e) {
      if (!context.mounted) return;
      showAppErrorDialog(
        context,
        Exception('Could not open file picker: $e'),
      );
      return;
    }

    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    if (file.bytes == null) return;

    // ── Step 2: Parse data ───────────────────────────────────────────────────
    String chartTitle = file.name
        .replaceAll('.csv', '')
        .replaceAll('.xlsx', '')
        .replaceAll('.xls', '');

    try {
      final ext = (file.extension ?? '').toLowerCase();
      if (ext == 'csv') {
        final csvString = utf8.decode(file.bytes!);
        final rows = const CsvToListConverter(shouldParseNumbers: false)
            .convert(csvString);
        addImportedRows(rows);
      } else {
        // Excel
        final xlsx = excel_lib.Excel.decodeBytes(file.bytes!);
        if (xlsx.tables.isEmpty) {
          throw Exception('No sheets found in workbook.');
        }
        final sheets = xlsx.tables.values
            .where((sheet) => sheet.rows.any((row) => row.any((cell) =>
                (cell?.value?.toString().trim().isNotEmpty ?? false))))
            .toList();
        if (sheets.isEmpty) {
          throw Exception('No readable rows found in workbook.');
        }
        addImportedRows(sheets.first.rows.map(
          (row) => row.map((cell) => cell?.value?.toString() ?? '').toList(),
        ));
      }
    } catch (e) {
      if (!context.mounted) return;
      showAppErrorDialog(context, Exception('Failed to parse file. Please check the file format and try again.'));
      return;
    }

    if (dataPoints.isEmpty) {
      if (!context.mounted) return;
      showAppErrorDialog(
        context,
        Exception(
          'No valid data found. Ensure the file has 2 columns: Label, Value.',
        ),
      );
      return;
    }

    // ── Step 3: Show chart dialog ─────────────────────────────────────────────
    if (!context.mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => _ImportGraphDialog(
        dataPoints: dataPoints,
        chartTitle: chartTitle,
        fileName: file.name,
      ),
    );
  }

  Future<void> _showExportDialog(BuildContext context) async {
    await ExportReportDialog.show(
      context,
      initialDateRange: _dateRange,
      preSelectedSections: const {
        'sales_summary',
        'order_details',
        'revenue_by_source',
        'aggregator_summary',
        'revenue_by_branch',
        'item_wise_sales',
      },
    );
  }

  // ignore: unused_element
  Future<void> _generatePdfReportWithParams(
      DateTimeRange reportDateRange, String reportOrderType) async {
    // Show loading indicator
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const Center(
        child: CircularProgressIndicator(color: Colors.deepPurple),
      ),
    );

    try {
      // Build query with passed parameters
      final userScope = context.read<UserScopeService>();
      final branchFilter = context.read<BranchFilterService>();
      final effectiveBranchIds =
          branchFilter.getFilterBranchIds(userScope.branchIds);

      if (!userScope.isSuperAdmin && effectiveBranchIds.isEmpty) {
        if (mounted) Navigator.pop(context);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('No branches assigned to your account.'),
            ),
          );
        }
        return;
      }

      // Filter by branch with chunking to protect against Firestore arrayContainsAny > 10
      List<QueryDocumentSnapshot<Map<String, dynamic>>> orders = [];
      final baseQuery = FirebaseFirestore.instance
          .collection('Orders')
          .where('timestamp',
              isGreaterThanOrEqualTo: Timestamp.fromDate(reportDateRange.start))
          .where('timestamp',
              isLessThanOrEqualTo: Timestamp.fromDate(reportDateRange.end));

      if (effectiveBranchIds.isEmpty) {
        var q = baseQuery;
        if (reportOrderType != 'all') {
          q = q.where('Order_type', isEqualTo: reportOrderType);
        }
        final snap = await q.orderBy('timestamp', descending: true).get();
        orders = snap.docs;
      } else if (effectiveBranchIds.length == 1) {
        var q = baseQuery.where('branchIds', arrayContains: effectiveBranchIds.first);
        if (reportOrderType != 'all') {
          q = q.where('Order_type', isEqualTo: reportOrderType);
        }
        final snap = await q.orderBy('timestamp', descending: true).get();
        orders = snap.docs;
      } else {
        final Set<String> seenIds = {};
        for (var i = 0; i < effectiveBranchIds.length; i += 10) {
          final chunk = effectiveBranchIds.sublist(
            i,
            (i + 10).clamp(0, effectiveBranchIds.length),
          );
          var q = baseQuery.where('branchIds', arrayContainsAny: chunk);
          if (reportOrderType != 'all') {
            q = q.where('Order_type', isEqualTo: reportOrderType);
          }
          final snap = await q.orderBy('timestamp', descending: true).get();
          for (final doc in snap.docs) {
            if (seenIds.add(doc.id)) {
              orders.add(doc);
            }
          }
        }
      }

      // Filter only billable orders for revenue and item counts
      final billableOrders = orders.where((doc) => _isBillableOrder(doc.data())).toList();

      // Calculate KPIs
      final totalOrders = billableOrders.length;
      final totalRevenue = billableOrders.fold<double>(
        0,
        (sum, doc) {
          final data = doc.data();
          return sum + _extractOrderTotal(data);
        },
      );
      final avgOrderValue = totalOrders > 0 ? totalRevenue / totalOrders : 0.0;

      // Aggregate top items with detailed pricing info
      final itemCounts = <String, int>{};
      final itemRevenue = <String, double>{};
      final itemOriginalRevenue =
          <String, double>{}; // Revenue at original prices
      final itemHasDiscount =
          <String, bool>{}; // Track if item ever had discounts
      for (var doc in billableOrders) {
        final data = doc.data();
        final items = List<Map<String, dynamic>>.from(data['items'] ?? []);
        for (var item in items) {
          final itemName = item['name'] ?? 'Unknown Item';
          final quantity = (item['quantity'] as num?)?.toInt() ?? 1;
          // Use discountedPrice if available for accurate revenue calculation
          final originalPrice = (item['price'] as num?)?.toDouble() ?? 0;
          final discountedPrice = (item['discountedPrice'] as num?)?.toDouble();
          final hasDiscount = discountedPrice != null &&
              discountedPrice > 0 &&
              discountedPrice < originalPrice;
          final effectivePrice = hasDiscount ? discountedPrice! : originalPrice;

          itemCounts.update(itemName, (v) => v + quantity,
              ifAbsent: () => quantity);
          itemRevenue.update(itemName, (v) => v + (effectivePrice * quantity),
              ifAbsent: () => effectivePrice * quantity);
          itemOriginalRevenue.update(
              itemName, (v) => v + (originalPrice * quantity),
              ifAbsent: () => originalPrice * quantity);
          if (hasDiscount) {
            itemHasDiscount[itemName] = true;
          }
        }
      }
      final topItems = itemCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final topItemsList = topItems
          .take(10)
          .map((e) => {
                'name': e.key,
                'quantity': e.value,
                'revenue': itemRevenue[e.key] ?? 0,
                'originalRevenue': itemOriginalRevenue[e.key] ?? 0,
                'hasDiscount': itemHasDiscount[e.key] ?? false,
                'savings': (itemOriginalRevenue[e.key] ?? 0) -
                    (itemRevenue[e.key] ?? 0),
              })
          .toList();

      // Aggregate order type distribution (billable orders only)
      final orderTypeCounts = <String, int>{
        'delivery': 0,
        'takeaway': 0,
        'pickup': 0,
        'dine_in': 0
      };
      for (var doc in billableOrders) {
        final data = doc.data();
        final rawType =
            (data['Order_type'] as String?)?.toLowerCase().trim() ?? 'unknown';
        String normalizedKey;
        if (rawType == 'delivery')
          normalizedKey = 'delivery';
        else if (rawType == 'takeaway' || rawType == 'take_away')
          normalizedKey = 'takeaway';
        else if (rawType == 'pickup')
          normalizedKey = 'pickup';
        else if (rawType == 'dine_in')
          normalizedKey = 'dine_in';
        else
          normalizedKey = 'unknown';
        if (orderTypeCounts.containsKey(normalizedKey)) {
          orderTypeCounts[normalizedKey] = orderTypeCounts[normalizedKey]! + 1;
        }
      }

      // Aggregate top riders (for billable delivery orders) using greedy ID extraction
      final riderIdCounts = <String, int>{};
      for (var doc in billableOrders) {
        final data = doc.data();

        // Ensure it's a delivery order using robust check
        final rawType =
            (data['Order_type'] ?? data['order_type'] ?? '').toString();
        if (!AppConstants.isDeliveryOrder(rawType)) continue;

        final riderIdRaw = (data['riderId'] ??
            data['rider_id'] ??
            data['driverId'] ??
            data['driver_id'] ??
            data['assignedRiderId'] ??
            (data['rider_info'] is Map ? data['rider_info']['id'] : null));

        final riderId = riderIdRaw?.toString().trim();

        if (riderId != null && riderId.isNotEmpty) {
          riderIdCounts.update(riderId, (v) => v + 1, ifAbsent: () => 1);
        }
      }
      final topRiderIds = riderIdCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));

      // Fetch rider names from staff collection
      final topRidersList = <Map<String, dynamic>>[];
      for (var entry in topRiderIds.take(5)) {
        try {
          final driverDoc = await FirebaseFirestore.instance
              .collection('staff')
              .doc(entry.key)
              .get();
          final name = driverDoc.data()?['name'] as String? ?? 'Unknown Rider';
          topRidersList.add({'name': name, 'count': entry.value});
        } catch (e) {
          topRidersList.add({
            'name': 'Rider ${entry.key.substring(0, 6)}...',
            'count': entry.value
          });
        }
      }

      // Aggregate top customers (billable orders only)
      final customerData = <String, Map<String, dynamic>>{};
      for (var doc in billableOrders) {
        final data = doc.data();
        final customerName = data['customerName'] as String? ??
            data['customer_name'] as String? ??
            'Unknown';
        final amount = _extractOrderTotal(data);
        customerData.update(
          customerName,
          (v) => {
            'orderCount': (v['orderCount'] as int) + 1,
            'totalSpend': (v['totalSpend'] as double) + amount
          },
          ifAbsent: () => {'orderCount': 1, 'totalSpend': amount},
        );
      }
      final topCustomers = customerData.entries.toList()
        ..sort((a, b) => (b.value['orderCount'] as int)
            .compareTo(a.value['orderCount'] as int));
      final topCustomersList = topCustomers
          .take(5)
          .map((e) => {
                'name': e.key,
                'orderCount': e.value['orderCount'],
                'totalSpend': e.value['totalSpend'],
              })
          .toList();

      // Count cancelled, refunded orders; aggregate discount
      int cancelledCount = 0;
      int refundedCount = 0;
      double totalDiscount = 0;
      for (var doc in orders) {
        final data = doc.data();
        final status = (data['status'] as String?)?.toLowerCase() ?? '';
        if (status == 'cancelled') cancelledCount++;
        if (status == 'refunded') refundedCount++;
        totalDiscount += (data['discountAmount'] as num?)?.toDouble() ??
            (data['discount'] as num?)?.toDouble() ??
            0.0;
      }

      // Build raw orders list for PDF detail table
      final rawOrdersList =
          orders.map((d) => {...d.data(), 'docId': d.id}).toList();

      // Resolve branch label
      final branchLabel = branchFilter.selectedBranchId == null
          ? (userScope.isSuperAdmin
              ? 'All Branches'
              : (effectiveBranchIds.isEmpty
                  ? 'No Branches'
                  : effectiveBranchIds.length <= 3
                      ? effectiveBranchIds
                          .map((id) => branchFilter.getBranchName(id))
                          .join(', ')
                      : '${effectiveBranchIds.length} Assigned Branches'))
          : branchFilter.getBranchName(branchFilter.selectedBranchId!);

      // Fetch new analytics data
      double totalInventoryValue = 0;
      int lowStockCount = 0;
      int deadStockCount = 0;

      final ingredientDocs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: FirebaseFirestore.instance.collectionGroup('ingredients'),
        branchIds: effectiveBranchIds,
        isSuperAdmin: userScope.isSuperAdmin,
        operation: 'analytics PDF ingredients',
      );
      for (var doc in ingredientDocs) {
        final data = doc.data();
        final stock = (data['currentStock'] ?? 0).toDouble();
        final cost = (data['costPerUnit'] ?? 0).toDouble();
        final minThreshold = (data['minStockThreshold'] ?? 0).toDouble();
        totalInventoryValue += (stock * cost);
        if (stock <= minThreshold) lowStockCount++;
        if (stock == 0) deadStockCount++;
      }

      double totalWasteCost = 0;
      int wasteCount = 0;
      final Map<String, dynamic> itemsWaste = {};

      final wasteDocs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: FirebaseFirestore.instance
            .collectionGroup('waste_entries')
            .where('wasteDate',
                isGreaterThanOrEqualTo:
                    Timestamp.fromDate(reportDateRange.start))
            .where('wasteDate',
                isLessThanOrEqualTo: Timestamp.fromDate(reportDateRange.end)),
        branchIds: effectiveBranchIds,
        isSuperAdmin: userScope.isSuperAdmin,
        operation: 'analytics PDF waste entries',
      );
      wasteCount = wasteDocs.length;

      for (var doc in wasteDocs) {
        final data = doc.data();
        final loss = (data['estimatedLoss'] ?? 0).toDouble();
        totalWasteCost += loss;

        final name = data['itemName'] ?? 'Unknown';
        final qty = (data['quantity'] ?? 0).toDouble();
        final unit = data['unit'] ?? '';
        if (itemsWaste.containsKey(name)) {
          itemsWaste[name]['loss'] += loss;
          itemsWaste[name]['qty'] += qty;
        } else {
          itemsWaste[name] = {
            'name': name,
            'loss': loss,
            'qty': qty,
            'unit': unit
          };
        }
      }
      final sortedWastedItems = itemsWaste.values.toList()
        ..sort((a, b) => (b['loss'] as double).compareTo(a['loss'] as double));
      final topWastedItems = sortedWastedItems.take(5).toList();

      double totalPurchases = 0;
      int poCount = 0;
      final poDocs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: FirebaseFirestore.instance
            .collection('purchase_orders')
            .where('orderDate',
                isGreaterThanOrEqualTo:
                    Timestamp.fromDate(reportDateRange.start))
            .where('orderDate',
                isLessThanOrEqualTo: Timestamp.fromDate(reportDateRange.end)),
        branchIds: effectiveBranchIds,
        isSuperAdmin: userScope.isSuperAdmin,
        operation: 'analytics PDF purchase orders',
      );
      poCount = poDocs.length;
      for (var doc in poDocs) {
        final data = doc.data();
        totalPurchases += (data['totalAmount'] ?? 0).toDouble();
      }

      // Close loading dialog
      if (!mounted) return;
      Navigator.pop(context);

      if (!mounted) return;
      // Generate PDF — industry-grade with all financial & operational detail
      await AnalyticsPdfService.generateReport(
        context: context,
        reportTitle: reportOrderType == 'all'
            ? 'Full Analytics Report'
            : '${_formatOrderTypeForPieLabel(reportOrderType)} Report',
        dateRange: reportDateRange,
        orderType: reportOrderType,
        totalOrders: totalOrders,
        totalRevenue: totalRevenue,
        avgOrderValue: avgOrderValue,
        topItems: topItemsList,
        orderTypeDistribution: orderTypeCounts,
        cancelledCount: cancelledCount,
        refundedCount: refundedCount,
        totalAllOrders: orders.length,
        topRiders: topRidersList.isNotEmpty ? topRidersList : null,
        topCustomers: topCustomersList.isNotEmpty ? topCustomersList : null,
        totalInventoryValue: totalInventoryValue,
        lowStockCount: lowStockCount,
        deadStockCount: deadStockCount,
        totalWasteCost: totalWasteCost,
        wasteCount: wasteCount,
        totalPurchases: totalPurchases,
        poCount: poCount,
        topWastedItems: topWastedItems,
        // Newly added for day-by-day breakdown & full order detail
        rawOrders: rawOrdersList,
        totalDiscount: totalDiscount,
        branchLabel: branchLabel,
      );
    } catch (e) {
      if (mounted) Navigator.pop(context);
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Error generating report: $e'),
        );
      }
    }
  }

  // ignore: unused_element
  Future<void> _generateExcelReportWithParams(
      DateTimeRange reportDateRange, String reportOrderType) async {
    // Show loading indicator
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const Center(
        child: CircularProgressIndicator(color: Colors.green),
      ),
    );

    try {
      // Build query with passed parameters
      final userScope = context.read<UserScopeService>();
      final branchFilter = context.read<BranchFilterService>();
      final effectiveBranchIds =
          branchFilter.getFilterBranchIds(userScope.branchIds);

      if (!userScope.isSuperAdmin && effectiveBranchIds.isEmpty) {
        if (mounted) Navigator.pop(context);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('No branches assigned to your account.'),
            ),
          );
        }
        return;
      }

      // Filter by branch with chunking to protect against Firestore arrayContainsAny > 10
      List<QueryDocumentSnapshot<Map<String, dynamic>>> orders = [];
      final baseQuery = FirebaseFirestore.instance
          .collection('Orders')
          .where('timestamp',
              isGreaterThanOrEqualTo: Timestamp.fromDate(reportDateRange.start))
          .where('timestamp',
              isLessThanOrEqualTo: Timestamp.fromDate(reportDateRange.end));

      if (effectiveBranchIds.isEmpty) {
        var q = baseQuery;
        if (reportOrderType != 'all') {
          q = q.where('Order_type', isEqualTo: reportOrderType);
        }
        final snap = await q.orderBy('timestamp', descending: true).get();
        orders = snap.docs;
      } else if (effectiveBranchIds.length == 1) {
        var q = baseQuery.where('branchIds', arrayContains: effectiveBranchIds.first);
        if (reportOrderType != 'all') {
          q = q.where('Order_type', isEqualTo: reportOrderType);
        }
        final snap = await q.orderBy('timestamp', descending: true).get();
        orders = snap.docs;
      } else {
        final Set<String> seenIds = {};
        for (var i = 0; i < effectiveBranchIds.length; i += 10) {
          final chunk = effectiveBranchIds.sublist(
            i,
            (i + 10).clamp(0, effectiveBranchIds.length),
          );
          var q = baseQuery.where('branchIds', arrayContainsAny: chunk);
          if (reportOrderType != 'all') {
            q = q.where('Order_type', isEqualTo: reportOrderType);
          }
          final snap = await q.orderBy('timestamp', descending: true).get();
          for (final doc in snap.docs) {
            if (seenIds.add(doc.id)) {
              orders.add(doc);
            }
          }
        }
      }

      // Create Excel workbook
      final excelFile = excel_lib.Excel.createExcel();

      // ===== Summary Sheet =====
      final summarySheet = excelFile['Summary'];

      // Filter billable orders
      final billableOrders = orders.where((doc) => _isBillableOrder(doc.data())).toList();

      // Calculate KPIs
      final totalOrders = billableOrders.length;
      final totalRevenue = billableOrders.fold<double>(
        0,
        (sum, doc) {
          final data = doc.data();
          return sum + _extractOrderTotal(data);
        },
      );
      final avgOrderValue = totalOrders > 0 ? totalRevenue / totalOrders : 0.0;

      // Count cancelled and refunded
      int cancelledCount = 0;
      int refundedCount = 0;
      for (var doc in orders) {
        final data = doc.data();
        final status = (data['status'] as String?)?.toLowerCase() ?? '';
        if (status == 'cancelled') cancelledCount++;
        if (status == 'refunded') refundedCount++;
      }

      // Write summary data
      summarySheet
          .appendRow([excel_lib.TextCellValue('Analytics Report Summary')]);
      summarySheet.appendRow([
        excel_lib.TextCellValue('Date Range'),
        excel_lib.TextCellValue(
            '${DateFormat('MMM dd, yyyy').format(reportDateRange.start)} - ${DateFormat('MMM dd, yyyy').format(reportDateRange.end)}')
      ]);
      summarySheet.appendRow([
        excel_lib.TextCellValue('Order Type'),
        excel_lib.TextCellValue(_formatOrderTypeForPieLabel(reportOrderType))
      ]);
      summarySheet.appendRow([excel_lib.TextCellValue('')]);
      summarySheet.appendRow([
        excel_lib.TextCellValue('Metric'),
        excel_lib.TextCellValue('Value')
      ]);
      summarySheet.appendRow([
        excel_lib.TextCellValue('Total Orders'),
        excel_lib.IntCellValue(totalOrders)
      ]);
      summarySheet.appendRow([
        excel_lib.TextCellValue('Total Revenue (QAR)'),
        excel_lib.DoubleCellValue(totalRevenue)
      ]);
      summarySheet.appendRow([
        excel_lib.TextCellValue('Average Order Value (QAR)'),
        excel_lib.DoubleCellValue(avgOrderValue)
      ]);
      summarySheet.appendRow([
        excel_lib.TextCellValue('Cancelled Orders'),
        excel_lib.IntCellValue(cancelledCount)
      ]);
      summarySheet.appendRow([
        excel_lib.TextCellValue('Refunded Orders'),
        excel_lib.IntCellValue(refundedCount)
      ]);

      // ===== Orders Sheet =====
      final ordersSheet = excelFile['Orders'];
      ordersSheet.appendRow([
        excel_lib.TextCellValue('Order ID'),
        excel_lib.TextCellValue('Date'),
        excel_lib.TextCellValue('Customer'),
        excel_lib.TextCellValue('Order Type'),
        excel_lib.TextCellValue('Status'),
        excel_lib.TextCellValue('Total Amount (QAR)'),
        excel_lib.TextCellValue('Payment Method'),
      ]);

      for (var doc in orders) {
        final data = doc.data();
        final timestamp = data['timestamp'] as Timestamp?;
        final rawType = (data['Order_type'] as String?) ??
            (data['order_type'] as String?) ??
            'unknown';

        ordersSheet.appendRow([
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(doc.id)),
          excel_lib.TextCellValue(timestamp != null
              ? DateFormat('yyyy-MM-dd HH:mm').format(timestamp.toDate())
              : ''),
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              data['customerName'] as String? ??
                  data['customer_name'] as String? ??
                  'Unknown')),
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              _formatOrderTypeForPieLabel(rawType))),
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              (data['status'] as String?) ?? 'unknown')),
          excel_lib.DoubleCellValue(_extractOrderTotal(data)),
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              // Fix: Firestore stores as 'paymentMethod' (camelCase)
              data['paymentMethod']?.toString() ??
                  data['payment_method']?.toString() ??
                  data['paymentType']?.toString() ??
                  'N/A')),
        ]);
      }

      // ===== Top Items Sheet with Price Breakdown =====
      final itemsSheet = excelFile['Top Items'];
      itemsSheet.appendRow([
        excel_lib.TextCellValue('Item Name'),
        excel_lib.TextCellValue('Quantity Sold'),
        excel_lib.TextCellValue('Original Revenue (QAR)'),
        excel_lib.TextCellValue('Actual Revenue (QAR)'),
        excel_lib.TextCellValue('Discount Given (QAR)'),
        excel_lib.TextCellValue('Has Discount'),
      ]);

      final itemCounts = <String, int>{};
      final itemRevenue = <String, double>{};
      final itemOriginalRevenue = <String, double>{};
      final itemHasDiscount = <String, bool>{};
      for (var doc in billableOrders) {
        final data = doc.data();
        final items = List<Map<String, dynamic>>.from(data['items'] ?? []);
        for (var item in items) {
          final itemName = item['name'] ?? 'Unknown Item';
          final quantity = (item['quantity'] as num?)?.toInt() ?? 1;
          // Use discountedPrice if available for accurate revenue calculation
          final originalPrice = (item['price'] as num?)?.toDouble() ?? 0;
          final discountedPrice = (item['discountedPrice'] as num?)?.toDouble();
          final hasDiscount = discountedPrice != null &&
              discountedPrice > 0 &&
              discountedPrice < originalPrice;
          final effectivePrice = hasDiscount ? discountedPrice! : originalPrice;

          itemCounts.update(itemName, (v) => v + quantity,
              ifAbsent: () => quantity);
          itemRevenue.update(itemName, (v) => v + (effectivePrice * quantity),
              ifAbsent: () => effectivePrice * quantity);
          itemOriginalRevenue.update(
              itemName, (v) => v + (originalPrice * quantity),
              ifAbsent: () => originalPrice * quantity);
          if (hasDiscount) {
            itemHasDiscount[itemName] = true;
          }
        }
      }
      final sortedItems = itemCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      for (var item in sortedItems.take(20)) {
        final originalRev = itemOriginalRevenue[item.key] ?? 0;
        final actualRev = itemRevenue[item.key] ?? 0;
        final discount = originalRev - actualRev;
        final hasDiscount = itemHasDiscount[item.key] ?? false;
        itemsSheet.appendRow([
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(item.key)),
          excel_lib.IntCellValue(item.value),
          excel_lib.DoubleCellValue(originalRev),
          excel_lib.DoubleCellValue(actualRev),
          excel_lib.DoubleCellValue(discount),
          excel_lib.TextCellValue(hasDiscount ? 'Yes' : 'No'),
        ]);
      }

      // Add total discounts row
      final totalOriginal =
          itemOriginalRevenue.values.fold<double>(0, (a, b) => a + b);
      final totalActual = itemRevenue.values.fold<double>(0, (a, b) => a + b);
      final totalDiscount = totalOriginal - totalActual;
      itemsSheet.appendRow([]);
      itemsSheet.appendRow([
        excel_lib.TextCellValue('TOTAL'),
        excel_lib.TextCellValue(''),
        excel_lib.DoubleCellValue(totalOriginal),
        excel_lib.DoubleCellValue(totalActual),
        excel_lib.DoubleCellValue(totalDiscount),
        excel_lib.TextCellValue(''),
      ]);

      // ===== Inventory Sheet =====
      final ingredientDocs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: FirebaseFirestore.instance.collectionGroup('ingredients'),
        branchIds: effectiveBranchIds,
        isSuperAdmin: userScope.isSuperAdmin,
        operation: 'analytics Excel ingredients',
      );

      final inventorySheet = excelFile['Inventory Health'];
      inventorySheet.appendRow([
        excel_lib.TextCellValue('Name'),
        excel_lib.TextCellValue('Category'),
        excel_lib.TextCellValue('Current Stock'),
        excel_lib.TextCellValue('Min Threshold'),
        excel_lib.TextCellValue('Cost Per Unit (QAR)'),
        excel_lib.TextCellValue('Total Value (QAR)'),
        excel_lib.TextCellValue('Status'),
      ]);
      for (var doc in ingredientDocs) {
        final data = doc.data();
        final name = data['name'] ?? 'Unknown';
        final category = data['category'] ?? '-';
        final stock = (data['currentStock'] ?? 0).toDouble();
        final minThreshold = (data['minStockThreshold'] ?? 0).toDouble();
        final cost = (data['costPerUnit'] ?? 0).toDouble();

        String status = 'OK';
        if (stock == 0)
          status = 'Out of Stock';
        else if (stock <= minThreshold) status = 'Low Stock';

        inventorySheet.appendRow([
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(name)),
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(category)),
          excel_lib.DoubleCellValue(stock),
          excel_lib.DoubleCellValue(minThreshold),
          excel_lib.DoubleCellValue(cost),
          excel_lib.DoubleCellValue(stock * cost),
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(status)),
        ]);
      }

      // ===== Waste Sheet =====
      final wasteDocs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: FirebaseFirestore.instance
            .collectionGroup('waste_entries')
            .where('wasteDate',
                isGreaterThanOrEqualTo:
                    Timestamp.fromDate(reportDateRange.start))
            .where('wasteDate',
                isLessThanOrEqualTo: Timestamp.fromDate(reportDateRange.end)),
        branchIds: effectiveBranchIds,
        isSuperAdmin: userScope.isSuperAdmin,
        operation: 'analytics Excel waste entries',
      );

      final wasteSheet = excelFile['Waste Logs'];
      wasteSheet.appendRow([
        excel_lib.TextCellValue('Date'),
        excel_lib.TextCellValue('Item Name'),
        excel_lib.TextCellValue('Quantity'),
        excel_lib.TextCellValue('Reason'),
        excel_lib.TextCellValue('Est. Loss (QAR)'),
        excel_lib.TextCellValue('Recorded By'),
      ]);
      for (var doc in wasteDocs) {
        final data = doc.data();
        final wasteDate = (data['wasteDate'] as Timestamp?)?.toDate();
        wasteSheet.appendRow([
          excel_lib.TextCellValue(wasteDate != null
              ? DateFormat('yyyy-MM-dd HH:mm').format(wasteDate)
              : '-'),
          excel_lib.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(data['itemName'] ?? 'Unknown')),
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              '${data['quantity'] ?? 0} ${data['unit'] ?? ''}')),
          excel_lib.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(data['reason'] ?? 'Unknown')),
          excel_lib.DoubleCellValue((data['estimatedLoss'] ?? 0).toDouble()),
          excel_lib.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(data['recordedBy'] ?? 'System')),
        ]);
      }

      // ===== Purchases Sheet =====
      final poDocs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: FirebaseFirestore.instance
            .collection('purchase_orders')
            .where('orderDate',
                isGreaterThanOrEqualTo:
                    Timestamp.fromDate(reportDateRange.start))
            .where('orderDate',
                isLessThanOrEqualTo: Timestamp.fromDate(reportDateRange.end)),
        branchIds: effectiveBranchIds,
        isSuperAdmin: userScope.isSuperAdmin,
        operation: 'analytics Excel purchase orders',
      );

      final poSheet = excelFile['Purchase Orders'];
      poSheet.appendRow([
        excel_lib.TextCellValue('PO Number'),
        excel_lib.TextCellValue('PO Date'),
        excel_lib.TextCellValue('Supplier'),
        excel_lib.TextCellValue('Amount (QAR)'),
        excel_lib.TextCellValue('Status'),
        excel_lib.TextCellValue('Expected Delivery'),
      ]);
      for (var doc in poDocs) {
        final data = doc.data();
        final orderDate = (data['orderDate'] as Timestamp?)?.toDate();
        final deliveryDate =
            (data['expectedDeliveryDate'] as Timestamp?)?.toDate();
        poSheet.appendRow([
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              data['poNumber'] as String? ?? '-')),
          excel_lib.TextCellValue(orderDate != null
              ? DateFormat('yyyy-MM-dd').format(orderDate)
              : '-'),
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              data['supplierName'] as String? ?? 'Unknown')),
          excel_lib.DoubleCellValue((data['totalAmount'] ?? 0).toDouble()),
          excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              data['status'] as String? ?? 'pending')),
          excel_lib.TextCellValue(deliveryDate != null
              ? DateFormat('yyyy-MM-dd').format(deliveryDate)
              : '-'),
        ]);
      }

      // Remove the default 'Sheet1'
      excelFile.delete('Sheet1');

      // Save file
      final fileBytes = excelFile.save();
      if (fileBytes == null) throw Exception('Failed to generate Excel file');

      final fileName =
          'Analytics_Report_${DateFormat('yyyyMMdd').format(TimeUtils.nowQatar())}.xlsx';

      // Save to temp directory first, then share
      final directory = await getApplicationDocumentsDirectory();
      final filePath = '${directory.path}/$fileName';
      final file = File(filePath);
      await file.writeAsBytes(fileBytes);

      if (mounted) Navigator.pop(context);

      // Open the file directly
      final result = await OpenFile.open(filePath);

      if (mounted) {
        if (result.type == ResultType.done) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Opening Excel report...'),
              backgroundColor: Colors.green,
              duration: Duration(seconds: 2),
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                  'Could not open file: ${result.message}'), // Fallback if no app found
              backgroundColor: Colors.orange,
              duration: const Duration(seconds: 5),
              action: SnackBarAction(
                label: 'Retry',
                textColor: Colors.white,
                onPressed: () => OpenFile.open(filePath),
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) Navigator.pop(context);
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Error generating Excel report: $e'),
        );
      }
    }
  }

  // ---------------------------------------------------------
  // Registers Tab
  // ---------------------------------------------------------

  Widget _buildRegistersTab(List<String> effectiveBranchIds,
      UserScopeService userScope, BranchFilterService branchFilter) {
    if (effectiveBranchIds.isEmpty) {
      return const Center(child: Text('No branches selected.'));
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildDateRangeSelector(),
          const SizedBox(height: 16),
          FutureBuilder<_RegistersAnalyticsData>(
            future: _loadRegistersAnalytics(effectiveBranchIds),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return LargeScreenErrorState(
                  title: 'Register analytics could not load',
                  message:
                      'Try again or select a shorter date range. If it keeps failing, contact an admin.',
                  source: 'AnalyticsScreen.registerAnalytics',
                  error: snapshot.error,
                  compact: true,
                );
              }
              final data = snapshot.data ?? _RegistersAnalyticsData.empty();

              if (data.totalSessions == 0) {
                return _buildEmptyState(
                  icon: Icons.point_of_sale,
                  message:
                      'No Register Sessions found. Adjust your date range or select a different branch.',
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetricCard(
                          'Total Sessions',
                          data.totalSessions.toString(),
                          Icons.point_of_sale,
                          Colors.purple,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildMetricCard(
                          'Opening Float',
                          'QAR ${data.totalOpeningBalance.toStringAsFixed(2)}',
                          Icons.savings,
                          Colors.orange,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildMetricCard(
                          'Expected Cash',
                          'QAR ${data.totalExpected.toStringAsFixed(2)}',
                          Icons.account_balance_wallet,
                          Colors.blue,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildMetricCard(
                          'Actual Cash',
                          'QAR ${data.totalActual.toStringAsFixed(2)}',
                          Icons.attach_money,
                          Colors.green,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildMetricCard(
                          'Net Variance',
                          'QAR ${data.totalVariance.toStringAsFixed(2)}',
                          Icons.compare_arrows,
                          data.totalVariance < 0
                              ? Colors.red
                              : (data.totalVariance == 0
                                  ? Colors.grey
                                  : Colors.green),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.04),
                          blurRadius: 15,
                          offset: const Offset(0, 5),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Recent Register Sessions',
                          style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: Colors.black87),
                        ),
                        const SizedBox(height: 16),
                        ...data.sessions.map((session) {
                          final variance =
                              session.closingBalance - session.expectedBalance;
                          return Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: Colors.grey[50],
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: Colors.grey[200]!),
                            ),
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color:
                                            Colors.deepPurple.withValues(alpha: 0.1),
                                        shape: BoxShape.circle,
                                      ),
                                      child: const Icon(Icons.point_of_sale,
                                          color: Colors.deepPurple, size: 20),
                                    ),
                                    const SizedBox(width: 16),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            branchFilter.getBranchName(
                                                session.branchIds.first),
                                            style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 14),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            'Opened by ${session.openedBy}',
                                            style: TextStyle(
                                                color: Colors.grey[600],
                                                fontSize: 12),
                                          ),
                                          const SizedBox(height: 2),
                                          if (session.closedAt != null)
                                            Text(
                                              'Closed: ${DateFormat('MMM dd, yyyy  h:mm a').format(TimeUtils.getRestaurantTime(session.closedAt!))}',
                                              style: TextStyle(
                                                  color: Colors.grey[600],
                                                  fontSize: 11),
                                            ),
                                        ],
                                      ),
                                    ),
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        Text(
                                          'Actual: QAR ${session.closingBalance.toStringAsFixed(2)}',
                                          style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 14),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'Opening: QAR ${session.openingBalance.toStringAsFixed(2)}',
                                          style: TextStyle(
                                              color: Colors.grey[600],
                                              fontSize: 12),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'Expected: QAR ${session.expectedBalance.toStringAsFixed(2)}',
                                          style: TextStyle(
                                              color: Colors.grey[600],
                                              fontSize: 12),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'Variance: ${variance >= 0 ? '+' : ''}${variance.toStringAsFixed(2)}',
                                          style: TextStyle(
                                            color: variance < 0
                                                ? Colors.red
                                                : (variance > 0
                                                    ? Colors.green
                                                    : Colors.grey[600]),
                                            fontWeight: FontWeight.bold,
                                            fontSize: 12,
                                          ),
                                        ),
                                        if (session.isForceClosed) ...[
                                          const SizedBox(height: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: Colors.orange
                                                  .withValues(alpha: 0.1),
                                              border: Border.all(
                                                  color: Colors.orange
                                                      .withValues(alpha: 0.5)),
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              'Force Closed (${session.activeOrdersAtClose} orders)',
                                              style: TextStyle(
                                                  color: Colors.orange[800],
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.bold),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
                                if (session.closedAt != null) ...[
                                  const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 12),
                                    child: Divider(height: 1),
                                  ),
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      _buildSessionMetricChip(
                                          'Orders',
                                          session.totalOrders.toString(),
                                          Colors.blue),
                                      _buildSessionMetricChip(
                                          'Cash',
                                          'QAR ${session.totalCashSales.toStringAsFixed(0)}',
                                          Colors.teal),
                                      _buildSessionMetricChip(
                                          'Card',
                                          'QAR ${session.totalCardSales.toStringAsFixed(0)}',
                                          Colors.indigo),
                                      _buildSessionMetricChip(
                                          'Online',
                                          'QAR ${session.totalOnlineSales.toStringAsFixed(0)}',
                                          Colors.cyan),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          );
                        }).toList(),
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

  Widget _buildSessionMetricChip(
      String label, String value, MaterialColor color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.circle, size: 8, color: color),
        const SizedBox(width: 4),
        Text('$label: ',
            style: TextStyle(fontSize: 11, color: Colors.grey[600])),
        Text(value,
            style: TextStyle(
                fontSize: 11, fontWeight: FontWeight.w600, color: color[800])),
      ],
    );
  }

  Future<_RegistersAnalyticsData> _loadRegistersAnalytics(
      List<String> branchIds) async {
    if (branchIds.isEmpty) return _RegistersAnalyticsData.empty();

    final docs = await _getDocsForBranchScope(
      FirebaseFirestore.instance
          .collection('pos_registers')
          .where('openedAt',
              isGreaterThanOrEqualTo: Timestamp.fromDate(_dateRange.start))
          .where('openedAt',
              isLessThanOrEqualTo: Timestamp.fromDate(DateTime(
                  _dateRange.end.year,
                  _dateRange.end.month,
                  _dateRange.end.day,
                  23,
                  59,
                  59))),
      branchIds,
    );

    final sessions = docs
        .map((doc) => _RegisterSessionPoint.fromFirestore(doc))
        .toList()
      ..sort((a, b) =>
          (b.closedAt ?? b.openedAt).compareTo((a.closedAt ?? a.openedAt)));

    double totalExpected = 0;
    double totalActual = 0;
    double totalOpeningBalance = 0;
    int forceClosedCount = 0;
    for (var s in sessions) {
      totalOpeningBalance += s.openingBalance;
      if (s.closedAt != null) {
        totalExpected += s.expectedBalance;
        totalActual += s.closingBalance;
      }
      if (s.isForceClosed) {
        forceClosedCount++;
      }
    }

    return _RegistersAnalyticsData(
      totalSessions: sessions.length,
      totalExpected: totalExpected,
      totalActual: totalActual,
      totalVariance: totalActual - totalExpected,
      totalOpeningBalance: totalOpeningBalance,
      sessions: sessions,
      forceClosedCount: forceClosedCount,
    );
  }
}

class _RegisterSessionPoint {
  final String id;
  final List<String> branchIds;
  final String openedBy;
  final String closedBy;
  final DateTime openedAt;
  final DateTime? closedAt;
  final double openingBalance;
  final double closingBalance;
  final double expectedBalance;
  final String notes;
  final int totalOrders;
  final int totalCancelled;
  final double totalCashSales;
  final double totalCardSales;
  final double totalOnlineSales;
  final double totalRefunds;
  final bool isForceClosed;
  final String? overriddenBy;
  final int activeOrdersAtClose;

  _RegisterSessionPoint({
    required this.id,
    required this.branchIds,
    required this.openedBy,
    required this.closedBy,
    required this.openedAt,
    this.closedAt,
    required this.openingBalance,
    required this.closingBalance,
    required this.expectedBalance,
    required this.notes,
    this.totalOrders = 0,
    this.totalCancelled = 0,
    this.totalCashSales = 0.0,
    this.totalCardSales = 0.0,
    this.totalOnlineSales = 0.0,
    this.totalRefunds = 0.0,
    this.isForceClosed = false,
    this.overriddenBy,
    this.activeOrdersAtClose = 0,
  });

  factory _RegisterSessionPoint.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return _RegisterSessionPoint(
      id: doc.id,
      branchIds: data['branchIds'] is List
          ? List<String>.from(data['branchIds'])
          : const <String>[],
      openedBy: data['openedBy'] ?? '',
      closedBy: data['closedBy'] ?? '',
      openedAt:
          (data['openedAt'] as Timestamp?)?.toDate() ?? TimeUtils.nowQatar(),
      closedAt: (data['closedAt'] as Timestamp?)?.toDate(),
      openingBalance: (data['openingBalance'] as num?)?.toDouble() ?? 0.0,
      closingBalance: (data['closingBalance'] as num?)?.toDouble() ?? 0.0,
      expectedBalance: (data['expectedBalance'] as num?)?.toDouble() ?? 0.0,
      notes: data['notes'] ?? '',
      totalOrders: (data['totalOrders'] as num?)?.toInt() ?? 0,
      totalCancelled: (data['totalCancelled'] as num?)?.toInt() ?? 0,
      totalCashSales: (data['totalCashSales'] as num?)?.toDouble() ?? 0.0,
      totalCardSales: (data['totalCardSales'] as num?)?.toDouble() ?? 0.0,
      totalOnlineSales: (data['totalOnlineSales'] as num?)?.toDouble() ?? 0.0,
      totalRefunds: (data['totalRefunds'] as num?)?.toDouble() ?? 0.0,
      isForceClosed: data['isForceClosed'] == true,
      overriddenBy: data['overriddenBy'],
      activeOrdersAtClose: (data['activeOrdersAtClose'] as num?)?.toInt() ?? 0,
    );
  }
}

class _RegistersAnalyticsData {
  final int totalSessions;
  final double totalExpected;
  final double totalActual;
  final double totalVariance;
  final double totalOpeningBalance;
  final int forceClosedCount;
  final List<_RegisterSessionPoint> sessions;

  _RegistersAnalyticsData({
    required this.totalSessions,
    required this.totalExpected,
    required this.totalActual,
    required this.totalVariance,
    required this.totalOpeningBalance,
    required this.sessions,
    this.forceClosedCount = 0,
  });

  factory _RegistersAnalyticsData.empty() => _RegistersAnalyticsData(
        totalSessions: 0,
        totalExpected: 0,
        totalActual: 0,
        totalVariance: 0,
        totalOpeningBalance: 0,
        sessions: const [],
        forceClosedCount: 0,
      );
}

class SalesData {
  final DateTime date;
  final double amount;
  final String label;
  SalesData(this.date, this.amount, this.label);
}

class OrderTypeData {
  final String orderType;
  final int count;
  final Color color;
  OrderTypeData(this.orderType, this.count, this.color);
}

enum _Grouping { daily, weekly, monthly }

class _NamedValue {
  final String name;
  final double value;
  _NamedValue({required this.name, required this.value});
}

class _TimeValuePoint {
  final DateTime date;
  final String label;
  final double value;
  _TimeValuePoint({
    required this.date,
    required this.label,
    required this.value,
  });
}

class _IngredientOption {
  final String id;
  final String name;
  _IngredientOption({required this.id, required this.name});
}

class _DeadStockRow {
  final String name;
  final double currentStock;
  final double currentValue;
  final int? daysSinceLastUsed;
  _DeadStockRow({
    required this.name,
    required this.currentStock,
    required this.currentValue,
    required this.daysSinceLastUsed,
  });
}

class _InventoryAnalyticsData {
  final int ingredientCount;
  final double totalValue;
  final double? turnoverRate;
  final String turnoverNote;
  final double? stockAccuracyPct;
  final String stockAccuracyNote;
  final List<_DeadStockRow> deadStockRows;
  final List<_TimeValuePoint> carryingCostSeries;
  final String carryingCostNote;
  final int lowStockCount;
  final Map<String, double> stockByCategory;

  _InventoryAnalyticsData({
    required this.ingredientCount,
    required this.totalValue,
    required this.turnoverRate,
    required this.turnoverNote,
    required this.stockAccuracyPct,
    required this.stockAccuracyNote,
    required this.deadStockRows,
    required this.carryingCostSeries,
    required this.carryingCostNote,
    required this.lowStockCount,
    required this.stockByCategory,
  });

  factory _InventoryAnalyticsData.empty() => _InventoryAnalyticsData(
        ingredientCount: 0,
        totalValue: 0,
        turnoverRate: null,
        turnoverNote: '',
        stockAccuracyPct: null,
        stockAccuracyNote: '',
        deadStockRows: const [],
        carryingCostSeries: const [],
        carryingCostNote: '',
        lowStockCount: 0,
        stockByCategory: const {},
      );
}

class _FoodCostAnalyticsData {
  final bool isEmpty;
  final double averageFoodCostPercent;
  final double averageCostPerServing;
  final List<_TimeValuePoint> foodCostTrend;
  final List<_TimeValuePoint> costPerServingTrend;
  final List<_NamedValue> topIngredientSpend;
  final List<_IngredientOption> ingredients;
  final Map<String, List<_TimeValuePoint>> ingredientPriceHistory;
  final double totalRevenue;
  final double totalCogs;
  final List<_NamedValue> topProfitableItems;

  _FoodCostAnalyticsData({
    required this.isEmpty,
    required this.averageFoodCostPercent,
    required this.averageCostPerServing,
    required this.foodCostTrend,
    required this.costPerServingTrend,
    required this.topIngredientSpend,
    required this.ingredients,
    required this.ingredientPriceHistory,
    required this.totalRevenue,
    required this.totalCogs,
    required this.topProfitableItems,
  });

  factory _FoodCostAnalyticsData.empty() => _FoodCostAnalyticsData(
        isEmpty: true,
        averageFoodCostPercent: 0,
        averageCostPerServing: 0,
        foodCostTrend: const [],
        costPerServingTrend: const [],
        topIngredientSpend: const [],
        ingredients: const [],
        ingredientPriceHistory: const {},
        totalRevenue: 0,
        totalCogs: 0,
        topProfitableItems: const [],
      );
}

class _WasteAnalyticsData {
  final double totalWasteCost;
  final int wasteCount;
  final double wastePct;
  final double wastePctDelta;
  final Color wastePctColor;
  final List<_TimeValuePoint> groupedWasteSeries;
  final List<_NamedValue> reasonBreakdown;
  final List<_TimeValuePoint> dailyWasteSeries;
  final List<_TimeValuePoint> movingAverageSeries;
  final List<_NamedValue> topWastedItems;
  _WasteAnalyticsData({
    required this.totalWasteCost,
    required this.wasteCount,
    required this.wastePct,
    required this.wastePctDelta,
    required this.wastePctColor,
    required this.groupedWasteSeries,
    required this.reasonBreakdown,
    required this.dailyWasteSeries,
    required this.movingAverageSeries,
    required this.topWastedItems,
  });

  factory _WasteAnalyticsData.empty() => _WasteAnalyticsData(
        totalWasteCost: 0,
        wasteCount: 0,
        wastePct: 0,
        wastePctDelta: 0,
        wastePctColor: Colors.green,
        groupedWasteSeries: const [],
        reasonBreakdown: const [],
        dailyWasteSeries: const [],
        movingAverageSeries: const [],
        topWastedItems: const [],
      );
}

class _SupplierLeadTime {
  final String supplierName;
  final double avgDays;
  _SupplierLeadTime({required this.supplierName, required this.avgDays});
}

class _SupplierCostPoint {
  final String supplierName;
  final double unitCost;
  final DateTime date;
  bool isCheapest;
  _SupplierCostPoint({
    required this.supplierName,
    required this.unitCost,
    required this.date,
    this.isCheapest = false,
  });
}

class _PurchasesAnalyticsData {
  final double totalPurchases;
  final int poCount;
  final int pendingCount;
  final int receivedOrPartialCount;
  final List<_NamedValue> supplierSpend;
  final List<_SupplierLeadTime> supplierLeadTimes;
  final List<_TimeValuePoint> orderFrequencySeries;
  final List<_IngredientOption> ingredients;
  final Map<String, List<_SupplierCostPoint>> ingredientPriceBySupplier;
  _PurchasesAnalyticsData({
    required this.totalPurchases,
    required this.poCount,
    required this.pendingCount,
    required this.receivedOrPartialCount,
    required this.supplierSpend,
    required this.supplierLeadTimes,
    required this.orderFrequencySeries,
    required this.ingredients,
    required this.ingredientPriceBySupplier,
  });

  factory _PurchasesAnalyticsData.empty() => _PurchasesAnalyticsData(
        totalPurchases: 0,
        poCount: 0,
        pendingCount: 0,
        receivedOrPartialCount: 0,
        supplierSpend: const [],
        supplierLeadTimes: const [],
        orderFrequencySeries: const [],
        ingredients: const [],
        ingredientPriceBySupplier: const {},
      );
}

class _FoodCostSummary {
  final double foodCostTotal;
  const _FoodCostSummary({required this.foodCostTotal});
}

// ── Import Graph Support Classes ──────────────────────────────────────────────

class _ChartDataPoint {
  final String label;
  final double value;
  const _ChartDataPoint(this.label, this.value);
}

// ignore: must_be_immutable
class _ImportGraphDialog extends StatefulWidget {
  final List<_ChartDataPoint> dataPoints;
  final String chartTitle;
  final String fileName;

  const _ImportGraphDialog({
    required this.dataPoints,
    required this.chartTitle,
    required this.fileName,
  });

  @override
  State<_ImportGraphDialog> createState() => _ImportGraphDialogState();
}

class _ImportGraphDialogState extends State<_ImportGraphDialog> {
  // 0 = Bar, 1 = Line, 2 = Area
  int _chartType = 0;

  @override
  Widget build(BuildContext context) {
    final maxVal =
        widget.dataPoints.fold<double>(0, (m, d) => d.value > m ? d.value : m);
    final totalVal = widget.dataPoints.fold<double>(0, (s, d) => s + d.value);

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(20),
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: const Color(0xFF0F0F1A),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Colors.deepPurple.withValues(alpha: 0.4)),
          boxShadow: [
            BoxShadow(
              color: Colors.deepPurple.withValues(alpha: 0.3),
              blurRadius: 30,
              spreadRadius: 2,
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Header ────────────────────────────────────────────────────
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Colors.deepPurple.withValues(alpha: 0.3),
                    Colors.transparent
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(24)),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.deepPurple.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.area_chart_outlined,
                        color: Colors.deepPurpleAccent, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.chartTitle,
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 16),
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '${widget.fileName}  ·  ${widget.dataPoints.length} data points',
                          style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.5),
                              fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, color: Colors.white70),
                  ),
                ],
              ),
            ),

            // ── Chart Type Toggle ─────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Row(
                children: [
                  _chartTypeBtn(0, Icons.bar_chart, 'Bar'),
                  const SizedBox(width: 8),
                  _chartTypeBtn(1, Icons.show_chart, 'Line'),
                  const SizedBox(width: 8),
                  _chartTypeBtn(2, Icons.area_chart, 'Area'),
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.green.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.green.withValues(alpha: 0.4)),
                    ),
                    child: Text(
                      'Total: ${totalVal.toStringAsFixed(1)}',
                      style: const TextStyle(
                          color: Colors.greenAccent,
                          fontSize: 11,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),

            // ── Chart ─────────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: SizedBox(
                height: 240,
                child: SfCartesianChart(
                  backgroundColor: Colors.transparent,
                  plotAreaBackgroundColor: Colors.transparent,
                  borderColor: Colors.transparent,
                  primaryXAxis: CategoryAxis(
                    labelStyle:
                        const TextStyle(color: Colors.white60, fontSize: 9),
                    maximumLabels: 8,
                    labelRotation: -30,
                    axisLine: const AxisLine(color: Colors.white24),
                    majorGridLines:
                        const MajorGridLines(color: Colors.transparent),
                    majorTickLines: const MajorTickLines(color: Colors.white24),
                  ),
                  primaryYAxis: NumericAxis(
                    maximum: maxVal * 1.15,
                    labelStyle:
                        const TextStyle(color: Colors.white60, fontSize: 9),
                    axisLine: const AxisLine(color: Colors.white24),
                    majorGridLines: const MajorGridLines(
                        color: Colors.white12, dashArray: [4, 2]),
                    majorTickLines:
                        const MajorTickLines(color: Colors.transparent),
                  ),
                  tooltipBehavior: TooltipBehavior(enable: true),
                  series: [
                    if (_chartType == 0)
                      ColumnSeries<_ChartDataPoint, String>(
                        dataSource: widget.dataPoints,
                        xValueMapper: (d, _) => d.label,
                        yValueMapper: (d, _) => d.value,
                        name: widget.chartTitle,
                        gradient: LinearGradient(
                          colors: [
                            Colors.deepPurpleAccent,
                            Colors.purpleAccent.withValues(alpha: 0.6),
                          ],
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                        ),
                        borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(6)),
                      )
                    else if (_chartType == 1)
                      LineSeries<_ChartDataPoint, String>(
                        dataSource: widget.dataPoints,
                        xValueMapper: (d, _) => d.label,
                        yValueMapper: (d, _) => d.value,
                        name: widget.chartTitle,
                        color: Colors.deepPurpleAccent,
                        width: 2.5,
                        markerSettings: const MarkerSettings(
                          isVisible: true,
                          color: Colors.white,
                          borderColor: Colors.deepPurpleAccent,
                          borderWidth: 2,
                          height: 8,
                          width: 8,
                        ),
                      )
                    else
                      AreaSeries<_ChartDataPoint, String>(
                        dataSource: widget.dataPoints,
                        xValueMapper: (d, _) => d.label,
                        yValueMapper: (d, _) => d.value,
                        name: widget.chartTitle,
                        color: Colors.deepPurpleAccent.withValues(alpha: 0.4),
                        borderColor: Colors.deepPurpleAccent,
                        borderWidth: 2,
                        gradient: LinearGradient(
                          colors: [
                            Colors.deepPurpleAccent.withValues(alpha: 0.6),
                            Colors.deepPurpleAccent.withValues(alpha: 0.0),
                          ],
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                        ),
                      ),
                  ],
                ),
              ),
            ),

            // ── Data Table Preview (first 8 rows) ─────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text(
                'Data Preview',
                style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.45),
                    fontSize: 10,
                    letterSpacing: 1,
                    fontWeight: FontWeight.bold),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 140),
              child: ListView.builder(
                shrinkWrap: true,
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                itemCount:
                    widget.dataPoints.length > 8 ? 8 : widget.dataPoints.length,
                itemBuilder: (ctx, i) {
                  final d = widget.dataPoints[i];
                  final pct = totalVal > 0 ? (d.value / totalVal * 100) : 0.0;
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2.5),
                    child: Row(
                      children: [
                        Text('${i + 1}.',
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.3),
                                fontSize: 10)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(d.label,
                              style: const TextStyle(
                                  color: Colors.white70, fontSize: 11),
                              overflow: TextOverflow.ellipsis),
                        ),
                        Text(
                          d.value.toStringAsFixed(1),
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 11),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          width: 60,
                          height: 4,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(2),
                            color: Colors.white12,
                          ),
                          child: FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: pct / 100,
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(2),
                                color: Colors.deepPurpleAccent,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${pct.toStringAsFixed(1)}%',
                          style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.4),
                              fontSize: 9),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            if (widget.dataPoints.length > 8)
              Padding(
                padding: const EdgeInsets.only(left: 20, bottom: 8),
                child: Text(
                  '... and ${widget.dataPoints.length - 8} more rows',
                  style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.3), fontSize: 10),
                ),
              ),

            // ── Footer ────────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.deepPurple,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Close',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chartTypeBtn(int type, IconData icon, String label) {
    final isSelected = _chartType == type;
    return InkWell(
      onTap: () => setState(() => _chartType = type),
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? Colors.deepPurple.withValues(alpha: 0.4)
              : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
              color: isSelected
                  ? Colors.deepPurpleAccent
                  : Colors.white.withValues(alpha: 0.1)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 14,
                color: isSelected ? Colors.deepPurpleAccent : Colors.white54),
            const SizedBox(width: 4),
            Text(label,
                style: TextStyle(
                    fontSize: 11,
                    color: isSelected ? Colors.white : Colors.white54,
                    fontWeight:
                        isSelected ? FontWeight.bold : FontWeight.normal)),
          ],
        ),
      ),
    );
  }
}

class _PieData {
  final String xData;
  final num yData;
  final Color color;
  _PieData(this.xData, this.yData, this.color);
}

String _getMobileCardExplanation(String label) {
  final cleanLabel = label.trim().toLowerCase();
  if (cleanLabel.contains('revenue')) {
    return 'Total gross revenue generated from all billable orders. Billable orders include completed, delivered, paid, and collected orders, excluding cancelled or refunded orders.';
  } else if (cleanLabel.contains('avg order') || cleanLabel.contains('average order value') || cleanLabel == 'aov') {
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

  const FlippableCard({
    super.key,
    required this.front,
    required this.back,
  });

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
    _animation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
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
