import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/Permissions.dart';
import 'package:syncfusion_flutter_charts/charts.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../main.dart';
import '../../services/inventory/waste_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/core/app_feature_service.dart';
import 'WasteEntryScreenLarge.dart';
import 'WasteHistoryScreen.dart';
import 'WasteLoggingScannerScreen.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/safe_firestore_value.dart';
import '../../utils/unit_utils.dart';
import '../../theme/app_theme_tokens.dart';

// ─── Theme Colors ───────────────────────────────────────────────────────────
class _WColors {
  static Color surface(BuildContext context) => context.appColors.surface;
  static Color surfaceSubtle(BuildContext context) =>
      context.appColors.surfaceSubtle;
  static Color border(BuildContext context) => context.appColors.border;
  static Color primary(BuildContext context) => context.appColors.primary;
  static Color onPrimary(BuildContext context) => context.appColors.onPrimary;
  static Color textMain(BuildContext context) => context.appColors.textPrimary;
  static Color textMuted(BuildContext context) => context.appColors.textMuted;
  static Color success(BuildContext context) => context.appColors.success;
  static Color warning(BuildContext context) => context.appColors.warning;
  static Color danger(BuildContext context) => context.appColors.danger;
  static Color info(BuildContext context) => context.appColors.info;
}

class WasteDashboardScreen extends StatefulWidget {
  const WasteDashboardScreen({super.key});

  @override
  State<WasteDashboardScreen> createState() => _WasteDashboardScreenState();
}

class _WasteDashboardScreenState extends State<WasteDashboardScreen> {
  late final WasteService _service;
  bool _serviceInitialized = false;
  String _trendMode = 'daily';
  String _datePreset = 'this_month'; // Default to this month for dashboard
  DateTimeRange? _range;
  final Set<String> _writeOffBusyKeys = <String>{};
  Stream<List<Map<String, dynamic>>>? _wasteStream;
  String _wasteStreamKey = '';

  Stream<List<Map<String, dynamic>>> _getWasteStream({
    required List<String> branchIds,
    required bool isSuperAdmin,
    DateTime? startDate,
    DateTime? endDate,
  }) {
    final sorted = List<String>.from(branchIds)..sort();
    // Bucket dates by day so clock-tick rebuilds reuse the same Firestore stream.
    final startKey = startDate == null
        ? 'null'
        : '${startDate.year}-${startDate.month}-${startDate.day}';
    final endKey = endDate == null
        ? 'null'
        : '${endDate.year}-${endDate.month}-${endDate.day}';
    final key = '${sorted.join('|')}::$isSuperAdmin::$_datePreset::$startKey::$endKey';
    if (_wasteStream == null || _wasteStreamKey != key) {
      _wasteStreamKey = key;
      _wasteStream = _service.streamWasteEntries(
        branchIds,
        limit: 10000,
        isSuperAdmin: isSuperAdmin,
        startDate: startDate,
        endDate: endDate,
      );
    }
    return _wasteStream!;
  }

