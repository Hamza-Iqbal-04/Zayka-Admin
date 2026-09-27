import 'package:cloud_firestore/cloud_firestore.dart';
import '../Screens/large/dashboard_calculator.dart';
import '../services/aggregators/aggregator_service.dart';

class DashboardStatsModel {
  final String branchId;
  final String dateStr;
  final double totalRevenue;
  final int orderCount;
  final int activeOrders;
  final int deliveredOrders;
  final int delayedOrders;
  final int takeawayOrders;
  final int walkInOrders;
  final int onlineOrders;
  final String bestSeller;
  final List<HourlyOrderDataModel> hourlyData;
  final AggregatorSummary aggregatorSummary;
  final DateTime? lastUpdatedAt;

  DashboardStatsModel({
    required this.branchId,
    required this.dateStr,
    required this.totalRevenue,
    required this.orderCount,
    required this.activeOrders,
    required this.deliveredOrders,
    required this.delayedOrders,
    required this.takeawayOrders,
    required this.walkInOrders,
    required this.onlineOrders,
    required this.bestSeller,
    required this.hourlyData,
    required this.aggregatorSummary,
    this.lastUpdatedAt,
  });

  factory DashboardStatsModel.fromMap(Map<String, dynamic> map, {String? docId}) {
    final rawHourly = map['hourlyData'] as List? ?? [];
    final hourlyList = rawHourly.map((item) {
      if (item is Map) {
        final m = Map<String, dynamic>.from(item);
        return HourlyOrderDataModel(
          (m['hour'] ?? '00').toString(),
          ((m['revenue'] as num?) ?? 0.0).toDouble(),
          ((m['orderCount'] as num?) ?? 0).toInt(),
        );
      }
      return HourlyOrderDataModel('00', 0.0, 0);
    }).toList();

    // Aggregator Summary parsing
    final rawAgg = map['aggregatorSummary'] as Map? ?? {};
    final aggMap = Map<String, dynamic>.from(rawAgg);
    final aggSummary = AggregatorSummary(
      orderCount: (aggMap['totalOrders'] as num?)?.toInt() ?? (aggMap['orderCount'] as num?)?.toInt() ?? 0,
      grossSales: ((aggMap['grossSales'] as num?) ?? 0.0).toDouble(),
      aggregatorDeductions: ((aggMap['deductions'] as num?) ?? (aggMap['aggregatorDeductions'] as num?) ?? 0.0).toDouble(),
      ownRiderCost: ((aggMap['ownRiderCost'] as num?) ?? 0.0).toDouble(),
      netReceivable: ((aggMap['netReceivable'] as num?) ?? 0.0).toDouble(),
      netAfterOwnRiderCost: ((aggMap['netAfterOwnRiderCost'] as num?) ?? 0.0).toDouble(),
      countBySource: const {},
      deductionsBySource: const {},
      grossBySource: const {},
      ownRiderCostBySource: const {},
    );

    DateTime? lastUpdated;
    final rawTs = map['lastUpdatedAt'];
    if (rawTs is Timestamp) {
      lastUpdated = rawTs.toDate();
    } else if (rawTs is String) {
      lastUpdated = DateTime.tryParse(rawTs);
    } else if (rawTs is int) {
      lastUpdated = DateTime.fromMillisecondsSinceEpoch(rawTs);
    }

    return DashboardStatsModel(
      branchId: (map['branchId'] ?? docId ?? '').toString(),
      dateStr: (map['dateStr'] ?? '').toString(),
      totalRevenue: ((map['totalRevenue'] as num?) ?? 0.0).toDouble(),
      orderCount: (map['orderCount'] as num?)?.toInt() ?? 0,
      activeOrders: (map['activeOrders'] as num?)?.toInt() ?? 0,
      deliveredOrders: (map['deliveredOrders'] as num?)?.toInt() ?? 0,
      delayedOrders: (map['delayedOrders'] as num?)?.toInt() ?? 0,
      takeawayOrders: (map['takeawayOrders'] as num?)?.toInt() ?? 0,
      walkInOrders: (map['walkInOrders'] as num?)?.toInt() ?? 0,
      onlineOrders: (map['onlineOrders'] as num?)?.toInt() ?? 0,
      bestSeller: (map['bestSeller'] ?? 'No sales').toString(),
      hourlyData: hourlyList,
      aggregatorSummary: aggSummary,
      lastUpdatedAt: lastUpdated,
    );
  }

  factory DashboardStatsModel.empty({String branchId = '', String dateStr = ''}) {
    final emptyHourly = List.generate(
      24,
      (i) => HourlyOrderDataModel(i.toString().padLeft(2, '0'), 0.0, 0),
    );
    return DashboardStatsModel(
      branchId: branchId,
      dateStr: dateStr,
      totalRevenue: 0.0,
      orderCount: 0,
      activeOrders: 0,
      deliveredOrders: 0,
      delayedOrders: 0,
      takeawayOrders: 0,
      walkInOrders: 0,
      onlineOrders: 0,
      bestSeller: 'No sales',
      hourlyData: emptyHourly,
      aggregatorSummary: AggregatorSummary.empty(),
    );
  }

