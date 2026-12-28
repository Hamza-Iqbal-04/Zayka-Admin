import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
import '../../services/aggregators/aggregator_service.dart';

// ─── Data Models for Isolate ───

class DashboardStatsPayload {
  final List<Map<String, dynamic>> orders;
  final List<Map<String, dynamic>> expenses;
  final List<Map<String, dynamic>> aggregatorConfigs;
  final int windowStartMillis;
  final int windowEndMillis;
  final int nowQatarMillis;

  DashboardStatsPayload({
    required this.orders,
    required this.expenses,
    required this.aggregatorConfigs,
    required this.windowStartMillis,
    required this.windowEndMillis,
    required this.nowQatarMillis,
  });
}

class HourlyOrderDataModel {
  final String hour;
  final double revenue;
  final int orderCount;
  HourlyOrderDataModel(this.hour, this.revenue, this.orderCount);
}

class OrderTypeGroupModel {
  final String title;
  final List<Map<String, dynamic>> orders;
  OrderTypeGroupModel(this.title, this.orders);
}

class DashboardStatsResult {
  final int delayedOrders;
  final int takeawayOrders;
  final int walkInOrders;
  final int onlineOrders;
  final double expenseTotal;
  final String bestSeller;
  final List<HourlyOrderDataModel> hourlyData;
  final List<OrderTypeGroupModel> orderTypeGroups;
  final AggregatorSummary aggregatorSummary;
  final double totalRevenue;
  final int activeOrders;
  final int deliveredOrders;

  DashboardStatsResult({
    required this.delayedOrders,
    required this.takeawayOrders,
    required this.walkInOrders,
    required this.onlineOrders,
    required this.expenseTotal,
    required this.bestSeller,
    required this.hourlyData,
    required this.orderTypeGroups,
    required this.aggregatorSummary,
    required this.totalRevenue,
    required this.activeOrders,
    required this.deliveredOrders,
  });
}

// ─── The compute() function ───

