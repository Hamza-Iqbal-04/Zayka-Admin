import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:syncfusion_flutter_charts/charts.dart';
import 'package:file_saver/file_saver.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart'; // UserScopeService
import '../../constants.dart';
import '../../services/staff/staff_service.dart';
import '../../utils/currency_formatter.dart';
import '../../Widgets/TimeUtils.dart';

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

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final effectiveBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final primaryColor = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;

    // ✅ Premium Design Tokens (Google Dark Mode Palette)
    final Color scaffoldBg = Colors.transparent; // Let parent handle background
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.4)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    final Color chartLabelColor =
        isDark ? const Color(0xFF9AA0A6) : Colors.grey[600]!;
    final Color chartGridColor = glassBorder;
    final Color appText = isDark ? const Color(0xFFE8EAED) : Colors.black87;
    final Color appTextVariant = isDark ? const Color(0xFF9AA0A6) : Colors.grey;

    return Scaffold(
      backgroundColor: scaffoldBg,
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
                    if (!completedStatuses.contains(normalizedDocStatus)) {
                      return false;
                    }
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

          return Scaffold(
            backgroundColor: scaffoldBg,
            body: Column(
              children: [
                _buildMasterFilterCard(primaryColor, userScope, branchFilter,
                    isDark, cardBg, innerBoxBg, glassBorder, premiumShadow),
                // ── Scrollable body ────────────────────────────────
                Expanded(
                  child: allOrders.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.analytics_outlined,
                                  size: 80,
                                  color: appTextVariant.withOpacity(0.2)),
                              const SizedBox(height: 24),
                              Text(
                                'No Data Available',
                                style: textTheme.headlineSmall?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: appTextVariant),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Try adjusting your date range or filters.',
                                style: textTheme.bodyMedium?.copyWith(
                                    color: appTextVariant.withOpacity(0.7)),
                              ),
                            ],
                          ),
                        )
                      : SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 32, vertical: 32),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 12),
                              _buildKPIGrid(
                                  allOrders,
                                  primaryColor,
                                  isDark,
                                  cardBg,
                                  glassBorder,
                                  premiumShadow,
                                  appTextVariant,
                                  appText),
                              const SizedBox(height: 32),
                              _buildBentoMain(
                                  allOrders,
                                  primaryColor,
                                  isDark,
                                  cardBg,
                                  glassBorder,
                                  premiumShadow,
                                  appText,
                                  appTextVariant,
                                  chartLabelColor,
                                  chartGridColor),
                              const SizedBox(height: 32),
                              _buildLeaderboardsRow(
                                  allOrders,
                                  primaryColor,
                                  isDark,
                                  cardBg,
                                  innerBoxBg,
                                  glassBorder,
                                  premiumShadow,
                                  appText,
                                  appTextVariant),
                              const SizedBox(height: 32),
                              _buildLiveTransactionTable(
                                  allOrders,
                                  primaryColor,
                                  isDark,
                                  cardBg,
                                  innerBoxBg,
                                  glassBorder,
                                  premiumShadow,
                                  appText,
                                  appTextVariant),
                              const SizedBox(height: 32),
                              _buildPayrollExpensesReport(
                                  primaryColor,
                                  effectiveBranchIds,
                                  isDark,
                                  cardBg,
                                  innerBoxBg,
                                  glassBorder,
                                  premiumShadow,
                                  appText,
                                  appTextVariant),
                              const SizedBox(height: 32),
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
                                  chartGridColor),
                              const SizedBox(height: 48),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildMasterFilterCard(
      Color primaryColor,
      UserScopeService userScope,
      BranchFilterService branchFilter,
      bool isDark,
      Color cardBg,
      Color innerBoxBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow) {
    return Container(
      padding: const EdgeInsets.all(16),
      margin: const EdgeInsets.fromLTRB(32, 24, 32, 0),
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
                  if (userScope.branchIds.length > 1 ||
                      userScope.isSuperAdmin) ...[
                    _buildDropdown(
                      label: 'Branch',
                      value: branchFilter.selectedBranchId ?? 'All',
                      items: [
                        const DropdownMenuItem(
                            value: 'All', child: Text('All Branches')),
                        ...branchFilter.branchNames.entries.map((e) =>
                            DropdownMenuItem(
                                value: e.key, child: Text(e.value))),
                      ],
                      onChanged: (val) {
                        branchFilter.selectBranch(val == 'All' ? null : val);
                      },
                      innerBoxBg: innerBoxBg,
                      glassBorder: glassBorder,
                    ),
                    const SizedBox(width: 12),
                  ],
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
                      'Cancelled'
                    ]
                        .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                        .toList(),
                    onChanged: (val) => setState(() => _statusFilter = val!),
                    innerBoxBg: innerBoxBg,
                    glassBorder: glassBorder,
                  ),
                  const SizedBox(width: 16),
                  Container(width: 1, height: 32, color: glassBorder),
                  const SizedBox(width: 16),
                  _buildPresetButton('Last 24h', _isLast24h(), primaryColor,
                      innerBoxBg, glassBorder),
                  const SizedBox(width: 8),
                  _buildPresetButton('Last 7 Days', _isLast7Days(),
                      primaryColor, innerBoxBg, glassBorder),
                  const SizedBox(width: 8),
                  _buildPresetButton('Last 30 Days', _isLast30Days(),
                      primaryColor, innerBoxBg, glassBorder),
                  const SizedBox(width: 8),
                  _buildCustomRangeButton(
                      primaryColor, innerBoxBg, glassBorder),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDropdown(
      {required String label,
      required String value,
      required List<DropdownMenuItem<String>> items,
      required void Function(String?) onChanged,
      required Color innerBoxBg,
      required Color glassBorder}) {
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
          Text('$label: ',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).hintColor)),
          DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: value,
              items: items,
              onChanged: onChanged,
              dropdownColor: Theme.of(context).cardColor,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).textTheme.bodyLarge?.color),
              icon: Icon(Icons.expand_more,
                  size: 16, color: Theme.of(context).hintColor),
            ),
          ),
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

  Widget _buildPresetButton(String label, bool isSelected, Color primaryColor,
      Color innerBoxBg, Color glassBorder) {
    return InkWell(
      onTap: () {
        setState(() {
          if (label == 'Last 24h') {
            _dateRange = DateTimeRange(
                start: DateTime.now().subtract(const Duration(hours: 24)),
                end: DateTime.now());
          }
          if (label == 'Last 7 Days') {
            _dateRange = DateTimeRange(
                start: DateTime.now().subtract(const Duration(days: 7)),
                end: DateTime.now());
          }
          if (label == 'Last 30 Days') {
            _dateRange = DateTimeRange(
                start: DateTime.now().subtract(const Duration(days: 30)),
                end: DateTime.now());
          }
        });
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected ? primaryColor.withOpacity(0.1) : innerBoxBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: isSelected ? primaryColor.withOpacity(0.5) : glassBorder),
        ),
        child: Text(
          label,
          style: TextStyle(
              color: isSelected ? primaryColor : Theme.of(context).hintColor,
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.w900 : FontWeight.w600),
        ),
      ),
    );
  }

  Widget _buildCustomRangeButton(
      Color primaryColor, Color innerBoxBg, Color glassBorder) {
    return InkWell(
      onTap: () async {
        final picked = await showDateRangePicker(
            context: context,
            firstDate: DateTime(2020),
            lastDate: DateTime.now(),
            initialDateRange: _dateRange);
        if (picked != null) setState(() => _dateRange = picked);
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: innerBoxBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: glassBorder),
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

  Widget _buildKPIGrid(
      List<QueryDocumentSnapshot> orders,
      Color primaryColor,
      bool isDark,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appTextVariant,
      Color appText) {
    double totalRevenue = 0;
    int totalOrders = orders.length;
    int cancelledOrders = 0;

    for (var doc in orders) {
      final data = doc.data() as Map<String, dynamic>;
      final status = (data['status']?.toString() ?? '').toLowerCase();

      // Accuracy: Only successful/in-progress orders contribute to revenue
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
                Colors.orange,
                Icons.payments,
                0.8,
                isDark,
                cardBg,
                glassBorder,
                premiumShadow,
                appTextVariant,
                appText)),
        const SizedBox(width: 24),
        Expanded(
            child: _buildKPICard(
                'Avg Order Value',
                CurrencyFormatter.format(avgOrder),
                '+3.1%',
                primaryColor,
                Icons.shopping_basket,
                0.65,
                isDark,
                cardBg,
                glassBorder,
                premiumShadow,
                appTextVariant,
                appText)),
        const SizedBox(width: 24),
        Expanded(
            child: _buildKPICard(
                'Problem Rate',
                '${problemRate.toStringAsFixed(1)}%',
                '-2.4%',
                Colors.red,
                Icons.report_problem,
                0.15,
                isDark,
                cardBg,
                glassBorder,
                premiumShadow,
                appTextVariant,
                appText)),
        const SizedBox(width: 24),
        Expanded(
            child: _buildKPICard(
                'Repeat Customers',
                '${repeatRate.toStringAsFixed(1)}%',
                '+12.5%',
                Colors.blue,
                Icons.person_add,
                0.4,
                isDark,
                cardBg,
                glassBorder,
                premiumShadow,
                appTextVariant,
                appText)),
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
      Color appText) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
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
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                      color: color.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(12)),
                  child: Icon(icon, color: color, size: 20)),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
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
                        size: 12),
                    const SizedBox(width: 6),
                    Text(trend,
                        style: TextStyle(
                            color: color,
                            fontSize: 11,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.5)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label.toUpperCase(),
                  style: TextStyle(
                      color: appTextVariant.withOpacity(0.7),
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2)),
              const SizedBox(height: 6),
              Text(value,
                  style: TextStyle(
                      color: appText,
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -1)),
            ],
          ),
          const SizedBox(height: 20),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress,
              backgroundColor: glassBorder.withOpacity(0.5),
              valueColor: AlwaysStoppedAnimation<Color>(color),
              minHeight: 4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBentoMain(
      List<QueryDocumentSnapshot> orders,
      Color primaryColor,
      bool isDark,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appText,
      Color appTextVariant,
      Color chartLabelColor,
      Color chartGridColor) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
              flex: 2,
              child: _buildSalesTrendSection(
                  orders,
                  primaryColor,
                  isDark,
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  appText,
                  appTextVariant,
                  chartLabelColor,
                  chartGridColor)),
          const SizedBox(width: 24),
          Expanded(
              flex: 1,
              child: _buildChannelDistributionSection(
                  orders,
                  primaryColor,
                  isDark,
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  appText,
                  appTextVariant,
                  chartLabelColor)),
        ],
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
      Color chartGridColor) {
    final diff = _dateRange.end.difference(_dateRange.start);
    final isHourly = diff.inHours <= 48;

    final Map<String, double> salesData = {};

    if (isHourly) {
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
      height: 500, // Kept fixed to ensure chart renders correctly
      padding: const EdgeInsets.all(32),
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
                    child: _buildSmallIconBtn(Icons.download_rounded, isDark,
                        cardBg, glassBorder, appTextVariant),
                  ),
                ),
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
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(8)),
                  color: primaryColor,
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
      List<QueryDocumentSnapshot> orders,
      Color primaryColor,
      bool isDark,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appText,
      Color appTextVariant,
      Color chartLabelColor) {
    int delivery = 0, takeaway = 0, dinein = 0, qrtable = 0, whatsapp = 0;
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
      } else if (source == 'whatsapp') {
        whatsapp++;
      }
    }
    int total = orders.length;

    final channelData = [
      {
        'label': 'Dine In',
        'value': total > 0 ? (dinein / total * 100).toDouble() : 0.0,
        'color': primaryColor,
        'raw': dinein
      },
      {
        'label': 'Take Away',
        'value': total > 0 ? (takeaway / total * 100).toDouble() : 0.0,
        'color': Colors.orange,
        'raw': takeaway
      },
      {
        'label': 'Delivery',
        'value': total > 0 ? (delivery / total * 100).toDouble() : 0.0,
        'color': Colors.blue,
        'raw': delivery
      },
      {
        'label': 'QR Table',
        'value': total > 0 ? (qrtable / total * 100).toDouble() : 0.0,
        'color': Colors.cyan,
        'raw': qrtable
      },
      {
        'label': 'WhatsApp',
        'value': total > 0 ? (whatsapp / total * 100).toDouble() : 0.0,
        'color': const Color(0xFF25D366),
        'raw': whatsapp
      },
    ];

    return Container(
      height: 500, // Kept fixed to match adjacent chart
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Channel Dist.',
              style: TextStyle(
                  color: appText, fontSize: 20, fontWeight: FontWeight.bold)),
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
          const Spacer(), // Replaces fixed height for fluid spacing
          _buildChannelLegend(
              'Dine In',
              '${(channelData[0]['value'] as num).toStringAsFixed(0)}%',
              primaryColor,
              appText),
          _buildChannelLegend(
              'Take Away',
              '${(channelData[1]['value'] as num).toStringAsFixed(0)}%',
              Colors.orange,
              appText),
          _buildChannelLegend(
              'Delivery',
              '${(channelData[2]['value'] as num).toStringAsFixed(0)}%',
              Colors.blue,
              appText),
          _buildChannelLegend(
              'QR Table',
              '${(channelData[3]['value'] as num).toStringAsFixed(0)}%',
              Colors.cyan,
              appText),
        ],
      ),
    );
  }

  Widget _buildChannelLegend(
      String label, String pct, Color color, Color appText) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(children: [
            Container(
                width: 8,
                height: 8,
                decoration:
                    BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 12),
            Text(label,
                style: TextStyle(
                    color: appText, fontSize: 14, fontWeight: FontWeight.w600))
          ]),
          Text(pct,
              style: TextStyle(
                  color: appText, fontSize: 14, fontWeight: FontWeight.bold)),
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
      Color appTextVariant) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
              child: _buildRiderLeaderboard(
                  orders,
                  primaryColor,
                  isDark,
                  cardBg,
                  innerBoxBg,
                  glassBorder,
                  premiumShadow,
                  appText,
                  appTextVariant)),
          const SizedBox(width: 24),
          Expanded(
              child: _buildProductLeaderboard(
                  orders,
                  primaryColor,
                  isDark,
                  cardBg,
                  innerBoxBg,
                  glassBorder,
                  premiumShadow,
                  appText,
                  appTextVariant)),
          const SizedBox(width: 24),
          Expanded(
              child: _buildCustomerLeaderboard(
                  orders,
                  primaryColor,
                  isDark,
                  cardBg,
                  innerBoxBg,
                  glassBorder,
                  premiumShadow,
                  appText,
                  appTextVariant)),
        ],
      ),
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
      Color appTextVariant) {
    if (orders.isEmpty) {
      return _buildLeaderboardBox('Top Riders', Icons.delivery_dining,
          primaryColor, cardBg, glassBorder, premiumShadow, appText, [
        Center(
            child: Text('No data',
                style: TextStyle(
                    color: Theme.of(context).hintColor, fontSize: 12)))
      ]);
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
    final topRiders = sortedRiders.take(2).toList();

    return _buildLeaderboardBox('Top Riders', Icons.delivery_dining,
        primaryColor, cardBg, glassBorder, premiumShadow, appText, [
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
              primaryColor,
              appText,
              appTextVariant,
              innerBoxBg,
              glassBorder);
        }),
    ]);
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
      Color appTextVariant) {
    if (orders.isEmpty) {
      return _buildLeaderboardBox('Best Sellers', Icons.restaurant_menu,
          primaryColor, cardBg, glassBorder, premiumShadow, appText, [
        Center(
            child: Text('No data',
                style: TextStyle(color: Colors.grey, fontSize: 12)))
      ]);
    }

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

    return _buildLeaderboardBox('Best Sellers', Icons.restaurant_menu,
        primaryColor, cardBg, glassBorder, premiumShadow, appText, [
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
            appText,
            appTextVariant,
            innerBoxBg,
            glassBorder,
            isProduct: true)),
    ]);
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
      Color appTextVariant) {
    if (orders.isEmpty) {
      return _buildLeaderboardBox('Loyal Patrons', Icons.groups, primaryColor,
          cardBg, glassBorder, premiumShadow, appText, [
        Center(
            child: Text('No data',
                style: TextStyle(
                    color: Theme.of(context).hintColor, fontSize: 12)))
      ]);
    }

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

    return _buildLeaderboardBox('Loyal Patrons', Icons.groups, primaryColor,
        cardBg, glassBorder, premiumShadow, appText, [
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
            appText,
            appTextVariant,
            innerBoxBg,
            glassBorder,
            isAvatar: true)),
    ]);
  }

  Widget _buildLeaderboardBox(
      String title,
      IconData icon,
      Color primaryColor,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appText,
      List<Widget> items) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(title,
              style: TextStyle(
                  color: appText, fontSize: 18, fontWeight: FontWeight.bold)),
          Icon(Icons.info_outline, color: Theme.of(context).hintColor, size: 20)
        ]),
        const SizedBox(height: 24),
        ...items,
      ]),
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
      Color glassBorder,
      {bool isProduct = false,
      bool isAvatar = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: innerBoxBg, // ✅ Clean inner box for everything
            border: Border.all(
                color: isProduct && stat == '#1 Choice'
                    ? primaryColor.withOpacity(0.3)
                    : glassBorder),
            borderRadius: BorderRadius.circular(12)),
        child: Row(
          children: [
            if (isAvatar)
              Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                      color: primaryColor.withOpacity(0.1),
                      shape: BoxShape.circle),
                  alignment: Alignment.center,
                  child: Text(rank,
                      style: TextStyle(
                          color: primaryColor,
                          fontSize: 12,
                          fontWeight: FontWeight.bold)))
            else
              Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                      color: primaryColor.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(isProduct ? 8 : 20)),
                  child: Icon(Icons.person, color: primaryColor, size: 20)),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(name,
                      style: TextStyle(
                          color: appText,
                          fontSize: 14,
                          fontWeight: FontWeight.bold),
                      overflow: TextOverflow.ellipsis),
                  Text(sub,
                      style: TextStyle(
                          color: appTextVariant,
                          fontSize: 11,
                          fontWeight: FontWeight.w600))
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
      List<QueryDocumentSnapshot> orders,
      Color primaryColor,
      bool isDark,
      Color cardBg,
      Color innerBoxBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appText,
      Color appTextVariant) {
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
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(32),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Live Transaction Flow',
                    style: TextStyle(
                        color: appText,
                        fontSize: 20,
                        fontWeight: FontWeight.bold)),
                Row(
                  children: [
                    Icon(Icons.circle, color: Colors.green, size: 8),
                    const SizedBox(width: 8),
                    Text('TODAY',
                        style: TextStyle(
                            color: Colors.green,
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
                          color: appTextVariant.withOpacity(0.5),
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
                ], primaryColor, isDark, innerBoxBg, glassBorder, appText,
                    appTextVariant, isHeader: true),
                ...recentOrders.map((doc) {
                  final data = doc.data() as Map<String, dynamic>;
                  final timestamp = (data['timestamp'] as Timestamp).toDate();
                  return _buildTableRow([
                    data['orderId']?.toString().substring(0, 8) ?? 'Unknown',
                    data['customerName']?.toString() ?? 'Guest',
                    data['status']?.toString() ?? 'Pending',
                    data['Order_source']?.toString() ?? 'POS',
                    timeago(timestamp),
                    CurrencyFormatter.format(
                        ((data['totalAmount'] as num?)?.toDouble() ?? 0))
                  ], primaryColor, isDark, innerBoxBg, glassBorder, appText,
                      appTextVariant);
                }),
              ],
            ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _buildPayrollExpensesReport(
      Color primaryColor,
      List<String> effectiveBranchIds,
      bool isDark,
      Color cardBg,
      Color innerBoxBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appText,
      Color appTextVariant) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(32),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Payroll & Expenses Report',
                        style: TextStyle(
                            color: appText,
                            fontSize: 20,
                            fontWeight: FontWeight.bold)),
                    SizedBox(height: 4),
                    Text('Estimated staff costs based on attendance',
                        style: TextStyle(
                            color: appTextVariant.withOpacity(0.6),
                            fontSize: 13)),
                  ],
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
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
                  _dateRange.start, _dateRange.end),
              builder: (context, attendanceSnap) {
                if (attendanceSnap.connectionState == ConnectionState.waiting) {
                  return const Padding(
                      padding: EdgeInsets.all(48),
                      child: Center(child: CircularProgressIndicator()));
                }

                if (attendanceSnap.hasError) {
                  return Padding(
                      padding: const EdgeInsets.all(48),
                      child: Center(
                          child: Text('Error loading attendance data: ${attendanceSnap.error}',
                              style: const TextStyle(color: Colors.red))));
                }

                final allAttendanceDocs = attendanceSnap.data?.docs ?? [];
                
                // Client-side filtering to avoid Firestore composite index requirement
                final attendanceDocs = effectiveBranchIds.isEmpty 
                    ? allAttendanceDocs 
                    : allAttendanceDocs.where((doc) {
                        final data = doc.data() as Map<String, dynamic>;
                        final bIds = List<String>.from(data['branchIds'] ?? []);
                        return bIds.any((id) => effectiveBranchIds.contains(id));
                      }).toList();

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
                        .getStaffStream(branchIds: []), // Pass empty to fetch all, filter locally
                    builder: (context, staffSnap) {
                      if (staffSnap.connectionState ==
                          ConnectionState.waiting) {
                        return const Padding(
                            padding: EdgeInsets.all(48),
                            child: Center(child: CircularProgressIndicator()));
                      }
                      
                      if (staffSnap.hasError) {
                        return Padding(
                            padding: const EdgeInsets.all(48),
                            child: Center(
                                child: Text('Error loading staff data: ${staffSnap.error}',
                                    style: const TextStyle(color: Colors.red))));
                      }

                      final allStaffDocs = staffSnap.data?.docs ?? [];
                      final staffDocs = effectiveBranchIds.isEmpty 
                          ? allStaffDocs 
                          : allStaffDocs.where((doc) {
                              final data = doc.data() as Map<String, dynamic>;
                              final bIds = List<String>.from(data['branchIds'] ?? []);
                              return bIds.any((id) => effectiveBranchIds.contains(id));
                            }).toList();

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
                                horizontal: 32, vertical: 16),
                            decoration: BoxDecoration(
                              color: innerBoxBg,
                              border: Border(
                                  bottom: BorderSide(color: glassBorder),
                                  top: BorderSide(color: glassBorder)),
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
                                          CurrencyFormatter.format(
                                              totalEstimatedCost),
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
                                ], primaryColor, isDark, innerBoxBg,
                                    glassBorder, appText, appTextVariant,
                                    isHeader: true),
                                ...payrollRows.map((row) {
                                  return _buildTableRow([
                                    row['name'].toString(),
                                    row['role'].toString().capitalize(),
                                    CurrencyFormatter.format(
                                        ((row['salary'] as num?)?.toDouble() ??
                                            0)),
                                    '${row['days Worked']} days',
                                    CurrencyFormatter.format(
                                        ((row['estimatedCost'] as num?)
                                                ?.toDouble() ??
                                            0))
                                  ], primaryColor, isDark, innerBoxBg,
                                      glassBorder, appText, appTextVariant,
                                      useBadges: false);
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

  TableRow _buildTableRow(List<String> cells, Color primaryColor, bool isDark,
      Color innerBoxBg, Color glassBorder, Color appText, Color appTextVariant,
      {bool isHeader = false, bool useBadges = true}) {
    return TableRow(
      decoration: BoxDecoration(
          color: isHeader ? innerBoxBg : Colors.transparent,
          border: Border(bottom: BorderSide(color: glassBorder))),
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
                      color: isHeader ? appTextVariant : appText,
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

  Widget _buildSmallIconBtn(IconData icon, bool isDark, Color cardBg,
      Color glassBorder, Color appTextVariant) {
    return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: glassBorder)),
        child: Icon(icon, color: appTextVariant.withOpacity(0.8), size: 16));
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
      Color chartGridColor) {
    // Last 7 days using Qatar Time to prevent timezone offset mismatches
    final now = TimeUtils.nowQatar();
    final sevenDaysAgo = now.subtract(const Duration(days: 6));
    final startStr = '${sevenDaysAgo.year}-${sevenDaysAgo.month.toString().padLeft(2, '0')}-${sevenDaysAgo.day.toString().padLeft(2, '0')}';
    final endStr = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    Query query = FirebaseFirestore.instance
        .collection('attendance')
        .where('date', isGreaterThanOrEqualTo: startStr)
        .where('date', isLessThanOrEqualTo: endStr);

    return FutureBuilder<QuerySnapshot>(
      future: query.get(),
      builder: (context, snap) {
        // Section header always visible
        final header = _attendanceHeader(primaryColor, appText, appTextVariant);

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
        final records = allDocs
            .where((d) {
              final data = d.data() as Map<String, dynamic>;
              if (branchIds.isEmpty) return true;
              final docBranches =
                  List<String>.from((data['branchIds'] as List?) ?? []);
              if (docBranches.isEmpty)
                return true; // include unassigned records
              return branchIds.any((id) => docBranches.contains(id));
            })
            .map((d) => d.data() as Map<String, dynamic>)
            .toList();

        if (records.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header,
              const SizedBox(height: 24),
              Container(
                padding: const EdgeInsets.all(40),
                decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: glassBorder),
                    boxShadow: premiumShadow),
                child: Center(
                  child: Column(children: [
                    Icon(Icons.fingerprint,
                        size: 56, color: appTextVariant.withOpacity(0.15)),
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
            .where((r) => ['present', 'early', 'regularized', 'overtime', 'unscheduled_present']
                .contains(r['status']))
            .length;
        int lateCount = records
            .where((r) =>
                ['late', 'very_late', 'partial_shift'].contains(r['status']))
            .length;
        int absentCount = records.where((r) => r['status'] == 'absent').length;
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
        double avgHours = totalRecords > 0 ? totalHours / totalRecords : 0.0;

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
          if (['present', 'early', 'regularized', 'overtime', 'unscheduled_present']
              .contains(status)) {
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
          if (!['late', 'very_late', 'partial_shift'].contains(status)) {
            continue;
          }
          final id = r['staffEmail'] as String? ?? '';
          if (id.isEmpty) continue;
          nameMap[id] = r['staffName'] as String? ?? id;
          lateMinMap[id] = (lateMinMap[id] ?? 0) +
              ((r['lateMinutes'] as num?)?.toInt() ?? 0);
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
                        attendanceRate / 100,
                        cardBg,
                        glassBorder,
                        premiumShadow,
                        appTextVariant)),
                const SizedBox(width: 16),
                Expanded(
                    child: _attKpi(
                        'Late Rate',
                        '${lateRate.toStringAsFixed(1)}%',
                        Icons.timer_off_rounded,
                        const Color(0xFFF59E0B),
                        lateRate / 100,
                        cardBg,
                        glassBorder,
                        premiumShadow,
                        appTextVariant)),
                const SizedBox(width: 16),
                Expanded(
                    child: _attKpi(
                        'Absent (7d)',
                        '$absentCount',
                        Icons.person_off_rounded,
                        const Color(0xFFEF4444),
                        absentCount > 0
                            ? (absentCount / totalRecords).clamp(0.0, 1.0)
                            : 0.0,
                        cardBg,
                        glassBorder,
                        premiumShadow,
                        appTextVariant)),
                const SizedBox(width: 16),
                Expanded(
                    child: _attKpi(
                        'Avg Hours/Shift',
                        '${avgHours.toStringAsFixed(1)}h',
                        Icons.access_time_rounded,
                        primaryColor,
                        (avgHours / 10).clamp(0.0, 1.0),
                        cardBg,
                        glassBorder,
                        premiumShadow,
                        appTextVariant)),
              ],
            ),

            const SizedBox(height: 24),

            // Charts row
            SizedBox(
              height: 380, // Fixed height allows Expanded charts to render
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 7-day trend chart
                  Expanded(
                    flex: 3,
                    child: _buildAttTrendChart(
                        trendList,
                        primaryColor,
                        cardBg,
                        glassBorder,
                        premiumShadow,
                        appText,
                        appTextVariant,
                        chartLabelColor,
                        chartGridColor),
                  ),
                  const SizedBox(width: 24),
                  // Status breakdown donut
                  Expanded(
                    flex: 2,
                    child: _buildStatusDonut(
                        statusMap,
                        statusColors,
                        statusLabels,
                        primaryColor,
                        cardBg,
                        glassBorder,
                        premiumShadow,
                        appText,
                        appTextVariant),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // Top late-comers & early-leave summary
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _buildTopLateLeaderboard(
                        top5Late,
                        nameMap,
                        primaryColor,
                        cardBg,
                        glassBorder,
                        premiumShadow,
                        appText,
                        appTextVariant),
                  ),
                  const SizedBox(width: 24),
                  Expanded(
                    child: _buildAttendanceSummaryTable(
                        records,
                        statusColors,
                        statusLabels,
                        primaryColor,
                        cardBg,
                        innerBoxBg,
                        glassBorder,
                        premiumShadow,
                        appText,
                        appTextVariant),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _attendanceHeader(
      Color primaryColor, Color appText, Color appTextVariant) {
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
                style: TextStyle(
                    color: appTextVariant.withOpacity(0.6), fontSize: 13)),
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
      Color appTextVariant) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                    color: color.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, color: color, size: 20)),
            Text(value,
                style: TextStyle(
                    color: color,
                    fontSize: 28,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -1)),
          ],
        ),
        const SizedBox(height: 16),
        Text(label.toUpperCase(),
            style: TextStyle(
                color: appTextVariant.withOpacity(0.7),
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.2)),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: progress.clamp(0.0, 1.0),
            backgroundColor: glassBorder.withOpacity(0.5),
            valueColor: AlwaysStoppedAnimation<Color>(color),
            minHeight: 4,
          ),
        ),
      ]),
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
      Color chartGridColor) {
    return Container(
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('7-Day Attendance Trend',
              style: TextStyle(
                  color: appText, fontSize: 20, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text('Present · Late · Absent per day',
              style: TextStyle(
                  color: appTextVariant.withOpacity(0.6), fontSize: 13)),
          const SizedBox(height: 24),
          Expanded(
            child: SfCartesianChart(
              plotAreaBorderWidth: 0,
              backgroundColor: Colors.transparent,
              primaryXAxis: CategoryAxis(
                axisLine: const AxisLine(width: 0),
                majorGridLines: const MajorGridLines(width: 0),
                labelStyle: TextStyle(
                    color: chartLabelColor.withOpacity(0.7), fontSize: 11),
              ),
              primaryYAxis: NumericAxis(
                isVisible: true,
                axisLine: const AxisLine(width: 0),
                labelStyle: TextStyle(
                    color: chartLabelColor.withOpacity(0.6), fontSize: 11),
                majorGridLines: MajorGridLines(
                    width: 1,
                    color: chartGridColor.withOpacity(0.5),
                    dashArray: const [4, 4]),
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
      Color primaryColor,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appText,
      Color appTextVariant) {
    final donutData = statusMap.entries
        .where((e) => e.value > 0)
        .map((e) => {
              'label': statusLabels[e.key] ?? e.key,
              'value': e.value.toDouble(),
              'color': statusColors[e.key] ?? Colors.grey,
            })
        .toList();

    return Container(
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Status Breakdown',
              style: TextStyle(
                  color: appText, fontSize: 20, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text('7-day distribution',
              style: TextStyle(
                  color: appTextVariant.withOpacity(0.6), fontSize: 13)),
          const SizedBox(height: 16),
          Expanded(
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
      Color primaryColor,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appText,
      Color appTextVariant) {
    return Container(
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.timer_off_rounded,
                color: Color(0xFFF59E0B), size: 22),
            const SizedBox(width: 12),
            Text('Top Late Arrivals (7d)',
                style: TextStyle(
                    color: appText, fontSize: 20, fontWeight: FontWeight.bold)),
          ]),
          const SizedBox(height: 4),
          Text('Ranked by total late minutes',
              style: TextStyle(
                  color: appTextVariant.withOpacity(0.6), fontSize: 13)),
          const SizedBox(height: 24),
          if (top5.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Column(children: [
                  const Icon(Icons.check_circle_rounded,
                      color: Color(0xFF22C55E), size: 48),
                  const SizedBox(height: 12),
                  Text('No late arrivals this week! 🎉',
                      style: TextStyle(color: appTextVariant, fontSize: 14)),
                ]),
              ),
            )
          else
            ...top5.asMap().entries.map((entry) {
              final rank = entry.key + 1;
              final id = entry.value.key;
              final mins = entry.value.value;
              final name = nameMap[id] ?? id;
              final maxMins = top5.isNotEmpty ? top5.first.value.toDouble() : 1;
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Row(children: [
                  SizedBox(
                    width: 28,
                    child: Text('#$rank',
                        style: TextStyle(
                            color: rank == 1
                                ? const Color(0xFFEF4444)
                                : appTextVariant,
                            fontWeight: FontWeight.w900,
                            fontSize: 14)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(name,
                              style: TextStyle(
                                  color: appText,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14)),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: mins / maxMins,
                              backgroundColor:
                                  const Color(0xFFF59E0B).withOpacity(0.1),
                              valueColor: const AlwaysStoppedAnimation<Color>(
                                  Color(0xFFF59E0B)),
                              minHeight: 6,
                            ),
                          ),
                        ]),
                  ),
                  const SizedBox(width: 16),
                  Text('${mins}m',
                      style: const TextStyle(
                          color: Color(0xFFF59E0B),
                          fontWeight: FontWeight.w900,
                          fontSize: 15)),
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
      Color primaryColor,
      Color cardBg,
      Color innerBoxBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appText,
      Color appTextVariant) {
    final Map<String, Map<String, dynamic>> staffSummary = {};
    for (final r in records) {
      final id = r['staffEmail'] as String? ?? '';
      if (id.isEmpty) continue;
      staffSummary.putIfAbsent(
          id,
          () => {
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
      ..sort((a, b) => (b['present'] as int).compareTo(a['present'] as int));

    return Container(
      decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Icon(Icons.people_rounded, color: primaryColor, size: 22),
                  const SizedBox(width: 12),
                  Text('Per-Staff Summary (7d)',
                      style: TextStyle(
                          color: appText,
                          fontSize: 20,
                          fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 4),
                Text('Shifts · Present · Late · Absent · Avg Hours',
                    style: TextStyle(
                        color: appTextVariant.withOpacity(0.6), fontSize: 13)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            decoration: BoxDecoration(
              color: innerBoxBg,
              border: Border(
                  bottom: BorderSide(color: glassBorder),
                  top: BorderSide(color: glassBorder)),
            ),
            child: Row(children: [
              Expanded(
                  flex: 3,
                  child: Text('EMPLOYEE',
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1,
                          color: appTextVariant.withOpacity(0.6)))),
              Expanded(child: _th('SHIFTS', appTextVariant)),
              Expanded(child: _th('PRES', appTextVariant)),
              Expanded(child: _th('LATE', appTextVariant)),
              Expanded(child: _th('ABS', appTextVariant)),
              Expanded(child: _th('AVG H', appTextVariant)),
            ]),
          ),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  ...staffList.take(8).map((s) {
                    final shifts = s['shifts'] as int;
                    final present = s['present'] as int;
                    final late = s['late'] as int;
                    final absent = s['absent'] as int;
                    final hours = s['hours'] as double;
                    final avgH = shifts > 0 ? hours / shifts : 0.0;
                    return Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 24, vertical: 16),
                      decoration: BoxDecoration(
                          border:
                              Border(bottom: BorderSide(color: glassBorder))),
                      child: Row(children: [
                        Expanded(
                          flex: 3,
                          child: Text(s['name'] as String,
                              style: TextStyle(
                                  color: appText,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13),
                              overflow: TextOverflow.ellipsis),
                        ),
                        Expanded(
                            child: Text('$shifts',
                                style: TextStyle(
                                    color: appTextVariant, fontSize: 13))),
                        Expanded(
                            child: Text('$present',
                                style: const TextStyle(
                                    color: Color(0xFF22C55E),
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13))),
                        Expanded(
                            child: Text('$late',
                                style: TextStyle(
                                    color: late > 0
                                        ? const Color(0xFFF59E0B)
                                        : appTextVariant,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13))),
                        Expanded(
                            child: Text('$absent',
                                style: TextStyle(
                                    color: absent > 0
                                        ? const Color(0xFFEF4444)
                                        : appTextVariant,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13))),
                        Expanded(
                            child: Text('${avgH.toStringAsFixed(1)}h',
                                style:
                                    TextStyle(color: appText, fontSize: 13))),
                      ]),
                    );
                  }),
                ],
              ),
            ),
          )
        ],
      ),
    );
  }

  Widget _th(String text, Color appTextVariant) => Text(text,
      style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w900,
          letterSpacing: 1,
          color: appTextVariant.withOpacity(0.6)));
}