  void _showSnackBar(String message, {Color? backgroundColor}) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: backgroundColor,
      ),
    );
  }

  void _applyDatePreset(String preset) async {
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final todayEnd = DateTime(now.year, now.month, now.day, 23, 59, 59);

    if (preset == 'all') {
      setState(() {
        _datePreset = preset;
        _range = null; // No range means all time
      });
    } else if (preset == 'this_month') {
      setState(() {
        _datePreset = preset;
        _range = DateTimeRange(
            start: DateTime(now.year, now.month, 1), end: todayEnd);
      });
    } else if (preset == 'today') {
      setState(() {
        _datePreset = preset;
        _range = DateTimeRange(start: todayStart, end: todayEnd);
      });
    } else if (preset == 'last7') {
      setState(() {
        _datePreset = preset;
        _range = DateTimeRange(
            start: todayStart.subtract(const Duration(days: 6)), end: todayEnd);
      });
    } else if (preset == 'last30') {
      setState(() {
        _datePreset = preset;
        _range = DateTimeRange(
            start: todayStart.subtract(const Duration(days: 29)),
            end: todayEnd);
      });
    } else if (preset == 'custom') {
      final picked = await showDateRangePicker(
        context: context,
        firstDate: now.subtract(const Duration(days: 365)),
        lastDate: now.add(const Duration(days: 365)),
        initialDateRange: _range,
      );
      if (picked != null) {
        setState(() {
          _datePreset = preset;
          _range = DateTimeRange(
            start: DateTime(
              picked.start.year,
              picked.start.month,
              picked.start.day,
            ),
            end: DateTime(
              picked.end.year,
              picked.end.month,
              picked.end.day,
              23,
              59,
              59,
            ),
          );
        });
      } else {
        // User cancelled, keep previous preset or revert to this_month
        if (_range == null) {
          setState(() => _datePreset = 'all');
        } else {
          setState(() => _datePreset = 'custom');
        }
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _service = Provider.of<WasteService>(context, listen: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final canLogWaste = FeatureAccessMatrix.requirementForRouteKey('waste')
        .allowsOperational(context.read<AppFeatureService>());

    // FIX H20: determine the start of the *previous* period first so we can
    // pass it as startDate to the stream and avoid fetching thousands of docs.
    final now = DateTime.now();
    final todayEnd = DateTime(now.year, now.month, now.day, 23, 59, 59);
    DateTime startCurrent = DateTime(now.year, now.month, 1);
    DateTime endCurrent = todayEnd;
    if (_range != null) {
      startCurrent = _range!.start;
      endCurrent = _range!.end;
    }
    final rangeDurationDays = endCurrent.difference(startCurrent).inDays > 0
        ? endCurrent.difference(startCurrent).inDays
        : 1;
    final endPrev = startCurrent.subtract(const Duration(seconds: 1));
    final startPrev = _datePreset == 'all'
        ? null // all-time: no lower bound for prev period
        : endPrev.subtract(Duration(days: rangeDurationDays));

    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _getWasteStream(
        branchIds: branchIds,
        isSuperAdmin: userScope.isSuperAdmin,
        startDate: startPrev,
        endDate: _datePreset == 'all' ? null : endCurrent,
      ),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const QoreAnalyticsSkeleton();
        }
        if (snapshot.hasError) {
          return LargeScreenErrorState(
            title: 'Waste data could not load',
            message:
                'Refresh Waste. If the list still does not load, contact an admin.',
            source: 'WasteDashboardScreen.wasteEntries',
            error: snapshot.error,
          );
        }

        if (branchIds.isEmpty && !userScope.isSuperAdmin) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.store_mall_directory_outlined,
                  size: 64,
                  color: _WColors.primary(context).withValues(alpha: 0.5),
                ),
                const SizedBox(height: 16),
                Text('No Branch Selected',
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: _WColors.textMain(context))),
                const SizedBox(height: 8),
                Text(
                  'Please select one or more branches from the top menu to view waste data.',
                  style: TextStyle(color: _WColors.textMuted(context)),
                ),
              ],
            ),
          );
        }

        final entries = snapshot.data ?? [];

        // Recalculate current/end based on applied preset (range already set above)
        final effectiveStart = _range != null ? _range!.start : startCurrent;
        final effectiveEnd = _range != null ? _range!.end : endCurrent;

        final currentWindow = entries.where((e) {
          final dt = SafeFirestoreValue.timestamp(e['wasteDate']);
          if (dt == null) return false;
          if (_datePreset == 'all') return true; // all entries
          return !dt.isBefore(effectiveStart) && !dt.isAfter(effectiveEnd);
        }).toList();

        // FIX H21: for 'all time', compare against the first half vs second half
        // of the entire dataset rather than using a 10-year-ago anchor.
        List<Map<String, dynamic>> prevWindow;
        double currentPeriodLoss;
        if (_datePreset == 'all') {
          final sorted = [...entries]..sort((a, b) {
              final da = SafeFirestoreValue.timestamp(a['wasteDate']) ??
                  DateTime.now();
              final db = SafeFirestoreValue.timestamp(b['wasteDate']) ??
                  DateTime.now();
              return da.compareTo(db);
            });
          if (sorted.length < 2) {
            prevWindow = [];
            currentPeriodLoss = _sumLoss(currentWindow);
          } else {
            final firstDate =
                SafeFirestoreValue.timestamp(sorted.first['wasteDate']) ??
                    DateTime.now();
            final lastDate =
                SafeFirestoreValue.timestamp(sorted.last['wasteDate']) ??
                    DateTime.now();
            final midpointDate = firstDate.add(
              Duration(days: lastDate.difference(firstDate).inDays ~/ 2),
            );
            prevWindow = entries.where((e) {
              final dt = SafeFirestoreValue.timestamp(e['wasteDate']);
              return dt != null && dt.isBefore(midpointDate);
            }).toList();
            final secondHalf = entries.where((e) {
              final dt = SafeFirestoreValue.timestamp(e['wasteDate']);
              return dt != null && !dt.isBefore(midpointDate);
            }).toList();
            currentPeriodLoss = _sumLoss(secondHalf);
          }
        } else {
          prevWindow = entries.where((e) {
            final dt = SafeFirestoreValue.timestamp(e['wasteDate']);
            if (dt == null || startPrev == null) return false;
            return !dt.isBefore(startPrev) && !dt.isAfter(endPrev);
          }).toList();
          currentPeriodLoss = _sumLoss(currentWindow);
        }

        final currentLoss = _sumLoss(currentWindow);
        final prevLoss = _sumLoss(prevWindow);
        final deltaPct = prevLoss == 0
            ? 0.0
            : (((currentPeriodLoss - prevLoss) / prevLoss) * 100).toDouble();
        final reasonBreakdown = _groupByReason(currentWindow);
        final trendPoints = _buildTrendData(currentWindow, mode: _trendMode);
        final topItems = _topItems(currentWindow);
        final recent = currentWindow.take(5).toList();

        return ListView(
          padding: const EdgeInsets.all(24),
          children: [
            // ─── Title ───────────────────────────────────────────
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: _WColors.surface(context),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.analytics_outlined,
                      color: _WColors.primary(context), size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Waste Management & Analytics',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          color: _WColors.textMain(context),
                          letterSpacing: -0.3,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Track food waste, monitor costs, and optimize kitchen efficiency.',
                        style: TextStyle(
                            fontSize: 12, color: _WColors.textMuted(context)),
                      ),
                    ],
                  ),
                ),
                // --- Dashboard Date Filter ---
                Container(
                  width: 170,
                  height: 40,
                  decoration: BoxDecoration(
                    color: _WColors.surfaceSubtle(context),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: _WColors.border(context)),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _datePreset,
                      isExpanded: true,
                      icon: const Icon(Icons.calendar_today, size: 16),
                      style: TextStyle(
                          fontSize: 13,
                          color: _WColors.textMain(context),
                          fontWeight: FontWeight.w500),
                      items: const [
                        DropdownMenuItem(
                            value: 'this_month', child: Text('This Month')),
                        DropdownMenuItem(value: 'today', child: Text('Today')),
                        DropdownMenuItem(
                            value: 'last7', child: Text('Last 7 Days')),
                        DropdownMenuItem(
                            value: 'last30', child: Text('Last 30 Days')),
                        DropdownMenuItem(value: 'all', child: Text('All Time')),
                        DropdownMenuItem(
                            value: 'custom', child: Text('Custom Range')),
                      ],
                      onChanged: (v) => _applyDatePreset(v ?? 'this_month'),
                    ),
                  ),
                ),
                if (_datePreset == 'custom' && _range != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    '${_range!.start.toLocal().toString().split(' ').first}\n${_range!.end.toLocal().toString().split(' ').first}',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      color: _WColors.primary(context),
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 20),

            // ─── KPI Cards ───────────────────────────────────────
            _kpiRow(
                currentLoss: currentLoss,
                deltaPct: deltaPct,
                count: currentWindow.length),
            const SizedBox(height: 20),

            if (canLogWaste)
              _expiredStockReviewCard(branchIds, userScope),
            const SizedBox(height: 20),

            // ─── Recent Entries Table ────────────────────────────
            _card(
              title: 'Recent Waste Entries',
              trailing: TextButton(
                onPressed: () =>
                    Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute(builder: (_) => const WasteHistoryScreen()),
                ),
                child: Text('View All History',
                    style: TextStyle(
                        color: _WColors.primary(context),
                        fontWeight: FontWeight.w600,
                        fontSize: 13)),
              ),
              child: recent.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text('No recent waste entries.',
                          style: TextStyle(color: _WColors.textMuted(context))),
                    )
                  : Column(
                      children: recent.map((e) {
                        final qty = (e['quantity'] as num?)?.toDouble() ?? 0.0;
                        final loss = _entryLoss(e);
                        final dt = SafeFirestoreValue.timestamp(e['wasteDate']);
                        final reason = (e['reason'] ?? '').toString();
                        return Container(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: _WColors.border(context)
                                    .withValues(alpha: 0.6),
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      (e['itemName'] ?? '').toString(),
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: _WColors.textMain(context),
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      dt
                                              ?.toLocal()
                                              .toString()
                                              .split('.')
                                              .first ??
                                          '-',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: _WColors.textMuted(context)),
                                    ),
                                  ],
                                ),
                              ),
                              Expanded(
                                flex: 1,
                                child: Text(
                                  UnitUtils.formatQuantity(
                                      qty, e['unit']?.toString()),
                                  style: TextStyle(
                                      fontSize: 13,
                                      color: _WColors.textMain(context)),
                                ),
                              ),
                              Expanded(
                                flex: 2,
                                child: _reasonBadge(reason),
                              ),
                              Expanded(
                                flex: 2,
                                child: Text(
                                  CurrencyFormatter.format(loss),
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: _WColors.textMain(context),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
            ),
            const SizedBox(height: 20),

            // ─── Charts Row ─────────────────────────────────────
            LayoutBuilder(builder: (ctx, constraints) {
              final isWide = constraints.maxWidth > 700;
              final trendChart = _card(
                title: 'Waste Trend Analysis',
                trailing: _trendModePills(),
                child: trendPoints.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text('No trend data.',
                            style:
                                TextStyle(color: _WColors.textMuted(context))),
                      )
                    : SizedBox(
                        height: 240,
                        child: SfCartesianChart(
                          plotAreaBorderWidth: 0,
                          primaryXAxis: CategoryAxis(
                            labelStyle: TextStyle(
                                color: _WColors.textMuted(context),
                                fontSize: 12),
                            majorGridLines: const MajorGridLines(width: 0),
                            axisLine: AxisLine(color: _WColors.border(context)),
                          ),
                          primaryYAxis: NumericAxis(
                            labelStyle: TextStyle(
                                color: _WColors.textMuted(context),
                                fontSize: 12),
                            majorGridLines: MajorGridLines(
                              color: _WColors.border(context)
                                  .withValues(alpha: 0.5),
                              dashArray: const [4, 4],
                            ),
                            axisLine: const AxisLine(width: 0),
                          ),
                          series: <CartesianSeries>[
                            ColumnSeries<_TrendPoint, String>(
                              dataSource: trendPoints,
                              xValueMapper: (p, _) => p.label,
                              yValueMapper: (p, _) => p.value,
                              color: _WColors.primary(context),
                              borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(4)),
                              width: 0.6,
                            ),
                          ],
                        ),
                      ),
              );

              final reasonChart = _card(
                title: 'Waste Reasons',
                child: reasonBreakdown.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text('No data this month.',
                            style:
                                TextStyle(color: _WColors.textMuted(context))),
                      )
                    : Column(
                        children: [
                          SizedBox(
                            height: 200,
                            child: SfCircularChart(
                              margin: EdgeInsets.zero,
                              legend: Legend(
                                isVisible: true,
                                position: LegendPosition.bottom,
                                textStyle: TextStyle(
                                    color: _WColors.textMuted(context),
                                    fontSize: 12),
                              ),
                              series: <CircularSeries>[
                                DoughnutSeries<_ReasonPoint, String>(
                                  dataSource: reasonBreakdown,
                                  xValueMapper: (p, _) => p.reason,
                                  yValueMapper: (p, _) => p.value,
                                  innerRadius: '65%',
                                  pointColorMapper: (p, i) => _reasonColor(i),
                                  dataLabelSettings: DataLabelSettings(
                                    isVisible: true,
                                    textStyle: const TextStyle(
                                        color: Colors.white, fontSize: 12),
                                    labelPosition:
                                        ChartDataLabelPosition.outside,
                                    connectorLineSettings:
                                        ConnectorLineSettings(
                                      color: _WColors.border(context),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
              );

              if (isWide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 2, child: trendChart),
                    const SizedBox(width: 16),
                    Expanded(flex: 1, child: reasonChart),
                  ],
                );
              }
              return Column(
                children: [trendChart, const SizedBox(height: 16), reasonChart],
              );
            }),
            const SizedBox(height: 20),

            // ─── Top Wasted Items ────────────────────────────────
            _card(
              title: 'Top Wasted Items',
              child: topItems.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text('No items this month.',
                          style: TextStyle(color: _WColors.textMuted(context))),
                    )
                  : Column(
                      children: topItems.asMap().entries.map((entry) {
                        final e = entry.value;
                        final idx = entry.key;
                        return Container(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(
                            border: idx < topItems.length - 1
                                ? Border(
                                    bottom: BorderSide(
                                      color: _WColors.border(context)
                                          .withValues(alpha: 0.5),
                                    ),
                                  )
                                : null,
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 28,
                                height: 28,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: _WColors.primary(context)
                                      .withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '${idx + 1}',
                                  style: TextStyle(
                                    color: _WColors.primary(context),
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  e.itemName,
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: _WColors.textMain(context)),
                                ),
                              ),
                              Text(
                                UnitUtils.formatQuantity(e.quantity, ''),
                                style: TextStyle(
                                    fontSize: 12,
                                    color: _WColors.textMuted(context)),
                              ),
                              const SizedBox(width: 14),
                              Text(
                                CurrencyFormatter.format(e.loss),
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                  color: _WColors.danger(context),
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
            ),
            const SizedBox(height: 20),

            // ─── Bottom Actions ──────────────────────────────────
            Row(
              children: [
                Expanded(
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () =>
                          Navigator.of(context, rootNavigator: true).push(
                        MaterialPageRoute(
                            builder: (_) => const WasteHistoryScreen()),
                      ),
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: _WColors.border(context)),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.history,
                                size: 18, color: _WColors.primary(context)),
                            const SizedBox(width: 8),
                            Text('View History',
                                style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: _WColors.primary(context))),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () {
                        if (!userScope.can(Permissions.canManageWaste)) {
                          _showSnackBar('You do not have permission to manage waste tracking.');
                          return;
                        }
                        Navigator.of(context, rootNavigator: true).push(
                          MaterialPageRoute(
                              builder: (_) => const WasteEntryScreenLarge()),
                        );
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        decoration: BoxDecoration(
                          color: _WColors.primary(context),
                          borderRadius: BorderRadius.circular(10),
                          boxShadow: [
                            BoxShadow(
                              color: _WColors.primary(context)
                                  .withValues(alpha: 0.3),
                              blurRadius: 12,
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.add_rounded,
                                size: 18, color: _WColors.onPrimary(context)),
                            const SizedBox(width: 8),
                            Text(
                              'Log Waste',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: _WColors.onPrimary(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () {
                        if (!userScope.can(Permissions.canManageWaste)) {
                          _showSnackBar('You do not have permission to manage waste tracking.');
                          return;
                        }
                        Navigator.of(context, rootNavigator: true).push(
                          MaterialPageRoute(
                              builder: (_) => const WasteLoggingScannerScreen()),
                        );
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        decoration: BoxDecoration(
                          color:
                              _WColors.danger(context).withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: _WColors.danger(context)
                                .withValues(alpha: 0.24),
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.qr_code_scanner,
                                size: 18, color: _WColors.danger(context)),
                            const SizedBox(width: 8),
                            Text(
                              'Scan Waste',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: _WColors.danger(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
          ],
        );
      },
    );
  }

  // ─── Helpers ────────────────────────────────────────────────────────────

  Widget _trendModePills() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: ['daily', 'weekly', 'monthly'].map((mode) {
        final sel = _trendMode == mode;
        return Padding(
          padding: const EdgeInsets.only(left: 4),
          child: GestureDetector(
            onTap: () => setState(() => _trendMode = mode),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: sel
                    ? _WColors.primary(context)
                    : _WColors.primary(context).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: sel
                      ? _WColors.primary(context)
                      : _WColors.primary(context).withValues(alpha: 0.2),
                ),
              ),
              child: Text(
                mode[0].toUpperCase() + mode.substring(1),
                style: TextStyle(
                  fontSize: 12,
                  color: sel
                      ? _WColors.onPrimary(context)
                      : _WColors.primary(context),
                  fontWeight: sel ? FontWeight.bold : FontWeight.w500,
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _reasonBadge(String reason) {
    Color color;
    // FIX M13: match against the actual stored reason codes used when
    // waste entries are created (from WasteEntryScreen / WasteLoggingScannerScreen),
    // not localised display strings.
    switch (reason.toLowerCase()) {
      case 'expired':
      case 'spoilage':
        color = _WColors.danger(context);
        break;
      case 'spilled':
        color = _WColors.info(context);
        break;
      case 'damaged':
        color = Colors.brown.shade400;
        break;
      case 'overproduction':
        color = _WColors.warning(context);
        break;
      case 'returned':
        color = _WColors.warning(context);
        break;
      case 'quality':
        color = Colors.purple.shade300;
        break;
      case 'contamination':
        color = Colors.deepOrange.shade400;
        break;
      case 'other':
      default:
        color = _WColors.textMuted(context);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        reason,
        style:
            TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: color),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Color _reasonColor(int index) {
    final primary = _WColors.primary(context);
    final palette = [
      primary,
      primary.withValues(alpha: 0.72),
      _WColors.info(context),
      _WColors.danger(context),
      _WColors.warning(context),
    ];
    return palette[index % palette.length];
  }

  Widget _kpiRow({
    required double currentLoss,
    required double deltaPct,
    required int count,
  }) {
    final improving = deltaPct <= 0;
    String lossTitle;
    String vsSubtitle;
    String countSubtitle;

    switch (_datePreset) {
      case 'today':
        lossTitle = "Today's Loss";
        vsSubtitle = '${improving ? '↓' : '↑'} ${deltaPct.abs().toStringAsFixed(1)}% vs yesterday';
        countSubtitle = 'Entries logged today';
        break;
      case 'last7':
        lossTitle = 'Last 7 Days Loss';
        vsSubtitle = '${improving ? '↓' : '↑'} ${deltaPct.abs().toStringAsFixed(1)}% vs previous 7d';
        countSubtitle = 'Entries in period';
        break;
      case 'last30':
        lossTitle = 'Last 30 Days Loss';
        vsSubtitle = '${improving ? '↓' : '↑'} ${deltaPct.abs().toStringAsFixed(1)}% vs previous 30d';
        countSubtitle = 'Entries in period';
        break;
      case 'all':
        lossTitle = 'Total Recorded Loss';
        vsSubtitle = '${improving ? '↓' : '↑'} ${deltaPct.abs().toStringAsFixed(1)}% vs earlier period';
        countSubtitle = 'All-time waste logs';
        break;
      case 'custom':
        lossTitle = 'Selected Period Loss';
        vsSubtitle = '${improving ? '↓' : '↑'} ${deltaPct.abs().toStringAsFixed(1)}% vs previous period';
        countSubtitle = 'Entries in selected range';
        break;
      case 'this_month':
      default:
        lossTitle = 'This Month Loss';
        vsSubtitle = '${improving ? '↓' : '↑'} ${deltaPct.abs().toStringAsFixed(1)}% vs last month';
        countSubtitle = 'Entries this month';
        break;
    }

    return Row(
      children: [
        Expanded(
          child: _kpiCard(
            title: lossTitle,
            value: CurrencyFormatter.format(currentLoss),
            subtitle: vsSubtitle,
            color: improving
                ? _WColors.success(context)
                : _WColors.danger(context),
            icon: Icons.trending_down,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _kpiCard(
            title: 'Waste Count',
            value: '$count',
            subtitle: countSubtitle,
            color: _WColors.primary(context),
            icon: Icons.delete_outline,
          ),
        ),
      ],
    );
  }

  Widget _kpiCard({
    required String title,
    required String value,
    required String subtitle,
    required Color color,
    required IconData icon,
  }) {
    final cardBg = _WColors.surface(context);
    final glassBorder = _WColors.border(context);
    final premiumShadow = [
      BoxShadow(
        color: context.appColors.shadow,
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      ),
    ];
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(height: 16),
          Text(title,
              style: TextStyle(
                color: _WColors.textMuted(context),
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
              )),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
                color: color,
                fontWeight: FontWeight.w900,
                fontSize: 28,
                letterSpacing: -1.0),
          ),
          const SizedBox(height: 4),
          Text(subtitle,
              style:
                  TextStyle(color: _WColors.textMuted(context), fontSize: 12)),
        ],
      ),
    );
  }

  Widget _card({
    required String title,
    required Widget child,
    Widget? trailing,
  }) {
    final cardBg = _WColors.surface(context);
    final glassBorder = _WColors.border(context);
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: [
          BoxShadow(
            color: context.appColors.shadow,
            blurRadius: 32,
            spreadRadius: -4,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                      color: _WColors.textMain(context)),
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _expiredStockReviewCard(
    List<String> branchIds,
    UserScopeService userScope,
  ) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _service.streamExpiredStockCandidates(
        branchIds,
        isSuperAdmin: userScope.isSuperAdmin,
      ),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _card(
            title: 'Expired Stock Review',
            child: Text(
              'Expired stock could not be loaded right now.',
              style: TextStyle(color: _WColors.textMuted(context)),
            ),
          );
        }
        final rows = snapshot.data ?? const <Map<String, dynamic>>[];
        if (rows.isEmpty) {
          return _card(
            title: 'Expired Stock Review',
            trailing: Icon(Icons.verified_outlined,
                color: _WColors.success(context), size: 18),
            child: Text(
              'No expired perishable stock needs write-off.',
              style: TextStyle(color: _WColors.textMuted(context)),
            ),
          );
        }

        final previewRows = rows.take(6).toList();
        final totalCost = rows.fold<double>(
          0,
          (total, row) =>
              total + ((row['totalCost'] as num?)?.toDouble() ?? 0.0),
        );
        return _card(
          title: 'Expired Stock Review',
          trailing: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: _WColors.danger(context).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '${rows.length} batch${rows.length == 1 ? '' : 'es'}',
              style: TextStyle(
                color: _WColors.danger(context),
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Write-offs reduce inventory value and add waste loss to P&L. They do not create a new cash-flow payment.',
                style: TextStyle(color: _WColors.textMuted(context)),
              ),
              const SizedBox(height: 12),
              ...previewRows.map((row) => _expiredStockRow(row, userScope)),
              if (rows.length > previewRows.length)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '+${rows.length - previewRows.length} more expired batches',
                    style: TextStyle(color: _WColors.textMuted(context)),
                  ),
                ),
              const SizedBox(height: 10),
              Text(
                'Estimated write-off value: ${CurrencyFormatter.format(totalCost)}',
                style: TextStyle(
                  color: _WColors.textMain(context),
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _expiredStockRow(
    Map<String, dynamic> row,
    UserScopeService userScope,
  ) {
    final qty = (row['quantity'] as num?)?.toDouble() ?? 0.0;
    final unit = row['unit']?.toString() ?? '';
    final cost = (row['totalCost'] as num?)?.toDouble() ?? 0.0;
    final expiry = row['expiryDate'] as DateTime?;
    final busyKey = _expiredWriteOffKey(row);
    final isBusy = _writeOffBusyKeys.contains(busyKey);
    final isMissingExpiry = (row['reviewType'] ?? '') == 'missing_expiry';
    final detailText = isMissingExpiry
        ? '${UnitUtils.formatQuantity(qty, unit)} missing expiry info • ${CurrencyFormatter.format(cost)}'
        : '${UnitUtils.formatQuantity(qty, unit)} expired${expiry == null ? '' : ' on ${expiry.toLocal().toString().split(' ').first}'} • ${CurrencyFormatter.format(cost)}';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _WColors.surfaceSubtle(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _WColors.border(context)),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded,
              color: _WColors.danger(context), size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row['ingredientName']?.toString() ?? 'Ingredient',
                  style: TextStyle(
                    color: _WColors.textMain(context),
                    fontWeight: FontWeight.w800,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  detailText,
                  style: TextStyle(
                    color: _WColors.textMuted(context),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          TextButton.icon(
            onPressed:
                isBusy ? null : () => _confirmExpiredWriteOff(row, userScope),
            icon: isBusy
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: _WColors.danger(context),
                    ),
                  )
                : const Icon(Icons.playlist_add_check_rounded, size: 16),
            label: Text(isBusy ? 'Writing off...' : 'Write Off'),
            style: TextButton.styleFrom(
              foregroundColor: _WColors.danger(context),
            ),
          ),
        ],
      ),
    );
  }

  String _expiredWriteOffKey(Map<String, dynamic> row) {
    final ingredientId = row['ingredientId']?.toString().trim() ?? '';
    final branchId = row['branchId']?.toString().trim() ?? '';
    final batchId = row['batchId']?.toString().trim() ?? '';
    return '$ingredientId|$branchId|$batchId';
  }

  static double _entryLoss(Map<String, dynamic> e) {
    final loss = (e['estimatedLoss'] as num?)?.toDouble() ?? 0.0;
    if (loss > 0) return loss;
    final qty = (e['quantity'] as num?)?.toDouble() ?? 0.0;
    final unitCost = (e['unitCost'] as num?)?.toDouble() ?? 0.0;
    return qty * unitCost;
  }

  Future<void> _confirmExpiredWriteOff(
    Map<String, dynamic> row,
    UserScopeService userScope,
  ) async {
    final busyKey = _expiredWriteOffKey(row);
    if (_writeOffBusyKeys.contains(busyKey)) return;

    final qty = (row['quantity'] as num?)?.toDouble() ?? 0.0;
    final unit = row['unit']?.toString() ?? '';
    final unitCost = (row['unitCost'] as num?)?.toDouble() ?? 0.0;
    final totalCost =
        (row['totalCost'] as num?)?.toDouble() ?? (qty * unitCost);
    final ingredientName =
        row['ingredientName']?.toString() ?? 'this ingredient';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        var dialogBusy = false;
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('Write Off Expired Stock?'),
            content: Text(
              'This will log ${UnitUtils.formatQuantity(qty, unit)} of $ingredientName as expired waste (Loss: ${CurrencyFormatter.format(totalCost)}) and reduce inventory once.',
            ),
            actions: [
              TextButton(
                onPressed: dialogBusy ? null : () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: dialogBusy
                    ? null
                    : () {
                        setDialogState(() => dialogBusy = true);
                        Navigator.pop(ctx, true);
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: _WColors.danger(context),
                  foregroundColor: _WColors.onPrimary(context),
                ),
                child: dialogBusy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Write Off'),
              ),
            ],
          ),
        );
      },
    );
    if (confirmed != true) return;
    if (!mounted) return;

    setState(() => _writeOffBusyKeys.add(busyKey));
    try {
      final recorder = userScope.userIdentifier.isNotEmpty
          ? userScope.userIdentifier
          : (userScope.userEmail.isNotEmpty ? userScope.userEmail : 'system');
      final alreadyHandled = await _service.writeOffExpiredBatch(
        ingredientId: row['ingredientId']?.toString() ?? '',
        branchId: row['branchId']?.toString() ?? '',
        batchId: row['batchId']?.toString() ?? '',
        quantity: qty,
        unitCost: unitCost,
        estimatedLoss: totalCost,
        recordedBy: recorder,
        recordedByName: userScope.displayName,
        recordedByEmail: userScope.userEmail,
        recordedByUid: userScope.userIdentifier,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            alreadyHandled
                ? 'Expired stock was already written off.'
                : 'Expired stock written off (Loss: ${CurrencyFormatter.format(totalCost)}).',
          ),
          backgroundColor:
              alreadyHandled ? _WColors.info(context) : Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception(WasteService.displayError(e)),
      );
    } finally {
      if (mounted) {
        setState(() => _writeOffBusyKeys.remove(busyKey));
      }
    }
  }

  double _sumLoss(List<Map<String, dynamic>> entries) {
    return entries.fold<double>(
      0,
      (acc, e) => acc + _entryLoss(e),
    );
  }

  List<_ReasonPoint> _groupByReason(List<Map<String, dynamic>> entries) {
    final map = <String, double>{};
    for (final e in entries) {
      final reason = (e['reason'] ?? 'other').toString();
      final loss = _entryLoss(e);
      map[reason] = (map[reason] ?? 0) + loss;
    }
    return map.entries.map((e) => _ReasonPoint(e.key, e.value)).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
  }

  List<_TrendPoint> _buildTrendData(
    List<Map<String, dynamic>> entries, {
    required String mode,
  }) {
    final map = <String, double>{};
    for (final e in entries) {
      final dt = SafeFirestoreValue.timestamp(e['wasteDate']);
      if (dt == null) continue;
      final key = switch (mode) {
        'weekly' => '${dt.year}-W${((dt.day - 1) / 7).floor() + 1}',
        'monthly' => '${dt.year}-${dt.month.toString().padLeft(2, '0')}',
        _ =>
          '${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')}',
      };
      final loss = _entryLoss(e);
      map[key] = (map[key] ?? 0) + loss;
    }
    return map.entries.map((e) => _TrendPoint(e.key, e.value)).toList()
      ..sort((a, b) => a.label.compareTo(b.label));
  }

  List<_TopItem> _topItems(List<Map<String, dynamic>> entries) {
    final qtyMap = <String, double>{};
    final lossMap = <String, double>{};
    for (final e in entries) {
      final item = (e['itemName'] ?? '').toString();
      final qty = (e['quantity'] as num?)?.toDouble() ?? 0.0;
      final loss = _entryLoss(e);
      qtyMap[item] = (qtyMap[item] ?? 0) + qty;
      lossMap[item] = (lossMap[item] ?? 0) + loss;
    }
    final all = qtyMap.keys
        .map((k) => _TopItem(k, qtyMap[k] ?? 0, lossMap[k] ?? 0))
        .toList()
      ..sort((a, b) => b.loss.compareTo(a.loss));
    return all.take(5).toList();
  }
}

class _ReasonPoint {
  final String reason;
  final double value;
  _ReasonPoint(this.reason, this.value);
}

class _TrendPoint {
  final String label;
  final double value;
  _TrendPoint(this.label, this.value);
}

class _TopItem {
  final String itemName;
  final double quantity;
  final double loss;
  _TopItem(this.itemName, this.quantity, this.loss);
}