DashboardStatsResult calculateDashboardStatsIsolate(DashboardStatsPayload payload) {
  final windowStart = DateTime.fromMillisecondsSinceEpoch(payload.windowStartMillis);
  final windowEnd = DateTime.fromMillisecondsSinceEpoch(payload.windowEndMillis);
  final nowQatar = DateTime.fromMillisecondsSinceEpoch(payload.nowQatarMillis);
  final List<AggregatorConfig> configs = payload.aggregatorConfigs.map((c) => AggregatorConfig.fromMap(c['id'] ?? '', c)).toList();

  int delayedOrders = 0;
  int takeawayOrders = 0;
  int walkInOrders = 0;
  int onlineOrders = 0;
  double totalRevenue = 0.0;
  int activeOrders = 0;
  int deliveredOrders = 0;

  final quantities = <String, double>{};
  final hourlyMap = <String, HourlyOrderDataModel>{};
  
  // Initialize 24 hours
  for (int i = 0; i < 24; i++) {
    final hour = i.toString().padLeft(2, '0');
    hourlyMap[hour] = HourlyOrderDataModel(hour, 0.0, 0);
  }

  // Categories for OrderTypeGroups
  final deliveryOrdersList = <Map<String, dynamic>>[];
  final takeawayOrdersList = <Map<String, dynamic>>[];
  final dineInOrdersList = <Map<String, dynamic>>[];
  final pickupOrdersList = <Map<String, dynamic>>[];

  bool isActiveOrderStatus(Map<String, dynamic> data) {
    final status = AppConstants.normalizeStatus(
      (data['status'] ?? data['orderStatus'] ?? '').toString(),
    ).toLowerCase().trim().replaceAll('-', '_').replaceAll(' ', '_');
    const inactive = {'cancelled', 'canceled', 'refunded', 'voided', 'rejected', 'paid', 'collected', 'completed', 'delivered', 'closed'};
    return !inactive.contains(status);
  }

  bool isDeliveredAggregatorStatus(Map<String, dynamic> data) {
    final status = AppConstants.normalizeStatus(
      (data['status'] ?? data['orderStatus'] ?? '').toString(),
    ).toLowerCase().trim().replaceAll('-', '_').replaceAll(' ', '_');
    const delivered = {'delivered', 'completed', 'paid', 'collected', 'closed', 'settled'};
    return delivered.contains(status);
  }

  DateTime? dateValue(dynamic value) {
    if (value == null) return null;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  for (final data in payload.orders) {
    // 1. Counters
    if (isActiveOrderStatus(data)) {
      activeOrders++;
      final created = dateValue(data['timestamp'] ?? data['createdAt']);
      if (created != null && nowQatar.difference(created).inMinutes >= 30) {
        delayedOrders++;
      }
    }
    if (isDeliveredAggregatorStatus(data)) {
      deliveredOrders++;
    }

    if (AggregatorService.isBillableOrder(data)) {
      final rawAmt = ((data['totalAmount'] as num?) ?? 0.0).toDouble();
      final refunded = ((data['refundAmount'] as num?) ??
              (data['refundedAmount'] as num?) ??
              0.0)
          .toDouble()
          .clamp(0.0, rawAmt > 0 ? rawAmt : 0.0);
      final netAmt = (rawAmt - refunded).clamp(0.0, double.infinity);
      totalRevenue += netAmt;

      // Hourly logic (aligned to Qatar Standard Time UTC+3)
      final created = dateValue(data['timestamp'] ?? data['createdAt']);
      if (created != null) {
        final utc = created.isUtc ? created : created.toUtc();
        final qatarDt = utc.add(const Duration(hours: 3));
        final hour = qatarDt.hour.toString().padLeft(2, '0');
        final current = hourlyMap[hour]!;
        hourlyMap[hour] = HourlyOrderDataModel(
          hour,
          current.revenue + netAmt,
          current.orderCount + 1,
        );
      }
    }

    // 2. Types
    // Null-safe: both fields may be absent in some legacy order docs
    final type = AppConstants.normalizeOrderType((data['Order_type'] ?? data['orderType'] ?? '').toString());
    final isAgg = AggregatorService.isAggregatorOrderData(data, configs: configs);
    final source = AggregatorService.normalizeSource(data['orderSource'] ?? data['source'] ?? data['Order_source'] ?? data['platform'] ?? data['channel']);
    
    if (type == AppConstants.orderTypeDelivery) deliveryOrdersList.add(data);
    else if (type == AppConstants.orderTypeTakeaway) takeawayOrdersList.add(data);
    else if (type == AppConstants.orderTypeDineIn) dineInOrdersList.add(data);
    else pickupOrdersList.add(data);

    if (type == AppConstants.orderTypeTakeaway) takeawayOrders++;
    
    if (!isAgg && (type == AppConstants.orderTypeDineIn || source == AppConstants.orderSourcePos)) {
      walkInOrders++;
    }
    
    if (type != AppConstants.orderTypeDineIn && type != AppConstants.orderTypeTakeaway) {
      if (isAgg) onlineOrders++;
      else if ({AppConstants.orderSourceWebsite, AppConstants.orderSourceApp, AppConstants.orderSourceQr, 'online', 'web'}.contains(source)) {
        onlineOrders++;
      }
    }

    // 3. Best Seller (only count completed/billable orders)
    if (AggregatorService.isBillableOrder(data)) {
      final rawItems = data['items'] ?? data['orderItems'] ?? data['cartItems'];
      if (rawItems is Iterable) {
        for (final rawItem in rawItems) {
          if (rawItem is Map) {
            final item = Map<String, dynamic>.from(rawItem);
            final name = (item['name'] ?? item['itemName'] ?? item['menuItemName'] ?? item['dishName'] ?? item['title'])?.toString().trim();
            if (name != null && name.isNotEmpty) {
              final qtyNum = item['quantity'] ?? item['qty'] ?? 1;
              final qty = (qtyNum is num) ? qtyNum.toDouble() : (double.tryParse(qtyNum.toString()) ?? 1.0);
              quantities[name] = (quantities[name] ?? 0) + (qty <= 0 ? 1 : qty);
            }
          }
        }
      }
    }
  }

  String bestSeller = 'No sales';
  if (quantities.isNotEmpty) {
    final entry = quantities.entries.reduce((a, b) => a.value >= b.value ? a : b);
    final qty = entry.value % 1 == 0 ? entry.value.toInt().toString() : entry.value.toStringAsFixed(3);
    bestSeller = '${entry.key} x$qty';
  }

  // 4. Expenses
  double expenseTotal = 0.0;
  for (final data in payload.expenses) {
    final status = (data['status'] ?? '').toString().toLowerCase();
    if (status == 'cancelled' ||
        status == 'canceled' ||
        status == 'void' ||
        status == 'voided') {
      continue;
    }

    final payments = data['paymentHistory'] as List?;
    final hasPaymentHistory = payments != null && payments.isNotEmpty;

    if (hasPaymentHistory) {
      // Expense tracks payments: ONLY sum payments that occurred within this window
      for (final p in payments) {
        if (p is Map) {
          final paidAt = dateValue(p['paidAt']);
          if (paidAt != null && !paidAt.isBefore(windowStart) && !paidAt.isAfter(windowEnd)) {
            expenseTotal += ((p['amount'] as num?) ?? 0.0).toDouble();
          }
        }
      }
    } else {
      // Only fall back to startDate if no payment records exist at all
      final startDate = dateValue(data['startDate']);
      if (startDate != null && !startDate.isBefore(windowStart) && !startDate.isAfter(windowEnd)) {
        expenseTotal += ((data['amount'] as num?) ?? 0.0).toDouble();
      }
    }
  }

  // 5. Aggregator Summary (billable only for financial totals, matching DashboardStats & Analytics)
  final aggregatorSummary = AggregatorService.summarizeOrders(payload.orders, configs: configs, billableOnly: true);

  final hourlyData = hourlyMap.values.toList()..sort((a, b) => a.hour.compareTo(b.hour));
  
  final orderTypeGroups = [
    if (deliveryOrdersList.isNotEmpty) OrderTypeGroupModel('Delivery', deliveryOrdersList),
    if (takeawayOrdersList.isNotEmpty) OrderTypeGroupModel('Takeaway', takeawayOrdersList),
    if (dineInOrdersList.isNotEmpty) OrderTypeGroupModel('Dine-in', dineInOrdersList),
    if (pickupOrdersList.isNotEmpty) OrderTypeGroupModel('Pickup', pickupOrdersList),
  ];

  return DashboardStatsResult(
    delayedOrders: delayedOrders,
    takeawayOrders: takeawayOrders,
    walkInOrders: walkInOrders,
    onlineOrders: onlineOrders,
    expenseTotal: expenseTotal,
    bestSeller: bestSeller,
    hourlyData: hourlyData,
    orderTypeGroups: orderTypeGroups,
    aggregatorSummary: aggregatorSummary,
    totalRevenue: totalRevenue,
    activeOrders: activeOrders,
    deliveredOrders: deliveredOrders,
  );
}