  /// Merges multiple DashboardStatsModels into one (for multi-branch or date range selection)
  static DashboardStatsModel merge(List<DashboardStatsModel> statsList) {
    if (statsList.isEmpty) return DashboardStatsModel.empty();
    if (statsList.length == 1) return statsList.first;

    double totalRevenue = 0.0;
    int orderCount = 0;
    int activeOrders = 0;
    int deliveredOrders = 0;
    int delayedOrders = 0;
    int takeawayOrders = 0;
    int walkInOrders = 0;
    int onlineOrders = 0;

    int aggTotalOrders = 0;
    double aggGrossSales = 0.0;
    double aggDeductions = 0.0;
    double aggOwnRiderCost = 0.0;
    double aggNetReceivable = 0.0;

    final hourlyMap = <String, HourlyOrderDataModel>{};
    for (int i = 0; i < 24; i++) {
      final hour = i.toString().padLeft(2, '0');
      hourlyMap[hour] = HourlyOrderDataModel(hour, 0.0, 0);
    }

    for (final stats in statsList) {
      totalRevenue += stats.totalRevenue;
      orderCount += stats.orderCount;
      activeOrders += stats.activeOrders;
      deliveredOrders += stats.deliveredOrders;
      delayedOrders += stats.delayedOrders;
      takeawayOrders += stats.takeawayOrders;
      walkInOrders += stats.walkInOrders;
      onlineOrders += stats.onlineOrders;

      aggTotalOrders += stats.aggregatorSummary.orderCount;
      aggGrossSales += stats.aggregatorSummary.grossSales;
      aggDeductions += stats.aggregatorSummary.aggregatorDeductions;
      aggOwnRiderCost += stats.aggregatorSummary.ownRiderCost;
      aggNetReceivable += stats.aggregatorSummary.netReceivable;

      for (final h in stats.hourlyData) {
        final current = hourlyMap[h.hour] ?? HourlyOrderDataModel(h.hour, 0.0, 0);
        hourlyMap[h.hour] = HourlyOrderDataModel(
          h.hour,
          current.revenue + h.revenue,
          current.orderCount + h.orderCount,
        );
      }
    }

    final hourlyList = hourlyMap.values.toList()..sort((a, b) => a.hour.compareTo(b.hour));
    final first = statsList.first;

    final itemQuantities = <String, double>{};
    for (final stats in statsList) {
      final bs = stats.bestSeller.trim();
      if (bs.isNotEmpty && bs != 'No sales' && bs.contains(' x')) {
        final lastXIndex = bs.lastIndexOf(' x');
        final name = bs.substring(0, lastXIndex).trim();
        final qtyStr = bs.substring(lastXIndex + 2).trim();
        final qty = double.tryParse(qtyStr) ?? 1.0;
        if (name.isNotEmpty) {
          itemQuantities[name] = (itemQuantities[name] ?? 0) + qty;
        }
      }
    }

    String mergedBestSeller = 'No sales';
    double maxQty = 0;
    for (final entry in itemQuantities.entries) {
      if (entry.value > maxQty) {
        maxQty = entry.value;
        final formattedQty = entry.value % 1 == 0
            ? entry.value.toInt().toString()
            : entry.value.toStringAsFixed(2);
        mergedBestSeller = '${entry.key} x$formattedQty';
      }
    }
    if (mergedBestSeller == 'No sales' && first.bestSeller != 'No sales') {
      mergedBestSeller = first.bestSeller;
    }

    return DashboardStatsModel(
      branchId: 'merged',
      dateStr: first.dateStr,
      totalRevenue: totalRevenue,
      orderCount: orderCount,
      activeOrders: activeOrders,
      deliveredOrders: deliveredOrders,
      delayedOrders: delayedOrders,
      takeawayOrders: takeawayOrders,
      walkInOrders: walkInOrders,
      onlineOrders: onlineOrders,
      bestSeller: mergedBestSeller,
      hourlyData: hourlyList,
      aggregatorSummary: AggregatorSummary(
        orderCount: aggTotalOrders,
        grossSales: aggGrossSales,
        aggregatorDeductions: aggDeductions,
        ownRiderCost: aggOwnRiderCost,
        netReceivable: aggNetReceivable,
        netAfterOwnRiderCost: aggNetReceivable - aggOwnRiderCost,
        countBySource: const {},
        deductionsBySource: const {},
        grossBySource: const {},
        ownRiderCostBySource: const {},
      ),
    );
  }
}
