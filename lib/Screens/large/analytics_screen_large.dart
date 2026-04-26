import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:syncfusion_flutter_charts/charts.dart';
import 'package:file_saver/file_saver.dart';
import '../../utils/responsive_helper.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart'; // UserScopeService
import '../../constants.dart';
import '../../Widgets/ExportReportDialog.dart';
import '../../services/staff/staff_service.dart';
import '../../utils/currency_formatter.dart';

class AnalyticsScreenLarge extends StatefulWidget {
  const AnalyticsScreenLarge({super.key});

  @override
  State<AnalyticsScreenLarge> createState() => _AnalyticsScreenLargeState();
}

class _AnalyticsScreenLargeState extends State<AnalyticsScreenLarge> {
  final GlobalKey<SfCartesianChartState> _chartKey = GlobalKey();

  DateTimeRange _dateRange = DateTimeRange(
    start: DateTime.now().subtract(const Duration(days: 7)),
    end: DateTime.now(),
  );
  String _orderTypeFilter = 'All';
  String _statusFilter = 'All';

  // Industrial Grade Palette Getters
  Color get appPrimary => Theme.of(context).colorScheme.primary;
  Color get appBackground => Theme.of(context).scaffoldBackgroundColor;
  Color get appSurface => Theme.of(context).cardColor;
  Color get appText =>
      Theme.of(context).textTheme.bodyLarge?.color ??
      (Theme.of(context).brightness == Brightness.dark
          ? Colors.white
          : Colors.black87);
  Color get appTextVariant =>
      Theme.of(context).textTheme.bodySmall?.color?.withOpacity(0.6) ??
      Colors.grey;
  Color get appBorder => Theme.of(context).dividerColor;
  Color get appTertiary => Colors.orange;
  Color get appError => Colors.red;

  Color get chartPrimary => appPrimary;
  Color get chartSecondary => Colors.orange;
  Color get chartTertiary => Colors.blue;
  Color get chartQuaternary => Colors.teal;

  Color get chartLabelColor => appText;
  Color get chartGridColor => appBorder;

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final effectiveBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final primaryColor = theme.primaryColor;

