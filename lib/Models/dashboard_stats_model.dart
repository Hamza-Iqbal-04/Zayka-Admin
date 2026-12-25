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
    double safeDouble(dynamic value) {
      final n = value is num
          ? value.toDouble()
          : (double.tryParse(value?.toString() ?? '') ?? 0.0);
      return n.isFinite ? n : 0.0;
    }

    int safeInt(dynamic value) {
      if (value is num) {
        return value.isFinite ? value.toInt() : 0;
      }
      return int.tryParse(value?.toString() ?? '') ?? 0;
    }

    final rawHourlyObj = map['hourlyData'];
    final rawHourly = rawHourlyObj is List ? rawHourlyObj : const [];
    final hourlyList = rawHourly.map((item) {
      if (item is Map) {
        final m = Map<String, dynamic>.from(item);
        return HourlyOrderDataModel(
          (m['hour'] ?? '00').toString(),
          safeDouble(m['revenue']),
          safeInt(m['orderCount']),
        );
      }
      return HourlyOrderDataModel('00', 0.0, 0);
    }).toList();

    // Aggregator Summary parsing (never hard-cast untrusted Firestore shapes)
    final rawAggObj = map['aggregatorSummary'];
    final aggMap = rawAggObj is Map
        ? Map<String, dynamic>.from(rawAggObj)
        : const <String, dynamic>{};
    final aggSummary = AggregatorSummary(
      orderCount: safeInt(aggMap['totalOrders'] ?? aggMap['orderCount']),
      grossSales: safeDouble(aggMap['grossSales']),
      aggregatorDeductions:
          safeDouble(aggMap['deductions'] ?? aggMap['aggregatorDeductions']),
      ownRiderCost: safeDouble(aggMap['ownRiderCost']),
      netReceivable: safeDouble(aggMap['netReceivable']),
      netAfterOwnRiderCost: safeDouble(aggMap['netAfterOwnRiderCost']),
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
      totalRevenue: safeDouble(map['totalRevenue']),
      orderCount: safeInt(map['orderCount']),
      activeOrders: safeInt(map['activeOrders']),
      deliveredOrders: safeInt(map['deliveredOrders']),
      delayedOrders: safeInt(map['delayedOrders']),
      takeawayOrders: safeInt(map['takeawayOrders']),
      walkInOrders: safeInt(map['walkInOrders']),
      onlineOrders: safeInt(map['onlineOrders']),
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
        final rawHour = int.tryParse(h.hour.split(':').first.trim());
        final normHour = (rawHour == null ? 0 : rawHour.clamp(0, 23))
            .toString()
            .padLeft(2, '0');
        final current =
            hourlyMap[normHour] ?? HourlyOrderDataModel(normHour, 0.0, 0);
        hourlyMap[normHour] = HourlyOrderDataModel(
          normHour,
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
      if (bs.isEmpty || bs == 'No sales') continue;
      if (bs.contains(' x')) {
        final lastXIndex = bs.lastIndexOf(' x');
        final name = bs.substring(0, lastXIndex).trim();
        final qtyStr = bs.substring(lastXIndex + 2).trim();
        final qty = double.tryParse(qtyStr) ?? 1.0;
        if (name.isNotEmpty) {
          itemQuantities[name] = (itemQuantities[name] ?? 0) + qty;
        }
      } else {
        itemQuantities[bs] = (itemQuantities[bs] ?? 0) + 1.0;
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
    if (mergedBestSeller == 'No sales') {
      final fallback = statsList.firstWhere(
        (s) => s.bestSeller.trim().isNotEmpty && s.bestSeller.trim() != 'No sales',
        orElse: () => first,
      );
      if (fallback.bestSeller.trim().isNotEmpty) {
        mergedBestSeller = fallback.bestSeller.trim();
      }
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