    return Scaffold(
      backgroundColor: appBackground,
      body: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance
            .collection('Orders')
            .where('timestamp', isGreaterThanOrEqualTo: _dateRange.start)
            .where('timestamp', isLessThanOrEqualTo: _dateRange.end)
            .snapshots(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return Center(
                child: CircularProgressIndicator(color: primaryColor));
          }

          final allOrders = snapshot.data?.docs.where((doc) {
                final data = doc.data() as Map<String, dynamic>;

                // 1. Branch Filter
                final docBranchIds = (data['branchIds'] as List?)
                        ?.map((e) => e.toString())
                        .toList() ??
                    [];
                bool matchesBranch = false;
                for (var id in effectiveBranchIds) {
                  if (docBranchIds.contains(id)) {
                    matchesBranch = true;
                    break;
                  }
                }
                if (!matchesBranch) return false;

                // 2. Order Type Filter
                if (_orderTypeFilter != 'All') {
                  final normalizedDocType = AppConstants.normalizeOrderType(
                      data['Order_type']?.toString());
                  final normalizedFilter =
                      AppConstants.normalizeOrderType(_orderTypeFilter);
                  if (normalizedDocType != normalizedFilter) return false;
                }

                // 3. Status Filter
                if (_statusFilter != 'All') {
                  final rawStatus = data['status']?.toString() ?? '';
                  final normalizedDocStatus =
                      AppConstants.normalizeStatus(rawStatus).toLowerCase();
                  if (_statusFilter == 'Completed') {
                    const completedStatuses = {
                      AppConstants.statusDelivered, // 'delivered'
                      AppConstants.statusPaid, // 'paid'
                      AppConstants.statusCollected, // 'collected'
                    };
                    if (!completedStatuses.contains(normalizedDocStatus))
                      return false;
                  } else {
                    final normalizedFilter = _statusFilter.toLowerCase();
                    if (normalizedDocStatus != normalizedFilter) return false;
                  }
                }

                return true;
              }).toList() ??
              [];

          if (allOrders.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.analytics_outlined,
                      size: 80, color: appTextVariant.withOpacity(0.2)),
                  const SizedBox(height: 24),
                  Text(
                    'No Data Available',
                    style: textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold, color: appTextVariant),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Try adjusting your date range or filters.',
                    style: textTheme.bodyMedium
                        ?.copyWith(color: appTextVariant.withOpacity(0.7)),
                  ),
                ],
              ),
            );
          }

          return SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildHeader(
                    textTheme, primaryColor, userScope, branchFilter, context),
                const SizedBox(height: 32),
                _buildFilterRow(primaryColor),
                const SizedBox(height: 40),
                _buildKPIGrid(allOrders, primaryColor),
                const SizedBox(height: 32),
                _buildBentoMain(allOrders, primaryColor),
                const SizedBox(height: 32),
                _buildLeaderboardsRow(allOrders, primaryColor),
                const SizedBox(height: 32),
                _buildLiveTransactionTable(allOrders, primaryColor),
                const SizedBox(height: 32),
                _buildPayrollExpensesReport(primaryColor, effectiveBranchIds),
                const SizedBox(height: 32),
                _buildAttendanceAnalytics(primaryColor, effectiveBranchIds),
                const SizedBox(height: 48),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildHeader(
      TextTheme textTheme,
      Color primaryColor,
      UserScopeService userScope,
      BranchFilterService branchFilter,
      BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (Navigator.canPop(context))
          Padding(
            padding: const EdgeInsets.only(right: 20),
            child: IconButton(
              icon: Icon(Icons.arrow_back_rounded,
                  color: theme.textTheme.headlineLarge?.color, size: 28),
              onPressed: () => Navigator.pop(context),
              tooltip: 'Back',
              style: IconButton.styleFrom(
                backgroundColor: theme.cardColor,
                padding: const EdgeInsets.all(12),
                side: BorderSide(color: theme.dividerColor),
              ),
            ),
          ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'ANALYTICS HUB',
                style: textTheme.headlineLarge?.copyWith(
                  fontWeight: FontWeight.w900,
                  color: theme.textTheme.headlineLarge?.color,
                  letterSpacing: -1,
                  fontSize: 36,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Real-time performance monitoring across all channels',
                style: textTheme.bodyMedium?.copyWith(
                    color: theme.textTheme.bodySmall?.color?.withOpacity(0.6),
                    fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ),
        Row(
          children: [
            _buildExportButton(primaryColor),
            const SizedBox(width: 16),
            _buildDateRangePresets(primaryColor),
          ],
        ),
      ],
    );
  }

  Widget _buildExportButton(Color primaryColor) {
    return ElevatedButton.icon(
      onPressed: () {
        ExportReportDialog.show(context, preSelectedSections: {
          'sales_summary',
          'revenue_by_source',
          'revenue_by_branch',
          'item_wise_sales',
        });
      },
      icon: Icon(Icons.download_rounded, size: 18),
      label: Text('Export Report'),
      style: ElevatedButton.styleFrom(
        backgroundColor: Theme.of(context).brightness == Brightness.dark
            ? primaryColor
            : Colors.white,
        foregroundColor: Theme.of(context).brightness == Brightness.dark
            ? Colors.white
            : primaryColor,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: BorderSide(
            color: primaryColor.withOpacity(
                Theme.of(context).brightness == Brightness.dark ? 1 : 0.5)),
      ),
    );
  }

  Widget _buildFilterRow(Color primaryColor) {
    return Row(
      children: [
        // Branch Selector (if Super Admin or multi-branch)
        Consumer2<UserScopeService, BranchFilterService>(
          builder: (context, userScope, branchFilter, _) {
            if (userScope.branchIds.length <= 1 && !userScope.isSuperAdmin)
              return const SizedBox.shrink();

            return _buildDropdown(
              label: 'Branch Selection',
              value: branchFilter.selectedBranchId ?? 'All',
              items: [
                const DropdownMenuItem(
                    value: 'All', child: Text('All Branches')),
                ...branchFilter.branchNames.entries.map((e) =>
                    DropdownMenuItem(value: e.key, child: Text(e.value))),
              ],
              onChanged: (val) {
                branchFilter.selectBranch(val == 'All' ? null : val);
              },
            );
          },
        ),
        const SizedBox(width: 16),
        _buildDropdown(
          label: 'Order Type',
          value: _orderTypeFilter,
          items: ['All', 'Delivery', 'Takeaway', 'Dine-in']
              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
              .toList(),
          onChanged: (val) => setState(() => _orderTypeFilter = val!),
        ),
        const SizedBox(width: 16),
        _buildDropdown(
          label: 'Status',
          value: _statusFilter,
          items: [
            'All',
            'Pending',
            'Preparing',
            'Ready',
            'Completed',
            'Cancelled'
          ].map((e) => DropdownMenuItem(value: e, child: Text(e))).toList(),
          onChanged: (val) => setState(() => _statusFilter = val!),
        ),
      ],
    );
  }

  Widget _buildDropdown(
      {required String label,
      required String value,
      required List<DropdownMenuItem<String>> items,
      required void Function(String?) onChanged}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withOpacity(0.05)
            : Colors.grey[50],
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$label: ',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).hintColor)),
          DropdownButton<String>(
            value: value,
            underline: const SizedBox(),
            items: items,
            onChanged: onChanged,
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).textTheme.bodyLarge?.color),
            icon: Icon(Icons.expand_more, size: 16),
          ),
        ],
      ),
    );
  }

  Widget _buildDateRangePresets(Color primaryColor) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(
        children: [
          _buildPresetButton('Last 24h', _isLast24h(), primaryColor),
          _buildPresetButton('Last 7 Days', _isLast7Days(), primaryColor),
          _buildPresetButton('Last 30 Days', _isLast30Days(), primaryColor),
          const SizedBox(width: 8),
          _buildCustomRangeButton(primaryColor),
        ],
      ),
    );
  }

  bool _isLast24h() {
    final now = DateTime.now();
    return _dateRange.end.isAfter(now.subtract(const Duration(minutes: 5))) &&
        _dateRange.start
            .isAfter(now.subtract(const Duration(hours: 24, minutes: 5)));
  }

  bool _isLast7Days() {
    final now = DateTime.now();
    return !_isLast24h() &&
        _dateRange.start
            .isAfter(now.subtract(const Duration(days: 7, hours: 1)));
  }

  bool _isLast30Days() {
    final now = DateTime.now();
    return !_isLast7Days() &&
        !_isLast24h() &&
        _dateRange.start
            .isAfter(now.subtract(const Duration(days: 30, hours: 1)));
  }

  Widget _buildPresetButton(String label, bool isSelected, Color primaryColor) {
    return InkWell(
      onTap: () {
        setState(() {
          if (label == 'Last 24h')
            _dateRange = DateTimeRange(
                start: DateTime.now().subtract(const Duration(hours: 24)),
                end: DateTime.now());
          if (label == 'Last 7 Days')
            _dateRange = DateTimeRange(
                start: DateTime.now().subtract(const Duration(days: 7)),
                end: DateTime.now());
          if (label == 'Last 30 Days')
            _dateRange = DateTimeRange(
                start: DateTime.now().subtract(const Duration(days: 30)),
                end: DateTime.now());
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? primaryColor : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: TextStyle(
              color: isSelected ? Colors.white : Theme.of(context).hintColor,
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.w900 : FontWeight.w500),
        ),
      ),
    );
  }

  Widget _buildCustomRangeButton(Color primaryColor) {
    return InkWell(
      onTap: () async {
        final picked = await showDateRangePicker(
            context: context,
            firstDate: DateTime(2020),
            lastDate: DateTime.now(),
            initialDateRange: _dateRange);
        if (picked != null) setState(() => _dateRange = picked);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark
              ? Colors.white.withOpacity(0.05)
              : Colors.grey[50],
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Theme.of(context).dividerColor),
        ),
        child: Row(
          children: [
            Icon(Icons.calendar_today, size: 14, color: primaryColor),
            const SizedBox(width: 8),
            Text('Custom Range',
                style: TextStyle(
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
            const SizedBox(width: 4),
            Icon(Icons.expand_more,
                size: 12, color: Theme.of(context).hintColor),
          ],
        ),
      ),
    );
  }

  Widget _buildKPIGrid(List<QueryDocumentSnapshot> orders, Color primaryColor) {
    double totalRevenue = 0;
    int totalOrders = orders.length;
    int cancelledOrders = 0;

    for (var doc in orders) {
      final data = doc.data() as Map<String, dynamic>;
      final status = (data['status']?.toString() ?? '').toLowerCase();

      // Accuracy: Only successful/in-progress orders contribute to revenue
      // (Exclude cancelled, failed)
      bool isSuccessful = status != 'cancelled' && status != 'failed';

      if (isSuccessful) {
        totalRevenue += (data['totalAmount'] as num?)?.toDouble() ?? 0;
      } else {
        cancelledOrders++;
      }
    }

    double avgOrder =
        totalOrders > 0 ? totalRevenue / (totalOrders - cancelledOrders) : 0;
    if (totalOrders - cancelledOrders <= 0) avgOrder = 0;

    double problemRate =
        totalOrders > 0 ? (cancelledOrders / totalOrders) * 100 : 0;

    // Robust Repeat Customer Rate Calculation
    final Map<String, int> userOrderCounts = {};
    for (var doc in orders) {
      final data = doc.data() as Map<String, dynamic>;
      final userId = data['userEmail']?.toString() ??
          data['customerPhone']?.toString() ??
          data['userId']?.toString();
      if (userId != null && userId.isNotEmpty) {
        userOrderCounts[userId] = (userOrderCounts[userId] ?? 0) + 1;
      }
    }

    int repeatCustomers =
        userOrderCounts.values.where((count) => count > 1).length;
    double repeatRate = userOrderCounts.isNotEmpty
        ? (repeatCustomers / userOrderCounts.length) * 100
        : 0;

    return Row(
      children: [
        Expanded(
            child: _buildKPICard(
                'Total Revenue',
                CurrencyFormatter.format(totalRevenue),
                '+8.2%',
                appTertiary,
                Icons.payments,
                0.8)),
        const SizedBox(width: 16),
        Expanded(
            child: _buildKPICard(
                'Avg Order Value',
                CurrencyFormatter.format(avgOrder),
                '+3.1%',
                appPrimary,
                Icons.shopping_basket,
                0.65)),
        const SizedBox(width: 16),
        Expanded(
            child: _buildKPICard(
                'Problem Rate',
                '${problemRate.toStringAsFixed(1)}%',
                '-2.4%',
                appError,
                Icons.report_problem,
                0.15)),
        const SizedBox(width: 16),
        Expanded(
            child: _buildKPICard(
                'Repeat Customers',
                '${repeatRate.toStringAsFixed(1)}%',
                '+12.5%',
                Colors.blue,
                Icons.person_add,
                0.4)),
      ],
    );
  }

  Future<void> _exportSalesTrend() async {
    try {
      final ui.Image? data =
          await _chartKey.currentState?.toImage(pixelRatio: 3.0);
      if (data == null) return;
      final byteData = await data.toByteData(format: ui.ImageByteFormat.png);
      final Uint8List imageBytes = byteData!.buffer.asUint8List();

      final String fileName =
          "Sales_Trend_${DateTime.now().millisecondsSinceEpoch}";

      // Use file_saver instead of dart:io File for web compatibility
      await FileSaver.instance.saveFile(
        name: fileName,
        bytes: imageBytes,
        fileExtension: 'png',
        mimeType: MimeType.other,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Graph exported successfully'),
              backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Failed to export graph: $e'),
              backgroundColor: Colors.red),
        );
      }
    }
  }

  Widget _buildKPICard(String label, String value, String trend, Color color,
      IconData icon, double progress) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: 20, vertical: 12), // Reduced vertical padding
      decoration: BoxDecoration(
        color: appSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 10,
            offset: const Offset(0, 4),
          )
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                      color: color.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(12)),
                  child: Icon(icon, color: color, size: 20)),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                    color: color.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(20)),
                child: Row(
                  children: [
                    Icon(
                        trend.startsWith('+')
                            ? Icons.trending_up
                            : (trend == 'Static'
                                ? Icons.remove
                                : Icons.trending_down),
                        color: color,
                        size: 10),
                    const SizedBox(width: 4),
                    Text(trend,
                        style: TextStyle(
                            color: color,
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.5)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label.toUpperCase(),
                  style: TextStyle(
                      color: appTextVariant.withOpacity(0.7),
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2)),
              const SizedBox(height: 4),
              Text(value,
                  style: TextStyle(
                      color: appText,
                      fontSize: 24, // Reduced from 32
                      fontWeight: FontWeight.w900,
                      letterSpacing: -1)),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: progress,
              backgroundColor: Theme.of(context).dividerColor.withOpacity(0.5),
              valueColor: AlwaysStoppedAnimation<Color>(color),
              minHeight: 3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBentoMain(
      List<QueryDocumentSnapshot> orders, Color primaryColor) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 2, child: _buildSalesTrendSection(orders, primaryColor)),
        const SizedBox(width: 24),
        Expanded(
            flex: 1,
            child: _buildChannelDistributionSection(orders, primaryColor)),
      ],
    );
  }

  Widget _buildSalesTrendSection(
      List<QueryDocumentSnapshot> orders, Color primaryColor) {
    final diff = _dateRange.end.difference(_dateRange.start);
    final isHourly = diff.inHours <= 48;

    final Map<String, double> salesData = {};

    if (isHourly) {
      // Initialize all hours in the range
      for (int i = 0; i <= diff.inHours; i++) {
        final time = _dateRange.start.add(Duration(hours: i));
        final label = DateFormat('HH:00').format(time);
        salesData[label] = 0;
      }

      for (var doc in orders) {
        final data = doc.data() as Map<String, dynamic>;
        final timestamp = (data['timestamp'] as Timestamp).toDate();
        final label = DateFormat('HH:00').format(timestamp);
        if (salesData.containsKey(label)) {
          salesData[label] = salesData[label]! +
              ((data['totalAmount'] as num?)?.toDouble() ?? 0);
        }
      }
    } else {
      // Initialize all days in range
      for (int i = 0; i <= diff.inDays; i++) {
        final time = _dateRange.start.add(Duration(days: i));
        final label = DateFormat('MMM dd').format(time);
        salesData[label] = 0;
      }

      for (var doc in orders) {
        final data = doc.data() as Map<String, dynamic>;
        final timestamp = (data['timestamp'] as Timestamp).toDate();
        final label = DateFormat('MMM dd').format(timestamp);
        if (salesData.containsKey(label)) {
          salesData[label] = salesData[label]! +
              ((data['totalAmount'] as num?)?.toDouble() ?? 0);
        }
      }
    }

    final trendData = salesData.entries.map((e) {
      return {'label': e.key, 'value': e.value};
    }).toList();

    return Container(
      height: 500,
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: appSurface,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: appBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 20,
            offset: const Offset(0, 10),
          )
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(isHourly ? 'Hourly Sales' : 'Sales Trend',
                    style: TextStyle(
                        color: appText,
                        fontSize: 20,
                        fontWeight: FontWeight.bold)),
                Text(
                    isHourly
                        ? 'Volume breakdown by hour'
                        : 'Daily order volume distribution',
                    style: TextStyle(
                        color: appTextVariant.withOpacity(0.6), fontSize: 14)),
              ]),
              Row(children: [
                Tooltip(
                  message: 'Export Current Graph',
                  child: InkWell(
                    onTap: _exportSalesTrend,
                    borderRadius: BorderRadius.circular(12),
                    child: _buildSmallIconBtn(Icons.download_rounded),
                  ),
                ),
                const SizedBox(width: 8),
                _buildSmallIconBtn(Icons.more_vert)
              ]),
            ],
          ),
          const SizedBox(height: 32),
          Expanded(
            child: SfCartesianChart(
              key: _chartKey,
              plotAreaBorderWidth: 0,
              backgroundColor: Colors.transparent,
              primaryXAxis: CategoryAxis(
                axisLine: AxisLine(width: 1, color: chartGridColor),
                majorGridLines: const MajorGridLines(width: 0),
                labelStyle: TextStyle(
                    color: chartLabelColor,
                    fontSize: 10,
                    fontWeight: FontWeight.bold),
                labelRotation: isHourly ? -45 : 0,
              ),
              primaryYAxis: NumericAxis(
                isVisible: true,
                axisLine: const AxisLine(width: 0),
                labelStyle: TextStyle(
                    color: chartLabelColor.withOpacity(0.8), fontSize: 10),
                majorGridLines: MajorGridLines(
                    width: 1, color: chartGridColor, dashArray: const [5, 5]),
              ),
              series: <CartesianSeries<dynamic, String>>[
                ColumnSeries<dynamic, String>(
                  dataSource: trendData,
                  xValueMapper: (datum, _) => datum['label'],
                  yValueMapper: (datum, _) => datum['value'],
                  borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
                  color: chartPrimary,
                ),
              ],
              tooltipBehavior: TooltipBehavior(
                  enable: true, header: isHourly ? 'Hour' : 'Date'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChannelDistributionSection(
      List<QueryDocumentSnapshot> orders, Color primaryColor) {
    int delivery = 0, takeaway = 0, dinein = 0, qrtable = 0;
    for (var doc in orders) {
      final data = doc.data() as Map<String, dynamic>;
      final type =
          AppConstants.normalizeOrderType(data['Order_type']?.toString());
      final source = data['orderSource']?.toString();
      
      if (source == 'qr_table') {
        qrtable++;
      } else if (type == AppConstants.orderTypeDelivery) {
        delivery++;
      } else if (type == AppConstants.orderTypeTakeaway ||
          type == AppConstants.orderTypePickup) {
        takeaway++;
      } else if (type == AppConstants.orderTypeDineIn) {
        dinein++;
      }
    }
    int total = orders.length;

    final channelData = [
      {
        'label': 'Dine In',
        'value': total > 0 ? (dinein / total * 100).toDouble() : 0.0,
        'color': chartPrimary,
        'raw': dinein
      },
      {
        'label': 'Take Away',
        'value': total > 0 ? (takeaway / total * 100).toDouble() : 0.0,
        'color': chartSecondary,
        'raw': takeaway
      },
      {
        'label': 'Delivery',
        'value': total > 0 ? (delivery / total * 100).toDouble() : 0.0,
        'color': chartTertiary,
        'raw': delivery
      },
      {
        'label': 'QR Table',
        'value': total > 0 ? (qrtable / total * 100).toDouble() : 0.0,
        'color': Colors.cyan,
        'raw': qrtable
      },
    ];

    return Container(
      height: 500,
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: appSurface,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: appBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 20,
            offset: const Offset(0, 10),
          )
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Channel Dist.',
              style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 20,
                  fontWeight: FontWeight.bold)),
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
                    widget: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(total.toString(),
                      style: TextStyle(
                          color: chartLabelColor,
                          fontSize: 28,
                          fontWeight: FontWeight.bold)),
                  Text('TOTAL VOL',
                      style: TextStyle(
                          color: chartLabelColor.withOpacity(0.6),
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1)),
                ])),
              ],
            ),
          ),
          const SizedBox(height: 24), // Reduced spacing
          _buildChannelLegend(
              'Dine In',
              '${(channelData[0]['value'] as num).toStringAsFixed(0)}%',
              primaryColor),
          _buildChannelLegend(
              'Take Away',
              '${(channelData[1]['value'] as num).toStringAsFixed(0)}%',
              Colors.orange),
          _buildChannelLegend(
              'Delivery',
              '${(channelData[2]['value'] as num).toStringAsFixed(0)}%',
              Colors.blue),
          _buildChannelLegend(
              'QR Table',
              '${(channelData[3]['value'] as num).toStringAsFixed(0)}%',
              Colors.cyan),
        ],
      ),
    );
  }

  Widget _buildChannelLegend(String label, String pct, Color color) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Row(children: [
          Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 12),
          Text(label,
              style: TextStyle(
                  color: appText, fontSize: 14, fontWeight: FontWeight.w600))
        ]),
        Text(pct,
            style: TextStyle(
                color: appText, fontSize: 14, fontWeight: FontWeight.bold)),
      ],
    );
  }

  Widget _buildLeaderboardsRow(
      List<QueryDocumentSnapshot> orders, Color primaryColor) {
    return Row(
      children: [
        Expanded(child: _buildRiderLeaderboard(orders, primaryColor)),
        const SizedBox(width: 24),
        Expanded(child: _buildProductLeaderboard(orders, primaryColor)),
        const SizedBox(width: 24),
        Expanded(child: _buildCustomerLeaderboard(orders, primaryColor)),
      ],
    );
  }

  Widget _buildRiderLeaderboard(
      List<QueryDocumentSnapshot> orders, Color primaryColor) {
    if (orders.isEmpty)
      return _buildLeaderboardBox(
          'Top Riders', Icons.delivery_dining, primaryColor, [
        Center(
            child: Text('No data',
                style: TextStyle(
                    color: Theme.of(context).hintColor, fontSize: 12)))
      ]);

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
    final topRiders = sortedRiders.take(2).toList();

    return _buildLeaderboardBox(
        'Top Riders', Icons.delivery_dining, primaryColor, [
      if (topRiders.isEmpty)
        Center(
            child: Text('No delivery data',
                style: TextStyle(color: Colors.grey, fontSize: 12)))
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
              primaryColor);
        }),
    ]);
  }

  Widget _buildProductLeaderboard(
      List<QueryDocumentSnapshot> orders, Color primaryColor) {
    if (orders.isEmpty)
      return _buildLeaderboardBox(
          'Best Sellers', Icons.restaurant_menu, primaryColor, [
        Center(
            child: Text('No data',
                style: TextStyle(color: Colors.grey, fontSize: 12)))
      ]);

    final Map<String, int> productSales = {};
    for (var doc in orders) {
      final data = doc.data() as Map<String, dynamic>;
      // Support both 'items' (POS) and 'cart' (Legacy/Web)
      final items = (data['items'] ?? data['cart']) as List? ?? [];
      for (var item in items) {
        final name = item['name']?.toString() ?? 'Unknown';
        final qty = (item['quantity'] as num?)?.toInt() ?? 1;
        productSales[name] = (productSales[name] ?? 0) + qty;
      }
    }
    final sortedProducts = productSales.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topProducts = sortedProducts.take(2).toList();

    return _buildLeaderboardBox(
        'Best Sellers', Icons.restaurant_menu, primaryColor, [
      if (topProducts.isEmpty)
        Center(
            child: Text('No data',
                style: TextStyle(
                    color: Theme.of(context).hintColor, fontSize: 12)))
      else
        ...topProducts.map((e) => _buildLeaderboardItem(
            e.key,
            '${e.value} Sold',
            e == topProducts.first ? '#1 Choice' : 'Popular',
            '',
            '',
            primaryColor,
            isProduct: true)),
    ]);
  }

  Widget _buildCustomerLeaderboard(
      List<QueryDocumentSnapshot> orders, Color primaryColor) {
    if (orders.isEmpty)
      return _buildLeaderboardBox('Loyal Patrons', Icons.groups, primaryColor, [
        Center(
            child: Text('No data',
                style: TextStyle(
                    color: Theme.of(context).hintColor, fontSize: 12)))
      ]);

    final Map<String, double> customerSpend = {};
    for (var doc in orders) {
      final data = doc.data() as Map<String, dynamic>;
      final name = data['customerName']?.toString() ??
          data['customerPhone']?.toString() ??
          'Guest';
      customerSpend[name] = (customerSpend[name] ?? 0) +
          ((data['totalAmount'] as num?)?.toDouble() ?? 0);
    }
    final sortedCustomers = customerSpend.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topCustomers = sortedCustomers.take(2).toList();

    return _buildLeaderboardBox('Loyal Patrons', Icons.groups, primaryColor, [
      if (topCustomers.isEmpty)
        Center(
            child: Text('No customer data',
                style: TextStyle(
                    color: Theme.of(context).hintColor, fontSize: 12)))
      else
        ...topCustomers.map((e) => _buildLeaderboardItem(
            e.key,
            'LTV Enthusiast',
            CurrencyFormatter.format(e.value),
            e.key.substring(0, 2).toUpperCase(),
            '',
            primaryColor,
            isAvatar: true)),
    ]);
  }

  Widget _buildLeaderboardBox(
      String title, IconData icon, Color primaryColor, List<Widget> items) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Theme.of(context).dividerColor)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(title,
              style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 18,
                  fontWeight: FontWeight.bold)),
          Icon(Icons.info_outline, color: Theme.of(context).hintColor, size: 20)
        ]),
        const SizedBox(height: 24),
        ...items,
      ]),
    );
  }

  Widget _buildLeaderboardItem(String name, String sub, String stat,
      String rank, String img, Color primaryColor,
      {bool isProduct = false, bool isAvatar = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: isProduct && stat == '#1 Choice'
                ? primaryColor.withOpacity(0.05)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12)),
        child: Row(
          children: [
            if (isAvatar)
              Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                      color: Theme.of(context).dividerColor,
                      shape: BoxShape.circle),
                  alignment: Alignment.center,
                  child: Text(rank,
                      style: TextStyle(
                          color: Theme.of(context).textTheme.bodyLarge?.color,
                          fontSize: 12,
                          fontWeight: FontWeight.bold)))
            else
              Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                      color: Theme.of(context).dividerColor,
                      borderRadius: BorderRadius.circular(isProduct ? 8 : 20)),
                  child: Icon(Icons.person,
                      color: Theme.of(context).hintColor.withOpacity(0.5),
                      size: 20)),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(name,
                      style: TextStyle(
                          color: Theme.of(context).textTheme.bodyLarge?.color,
                          fontSize: 14,
                          fontWeight: FontWeight.bold),
                      overflow: TextOverflow.ellipsis),
                  Text(sub,
                      style: TextStyle(
                          color: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.color
                              ?.withOpacity(0.6),
                          fontSize: 10,
                          fontWeight: FontWeight.w500))
                ])),
            Text(stat,
                style: TextStyle(
                    color: primaryColor,
                    fontSize: 14,
                    fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  Widget _buildLiveTransactionTable(
      List<QueryDocumentSnapshot> orders, Color primaryColor) {
    final now = DateTime.now();
    final startOfToday = DateTime(now.year, now.month, now.day);

    // Filter only current day transactions
    final todayOrders = orders.where((doc) {
      final data = doc.data() as Map<String, dynamic>;
      final ts = (data['timestamp'] as Timestamp?)?.toDate();
      return ts != null && ts.isAfter(startOfToday);
    }).toList();

    // Sort by timestamp descending
    todayOrders.sort((a, b) {
      final aTs = ((a.data() as Map<String, dynamic>)['timestamp'] as Timestamp)
          .toDate();
      final bTs = ((b.data() as Map<String, dynamic>)['timestamp'] as Timestamp)
          .toDate();
      return bTs.compareTo(aTs);
    });

    final recentOrders = todayOrders.take(10).toList();

    return Container(
      decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Theme.of(context).dividerColor)),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(24),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Live Transaction Flow',
                    style: TextStyle(
                        color: Theme.of(context).textTheme.bodyLarge?.color,
                        fontSize: 20,
                        fontWeight: FontWeight.bold)),
                Row(
                  children: [
                    Icon(Icons.circle, color: Colors.green, size: 8),
                    const SizedBox(width: 8),
                    Text('TODAY',
                        style: TextStyle(
                            color: Colors.green[700],
                            fontSize: 12,
                            fontWeight: FontWeight.w900)),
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
                  Icon(Icons.receipt_long_outlined,
                      color: Theme.of(context).dividerColor, size: 48),
                  const SizedBox(height: 8),
                  Text('No transactions recorded today',
                      style: TextStyle(
                          color: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.color
                              ?.withOpacity(0.5),
                          fontSize: 13,
                          fontWeight: FontWeight.w500)),
                ],
              ),
            )
          else
            Table(
              columnWidths: const {
                0: FlexColumnWidth(1.2),
                1: FlexColumnWidth(2),
                2: FlexColumnWidth(1.5),
                3: FlexColumnWidth(1.2),
                4: FlexColumnWidth(1.2),
                5: FlexColumnWidth(1)
              },
              children: [
                _buildTableRow([
                  'Order ID',
                  'Customer',
                  'Status',
                  'Channel',
                  'Time',
                  'Amount'
                ], primaryColor, isHeader: true),
                ...recentOrders.map((doc) {
                  final data = doc.data() as Map<String, dynamic>;
                  final timestamp = (data['timestamp'] as Timestamp).toDate();
                  return _buildTableRow([
                    data['orderId']?.toString().substring(0, 8) ?? 'Unknown',
                    data['customerName']?.toString() ?? 'Guest',
                    data['status']?.toString() ?? 'Pending',
                    data['Order_source']?.toString() ?? 'POS',
                    timeago(timestamp),
                    CurrencyFormatter.format(((data['totalAmount'] as num?)?.toDouble() ?? 0))
                  ], primaryColor);
                }),
              ],
            ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _buildPayrollExpensesReport(
      Color primaryColor, List<String> effectiveBranchIds) {
    return Container(
      decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Theme.of(context).dividerColor)),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(24),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Payroll & Expenses Report',
                        style: TextStyle(
                            color: Theme.of(context).textTheme.bodyLarge?.color,
                            fontSize: 20,
                            fontWeight: FontWeight.bold)),
                    SizedBox(height: 4),
                    Text('Estimated staff costs based on attendance',
                        style: TextStyle(
                            color: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.color
                                ?.withOpacity(0.6),
                            fontSize: 13)),
                  ],
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                      color: primaryColor.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12)),
                  child: Text(
                    '${DateFormat('MMM dd').format(_dateRange.start)} - ${DateFormat('MMM dd').format(_dateRange.end)}',
                    style: TextStyle(
                        color: primaryColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          StreamBuilder<QuerySnapshot>(
              stream: StaffService().getAttendanceByDateRange(
                  _dateRange.start, _dateRange.end,
                  branchIds:
                      effectiveBranchIds.isEmpty ? null : effectiveBranchIds),
              builder: (context, attendanceSnap) {
                if (attendanceSnap.connectionState == ConnectionState.waiting) {
                  return const Padding(
                      padding: EdgeInsets.all(48),
                      child: Center(child: CircularProgressIndicator()));
                }

                if (attendanceSnap.hasError) {
                  return const Padding(
                      padding: EdgeInsets.all(48),
                      child: Center(
                          child: Text('Error loading attendance data',
                              style: TextStyle(color: Colors.red))));
                }

                final attendanceDocs = attendanceSnap.data?.docs ?? [];

                // Calculate attendance days per staff member
                // Map<staffId, Set<String> of Dates>
                final Map<String, Set<String>> staffAttendanceDays = {};
                for (var doc in attendanceDocs) {
                  final data = doc.data() as Map<String, dynamic>;
                  final staffId = data['staffId'] as String?;
                  final date = data['date'] as String?;

                  if (staffId != null && date != null) {
                    staffAttendanceDays
                        .putIfAbsent(staffId, () => <String>{})
                        .add(date);
                  }
                }

                return StreamBuilder<QuerySnapshot>(
                    stream: StaffService()
                        .getStaffStream(branchIds: effectiveBranchIds),
                    builder: (context, staffSnap) {
                      if (staffSnap.connectionState ==
                          ConnectionState.waiting) {
                        return const Padding(
                            padding: EdgeInsets.all(48),
                            child: Center(child: CircularProgressIndicator()));
                      }

                      final staffDocs = staffSnap.data?.docs ?? [];

                      double totalEstimatedCost = 0;
                      final List<Map<String, dynamic>> payrollRows = [];

                      for (var staff in staffDocs) {
                        final data = staff.data() as Map<String, dynamic>;
                        final staffId = staff.id;
                        final name = data['name'] ?? 'Unknown';
                        final role = data['role'] ?? 'Staff';

                        // Salary handling (assuming salary is monthly)
                        final double salary = double.tryParse(
                                data['salary']?.toString() ?? '0') ??
                            0.0;
                        final double dailyRate = salary / 30; // 30 days assumed

                        final daysWorked =
                            staffAttendanceDays[staffId]?.length ?? 0;
                        final double estimatedCost = daysWorked * dailyRate;

                        totalEstimatedCost += estimatedCost;
                        payrollRows.add({
                          'name': name,
                          'role': role,
                          'salary': salary,
                          'days Worked': daysWorked,
                          'estimatedCost': estimatedCost,
                        });
                      }

                      // Sort by highest cost, then by name
                      payrollRows.sort((a, b) {
                        final costCompare =
                            b['estimatedCost'].compareTo(a['estimatedCost']);
                        if (costCompare != 0) return costCompare;
                        return (a['name'] as String)
                            .compareTo(b['name'] as String);
                      });

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 24, vertical: 16),
                            decoration: BoxDecoration(
                              color: Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? Colors.white.withOpacity(0.05)
                                  : Colors.grey[50],
                              border: Border(
                                  bottom: BorderSide(
                                      color: Theme.of(context).dividerColor)),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Text('TOTAL EST. COST',
                                          style: TextStyle(
                                              color:
                                                  Theme.of(context).hintColor,
                                              fontSize: 10,
                                              fontWeight: FontWeight.w900,
                                              letterSpacing: 1)),
                                      Text(
                                          CurrencyFormatter.format(totalEstimatedCost),
                                          style: TextStyle(
                                              color: Colors.red,
                                              fontSize: 24,
                                              fontWeight: FontWeight.bold)),
                                    ])
                              ],
                            ),
                          ),
                          if (payrollRows.isEmpty)
                            Padding(
                                padding: const EdgeInsets.all(48),
                                child: Center(
                                    child: Text(
                                        'No staff attendance or salary data found for this period.',
                                        style:
                                            TextStyle(color: appTextVariant))))
                          else
                            Table(
                              columnWidths: const {
                                0: FlexColumnWidth(2),
                                1: FlexColumnWidth(1.5),
                                2: FlexColumnWidth(1.5),
                                3: FlexColumnWidth(1.5),
                                4: FlexColumnWidth(1.5)
                              },
                              children: [
                                _buildTableRow([
                                  'Staff Name',
                                  'Role',
                                  'Monthly Base',
                                  'Days Present',
                                  'Est. Cost'
                                ], primaryColor, isHeader: true),
                                ...payrollRows.map((row) {
                                  return _buildTableRow([
                                    row['name'].toString(),
                                    row['role'].toString().capitalize(),
                                    CurrencyFormatter.format(((row['salary'] as num?)?.toDouble() ?? 0)),
                                    '${row['days Worked']} days',
                                    CurrencyFormatter.format(((row['estimatedCost'] as num?)?.toDouble() ?? 0))
                                  ], primaryColor, useBadges: false);
                                }),
                              ],
                            ),
                          const SizedBox(height: 16),
                        ],
                      );
                    });
              }),
        ],
      ),
    );
  }

  String timeago(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return DateFormat('MMM dd').format(dt);
  }

  TableRow _buildTableRow(List<String> cells, Color primaryColor,
      {bool isHeader = false, bool useBadges = true}) {
    final theme = Theme.of(context);
    return TableRow(
      decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: theme.dividerColor))),
      children: cells.asMap().entries.map((entry) {
        final i = entry.key;
        final cell = entry.value;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: (i == 2 && !isHeader && useBadges)
              ? _buildStatusBadge(cell, primaryColor)
              : Text(cell,
                  textAlign: i == 5 ? TextAlign.right : TextAlign.left,
                  style: TextStyle(
                      color: isHeader
                          ? theme.hintColor
                          : theme.textTheme.bodyLarge?.color,
                      fontSize: isHeader ? 10 : 13,
                      fontWeight: isHeader
                          ? FontWeight.w900
                          : (i == 5 ? FontWeight.bold : FontWeight.w600),
                      fontFamily: i == 0 ? 'monospace' : null),
                  overflow: TextOverflow.ellipsis),
        );
      }).toList(),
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
            borderRadius: BorderRadius.circular(20)),
        child: Text(status.toUpperCase(),
            style: TextStyle(
                color: color, fontSize: 9, fontWeight: FontWeight.w900)));
  }

  Widget _buildSmallIconBtn(IconData icon) {
    return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            color: appSurface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: appBorder)),
        child: Icon(icon, color: appTextVariant.withOpacity(0.8), size: 16));
  }

  // ══════════════════════════════════════════════════════════════════════════
  // ATTENDANCE ANALYTICS SECTION
  // ══════════════════════════════════════════════════════════════════════════

  Widget _buildAttendanceAnalytics(
      Color primaryColor, List<String> branchIds) {
    // Last 7 days
    final now = DateTime.now();
    final sevenDaysAgo = now.subtract(const Duration(days: 6));
    final startStr =
        '${sevenDaysAgo.year}-${sevenDaysAgo.month.toString().padLeft(2, '0')}-${sevenDaysAgo.day.toString().padLeft(2, '0')}';
    final endStr =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    Query query = FirebaseFirestore.instance
        .collection('attendance')
        .where('date', isGreaterThanOrEqualTo: startStr)
        .where('date', isLessThanOrEqualTo: endStr);

    return FutureBuilder<QuerySnapshot>(
      future: query.get(),
      builder: (context, snap) {
        // Section header always visible
        final header = _attendanceHeader(primaryColor);

        if (!snap.hasData) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header,
              const SizedBox(height: 24),
              const Center(child: CircularProgressIndicator()),
            ],
          );
        }

        final allDocs = snap.data!.docs;

        // Filter by branch client-side.
        // Records with empty branchIds are always included (created from
        // dashboard clock-in where branch context may be absent).
        final records = allDocs.where((d) {
          final data = d.data() as Map<String, dynamic>;
          if (branchIds.isEmpty) return true;
          final docBranches =
              List<String>.from((data['branchIds'] as List?) ?? []);
          if (docBranches.isEmpty) return true; // include unassigned records
          return branchIds.any((id) => docBranches.contains(id));
        }).map((d) => d.data() as Map<String, dynamic>).toList();

        if (records.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header,
              const SizedBox(height: 24),
              Container(
                padding: const EdgeInsets.all(40),
                decoration: BoxDecoration(
                    color: appSurface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: appBorder)),
                child: Center(
                  child: Column(children: [
                    Icon(Icons.fingerprint,
                        size: 56,
                        color: appTextVariant.withOpacity(0.15)),
                    const SizedBox(height: 12),
                    Text('No attendance records in the last 7 days.',
                        style: TextStyle(color: appTextVariant, fontSize: 14)),
                  ]),
                ),
              ),
            ],
          );
        }

        // ── Compute KPIs ────────────────────────────────────────────────────
        int totalRecords = records.length;
        int presentCount = records
            .where((r) =>
                ['present', 'early', 'regularized', 'overtime']
                    .contains(r['status']))
            .length;
        int lateCount = records
            .where((r) =>
                ['late', 'very_late', 'partial_shift'].contains(r['status']))
            .length;
        int absentCount =
            records.where((r) => r['status'] == 'absent').length;
        int earlyLeaveCount =
            records.where((r) => r['status'] == 'early_leave').length;

        double attendanceRate =
            totalRecords > 0 ? (presentCount / totalRecords) * 100 : 0;
        double lateRate =
            totalRecords > 0 ? (lateCount / totalRecords) * 100 : 0;

        double totalHours = records.fold(
            0.0,
            (sum, r) =>
                sum + ((r['totalHoursWorked'] as num?)?.toDouble() ?? 0.0));
        double avgHours =
            totalRecords > 0 ? totalHours / totalRecords : 0.0;

        // ── 7-day trend data ─────────────────────────────────────────────────
        final Map<String, Map<String, int>> dayData = {};
        for (int i = 6; i >= 0; i--) {
          final d = now.subtract(Duration(days: i));
          final label = '${d.month}/${d.day}';
          dayData[label] = {'present': 0, 'late': 0, 'absent': 0};
        }
        for (final r in records) {
          final dateStr = r['date'] as String? ?? '';
          if (dateStr.isEmpty) continue;
          final parts = dateStr.split('-');
          if (parts.length < 3) continue;
          final m = int.tryParse(parts[1]) ?? 0;
          final day = int.tryParse(parts[2]) ?? 0;
          final label = '$m/$day';
          if (!dayData.containsKey(label)) continue;
          final status = r['status'] as String? ?? '';
          if (['present', 'early', 'regularized', 'overtime']
              .contains(status)) {
            dayData[label]!['present'] =
                (dayData[label]!['present'] ?? 0) + 1;
          } else if (['late', 'very_late', 'partial_shift']
              .contains(status)) {
            dayData[label]!['late'] = (dayData[label]!['late'] ?? 0) + 1;
          } else if (status == 'absent') {
            dayData[label]!['absent'] =
                (dayData[label]!['absent'] ?? 0) + 1;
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
          final s = (r['status'] as String?) ?? 'unknown';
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
        };

        // ── Top late-comers leaderboard ───────────────────────────────────
        final Map<String, int> lateMinMap = {};
        final Map<String, String> nameMap = {};
        for (final r in records) {
          final status = r['status'] as String? ?? '';
          if (!['late', 'very_late', 'partial_shift'].contains(status))
            continue;
          final id = r['staffEmail'] as String? ?? '';
          if (id.isEmpty) continue;
          nameMap[id] = r['staffName'] as String? ?? id;
          lateMinMap[id] =
              (lateMinMap[id] ?? 0) + ((r['lateMinutes'] as num?)?.toInt() ?? 0);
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
            Row(
              children: [
                Expanded(
                    child: _attKpi(
                        'Attendance Rate',
                        '${attendanceRate.toStringAsFixed(1)}%',
                        Icons.how_to_reg,
                        attendanceRate >= 90
                            ? const Color(0xFF22C55E)
                            : attendanceRate >= 70
                                ? const Color(0xFFF59E0B)
                                : const Color(0xFFEF4444),
                        attendanceRate / 100)),
                const SizedBox(width: 16),
                Expanded(
                    child: _attKpi(
                        'Late Rate',
                        '${lateRate.toStringAsFixed(1)}%',
                        Icons.timer_off_rounded,
                        const Color(0xFFF59E0B),
                        lateRate / 100)),
                const SizedBox(width: 16),
                Expanded(
                    child: _attKpi(
                        'Absent (7d)',
                        '$absentCount',
                        Icons.person_off_rounded,
                        const Color(0xFFEF4444),
                        absentCount > 0
                            ? (absentCount / totalRecords).clamp(0.0, 1.0)
                            : 0.0)),
                const SizedBox(width: 16),
                Expanded(
                    child: _attKpi(
                        'Avg Hours/Shift',
                        '${avgHours.toStringAsFixed(1)}h',
                        Icons.access_time_rounded,
                        primaryColor,
                        (avgHours / 10).clamp(0.0, 1.0))),
              ],
            ),

            const SizedBox(height: 24),

            // Charts row
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 7-day trend chart
                Expanded(
                  flex: 3,
                  child: _buildAttTrendChart(
                      trendList, primaryColor),
                ),
                const SizedBox(width: 24),
                // Status breakdown donut
                Expanded(
                  flex: 2,
                  child: _buildStatusDonut(
                      statusMap, statusColors, statusLabels, primaryColor),
                ),
              ],
            ),

            const SizedBox(height: 24),

            // Top late-comers & early-leave summary
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _buildTopLateLeaderboard(
                      top5Late, nameMap, primaryColor),
                ),
                const SizedBox(width: 24),
                Expanded(
                  child: _buildAttendanceSummaryTable(
                      records, statusColors, statusLabels, primaryColor),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _attendanceHeader(Color primaryColor) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
              color: primaryColor.withOpacity(0.1),
              borderRadius: BorderRadius.circular(12)),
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
                  letterSpacing: -0.5),
            ),
            Text('Last 7 days · Shift-based tracking',
                style:
                    TextStyle(color: appTextVariant.withOpacity(0.6), fontSize: 13)),
          ],
        ),
      ],
    );
  }

  Widget _attKpi(String label, String value, IconData icon, Color color,
      double progress) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
          color: appSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: appBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                    color: color.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, color: color, size: 18)),
            Text(value,
                style: TextStyle(
                    color: color,
                    fontSize: 26,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -1)),
          ],
        ),
        const SizedBox(height: 12),
        Text(label.toUpperCase(),
            style: TextStyle(
                color: appTextVariant.withOpacity(0.6),
                fontSize: 9,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.2)),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: progress.clamp(0.0, 1.0),
            backgroundColor: appBorder.withOpacity(0.5),
            valueColor: AlwaysStoppedAnimation<Color>(color),
            minHeight: 3,
          ),
        ),
      ]),
    );
  }

  Widget _buildAttTrendChart(
      List<Map<String, dynamic>> trendList, Color primaryColor) {
    return Container(
      height: 320,
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
          color: appSurface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: appBorder)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('7-Day Attendance Trend',
              style: TextStyle(
                  color: appText,
                  fontSize: 16,
                  fontWeight: FontWeight.bold)),
          Text('Present · Late · Absent per day',
              style: TextStyle(
                  color: appTextVariant.withOpacity(0.6), fontSize: 12)),
          const SizedBox(height: 16),
          Expanded(
            child: SfCartesianChart(
              plotAreaBorderWidth: 0,
              backgroundColor: Colors.transparent,
              primaryXAxis: CategoryAxis(
                axisLine: const AxisLine(width: 0),
                majorGridLines: const MajorGridLines(width: 0),
                labelStyle: TextStyle(
                    color: chartLabelColor.withOpacity(0.7), fontSize: 10),
              ),
              primaryYAxis: NumericAxis(
                isVisible: true,
                axisLine: const AxisLine(width: 0),
                labelStyle: TextStyle(
                    color: chartLabelColor.withOpacity(0.6), fontSize: 10),
                majorGridLines: MajorGridLines(
                    width: 1,
                    color: chartGridColor.withOpacity(0.5),
                    dashArray: const [4, 4]),
                interval: 1,
              ),
              legend: Legend(
                isVisible: true,
                textStyle: TextStyle(color: appText, fontSize: 10),
              ),
              tooltipBehavior: TooltipBehavior(enable: true),
              series: <CartesianSeries<Map<String, dynamic>, String>>[
                StackedColumnSeries<Map<String, dynamic>, String>(
                  name: 'Present',
                  dataSource: trendList,
                  xValueMapper: (d, _) => d['label'] as String,
                  yValueMapper: (d, _) => d['present'] as double,
                  color: const Color(0xFF22C55E),
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(4)),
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
        ],
      ),
    );
  }

  Widget _buildStatusDonut(
      Map<String, int> statusMap,
      Map<String, Color> statusColors,
      Map<String, String> statusLabels,
      Color primaryColor) {
    final donutData = statusMap.entries
        .where((e) => e.value > 0)
        .map((e) => {
              'label': statusLabels[e.key] ?? e.key,
              'value': e.value.toDouble(),
              'color': statusColors[e.key] ?? Colors.grey,
            })
        .toList();

    return Container(
      height: 320,
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
          color: appSurface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: appBorder)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Status Breakdown',
              style: TextStyle(
                  color: appText,
                  fontSize: 16,
                  fontWeight: FontWeight.bold)),
          Text('7-day distribution',
              style: TextStyle(
                  color: appTextVariant.withOpacity(0.6), fontSize: 12)),
          const SizedBox(height: 12),
          Expanded(
            child: SfCircularChart(
              backgroundColor: Colors.transparent,
              legend: Legend(
                isVisible: true,
                textStyle: TextStyle(color: appText, fontSize: 10),
                overflowMode: LegendItemOverflowMode.wrap,
              ),
              tooltipBehavior: TooltipBehavior(enable: true),
              series: <CircularSeries>[
                DoughnutSeries<Map<String, dynamic>, String>(
                  dataSource: donutData,
                  xValueMapper: (d, _) => d['label'] as String,
                  yValueMapper: (d, _) => d['value'] as double,
                  pointColorMapper: (d, _) => d['color'] as Color,
                  innerRadius: '60%',
                  dataLabelSettings: DataLabelSettings(
                    isVisible: false,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopLateLeaderboard(
      List<MapEntry<String, int>> top5,
      Map<String, String> nameMap,
      Color primaryColor) {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
          color: appSurface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: appBorder)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.timer_off_rounded,
                color: Color(0xFFF59E0B), size: 18),
            const SizedBox(width: 8),
            Text('Top Late Arrivals (7d)',
                style: TextStyle(
                    color: appText,
                    fontSize: 16,
                    fontWeight: FontWeight.bold)),
          ]),
          const SizedBox(height: 4),
          Text('Ranked by total late minutes',
              style: TextStyle(
                  color: appTextVariant.withOpacity(0.6), fontSize: 12)),
          const SizedBox(height: 20),
          if (top5.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Column(children: [
                  const Icon(Icons.check_circle_rounded,
                      color: Color(0xFF22C55E), size: 36),
                  const SizedBox(height: 8),
                  Text('No late arrivals this week! 🎉',
                      style: TextStyle(
                          color: appTextVariant, fontSize: 13)),
                ]),
              ),
            )
          else
            ...top5.asMap().entries.map((entry) {
              final rank = entry.key + 1;
              final id = entry.value.key;
              final mins = entry.value.value;
              final name = nameMap[id] ?? id;
              final maxMins =
                  top5.isNotEmpty ? top5.first.value.toDouble() : 1;
              return Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Row(children: [
                  SizedBox(
                    width: 24,
                    child: Text('#$rank',
                        style: TextStyle(
                            color: rank == 1
                                ? const Color(0xFFEF4444)
                                : appTextVariant,
                            fontWeight: FontWeight.w900,
                            fontSize: 12)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(name,
                              style: TextStyle(
                                  color: appText,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13)),
                          const SizedBox(height: 4),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                              value: mins / maxMins,
                              backgroundColor:
                                  const Color(0xFFF59E0B).withOpacity(0.1),
                              valueColor:
                                  const AlwaysStoppedAnimation<Color>(
                                      Color(0xFFF59E0B)),
                              minHeight: 5,
                            ),
                          ),
                        ]),
                  ),
                  const SizedBox(width: 12),
                  Text('${mins}m',
                      style: const TextStyle(
                          color: Color(0xFFF59E0B),
                          fontWeight: FontWeight.w900,
                          fontSize: 13)),
                ]),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildAttendanceSummaryTable(
      List<Map<String, dynamic>> records,
      Map<String, Color> statusColors,
      Map<String, String> statusLabels,
      Color primaryColor) {
    // Per-staff summary: name → {present, late, absent, avgHours}
    final Map<String, Map<String, dynamic>> staffSummary = {};
    for (final r in records) {
      final id = r['staffEmail'] as String? ?? '';
      if (id.isEmpty) continue;
      staffSummary.putIfAbsent(id, () => {
            'name': r['staffName'] ?? id,
            'present': 0,
            'late': 0,
            'absent': 0,
            'hours': 0.0,
            'shifts': 0,
          });
      final status = r['status'] as String? ?? '';
      final s = staffSummary[id]!;
      s['shifts'] = (s['shifts'] as int) + 1;
      s['hours'] = (s['hours'] as double) +
          ((r['totalHoursWorked'] as num?)?.toDouble() ?? 0.0);
      if (['present', 'early', 'regularized', 'overtime'].contains(status)) {
        s['present'] = (s['present'] as int) + 1;
      } else if (['late', 'very_late', 'partial_shift'].contains(status)) {
        s['late'] = (s['late'] as int) + 1;
      } else if (status == 'absent') {
        s['absent'] = (s['absent'] as int) + 1;
      }
    }

    final staffList = staffSummary.values.toList()
      ..sort((a, b) =>
          (b['present'] as int).compareTo(a['present'] as int));

    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
          color: appSurface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: appBorder)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.people_rounded, color: primaryColor, size: 18),
            const SizedBox(width: 8),
            Text('Per-Staff Summary (7d)',
                style: TextStyle(
                    color: appText,
                    fontSize: 16,
                    fontWeight: FontWeight.bold)),
          ]),
          const SizedBox(height: 4),
          Text('Shifts · Present · Late · Absent · Avg Hours',
              style: TextStyle(
                  color: appTextVariant.withOpacity(0.6), fontSize: 12)),
          const SizedBox(height: 20),
          // Header
          Row(children: [
            Expanded(
                flex: 3,
                child: Text('EMPLOYEE',
                    style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1,
                        color: appTextVariant.withOpacity(0.5)))),
            Expanded(
                child: _th('SHIFTS')),
            Expanded(child: _th('PRES')),
            Expanded(child: _th('LATE')),
            Expanded(child: _th('ABS')),
            Expanded(child: _th('AVG H')),
          ]),
          Divider(color: appBorder, height: 16),
          ...staffList.take(8).map((s) {
            final shifts = s['shifts'] as int;
            final present = s['present'] as int;
            final late = s['late'] as int;
            final absent = s['absent'] as int;
            final hours = s['hours'] as double;
            final avgH = shifts > 0 ? hours / shifts : 0.0;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                Expanded(
                  flex: 3,
                  child: Text(s['name'] as String,
                      style: TextStyle(
                          color: appText,
                          fontWeight: FontWeight.w600,
                          fontSize: 12),
                      overflow: TextOverflow.ellipsis),
                ),
                Expanded(
                    child: Text('$shifts',
                        style: TextStyle(
                            color: appTextVariant, fontSize: 12))),
                Expanded(
                    child: Text('$present',
                        style: const TextStyle(
                            color: Color(0xFF22C55E),
                            fontWeight: FontWeight.w700,
                            fontSize: 12))),
                Expanded(
                    child: Text('$late',
                        style: TextStyle(
                            color: late > 0
                                ? const Color(0xFFF59E0B)
                                : appTextVariant,
                            fontWeight: FontWeight.w700,
                            fontSize: 12))),
                Expanded(
                    child: Text('$absent',
                        style: TextStyle(
                            color: absent > 0
                                ? const Color(0xFFEF4444)
                                : appTextVariant,
                            fontWeight: FontWeight.w700,
                            fontSize: 12))),
                Expanded(
                    child: Text('${avgH.toStringAsFixed(1)}h',
                        style: TextStyle(
                            color: appText, fontSize: 12))),
              ]),
            );
          }),
        ],
      ),
    );
  }

  Widget _th(String text) => Text(text,
      style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w900,
          letterSpacing: 1,
          color: appTextVariant.withOpacity(0.5)));
}
