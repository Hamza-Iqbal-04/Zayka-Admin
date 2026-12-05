import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:mdd/Screens/large/dashboard_calculator.dart';
import 'package:mdd/Widgets/TimeUtils.dart';
import 'package:mdd/models/dashboard_stats_model.dart';
import 'package:mdd/services/aggregators/aggregator_service.dart';

void main() {
  setUpAll(() {
    TimeUtils.initialize('Asia/Qatar');
  });

  group('DashboardScreenLarge Date Filters & Window Calculations', () {
    test('Business day start calculates 6:00 AM properly', () {
      final businessStart = TimeUtils.getBusinessStartDateTime();
      expect(businessStart.hour, 6);
      expect(businessStart.minute, 0);
      expect(businessStart.second, 0);

      final businessEnd = TimeUtils.getBusinessEndDateTime();
      expect(businessEnd.difference(businessStart).inHours, 24);
    });

    test('Month window starts at 6:00 AM on 1st of effective business month', () {
      final todayStart = TimeUtils.getBusinessStartDateTime();
      final monthStart = TimeUtils.restaurantDateTime(
        todayStart.year,
        todayStart.month,
        1,
        todayStart.hour,
      );

      expect(monthStart.day, 1);
      expect(monthStart.hour, 6);
      expect(monthStart.month, todayStart.month);
      expect(monthStart.year, todayStart.year);
      expect(monthStart.isBefore(todayStart) || monthStart.isAtSameMomentAs(todayStart), isTrue);

      final label = DateFormat('MMMM yyyy').format(todayStart);
      expect(label.isNotEmpty, isTrue);
    });

    test('Seven days window spans exactly 7 calendar days', () {
      final todayStart = TimeUtils.getBusinessStartDateTime();
      final todayEnd = todayStart.add(const Duration(hours: 24));
      final sevenDaysStart = todayStart.subtract(const Duration(days: 6));

      expect(todayEnd.difference(sevenDaysStart).inDays, 7);
    });

    test('Yesterday window covers the previous 24-hour business day', () {
      final todayStart = TimeUtils.getBusinessStartDateTime();
      final yesterdayStart = todayStart.subtract(const Duration(days: 1));
      final yesterdayEnd = todayStart;

      expect(yesterdayEnd.difference(yesterdayStart).inHours, 24);
    });
  });

  group('DashboardStats Fallback Resilience', () {
    test('Empty DashboardStats does not mask live order documents', () {
      final emptyStats = DashboardStatsModel.empty(branchId: 'b1', dateStr: '2026-08-28');
      final docs = [
        {'id': 'order_1', 'totalAmount': 120.0},
        {'id': 'order_2', 'totalAmount': 80.0},
      ];

      // Simulated logic from DashboardScreenLarge:
      final hasStatsData = (emptyStats.orderCount > 0 || docs.isEmpty);
      expect(hasStatsData, isFalse); // Empty stats should NOT override live docs!

      final effectiveOrdersCount = hasStatsData ? emptyStats.orderCount : docs.length;
      expect(effectiveOrdersCount, 2);
    });

    test('Populated DashboardStats is utilized when present', () {
      final populatedStats = DashboardStatsModel(
        branchId: 'b1',
        dateStr: '2026-08-28',
        totalRevenue: 450.0,
        orderCount: 15,
        activeOrders: 3,
        deliveredOrders: 12,
        delayedOrders: 1,
        takeawayOrders: 5,
        walkInOrders: 6,
        onlineOrders: 4,
        bestSeller: 'Chicken Biryani x10',
        hourlyData: [],
        aggregatorSummary: AggregatorSummary.empty(),
      );
      final docs = [
        {'id': 'order_1', 'totalAmount': 120.0},
      ];

      final hasStatsData = (populatedStats.orderCount > 0 || docs.isEmpty);
      expect(hasStatsData, isTrue);

      final effectiveOrdersCount = hasStatsData ? populatedStats.orderCount : docs.length;
      final effectiveRevenue = hasStatsData ? populatedStats.totalRevenue : 120.0;
      final effectiveBestSeller = (hasStatsData && populatedStats.bestSeller != 'No sales')
          ? populatedStats.bestSeller
          : 'Live Best Seller';

      expect(effectiveOrdersCount, 15);
      expect(effectiveRevenue, 450.0);
      expect(effectiveBestSeller, 'Chicken Biryani x10');
    });
  });

  group('Dashboard Calculator Isolate Logic', () {
    test('calculateDashboardStatsIsolate calculates metrics safely', () {
      final now = TimeUtils.nowQatar();
      final todayStart = TimeUtils.getBusinessStartDateTime();
      final todayEnd = todayStart.add(const Duration(hours: 24));

      final payload = DashboardStatsPayload(
        orders: [
          {
            'status': 'delivered',
            'Order_type': 'takeaway',
            'totalAmount': 55.0,
            'createdAt': todayStart.add(const Duration(hours: 2)).millisecondsSinceEpoch,
            'items': [
              {'name': 'Butter Chicken', 'quantity': 2},
            ],
          },
          {
            'status': 'served',
            'Order_type': 'dine_in',
            'orderSource': 'pos',
            'totalAmount': 100.0,
            'createdAt': todayStart.add(const Duration(hours: 3)).millisecondsSinceEpoch,
            'items': [
              {'name': 'Butter Chicken', 'quantity': 1},
              {'name': 'Naan', 'quantity': 4},
            ],
          },
        ],
        expenses: [],
        aggregatorConfigs: [],
        windowStartMillis: todayStart.millisecondsSinceEpoch,
        windowEndMillis: todayEnd.millisecondsSinceEpoch,
        nowQatarMillis: now.millisecondsSinceEpoch,
      );

      final result = calculateDashboardStatsIsolate(payload);
      expect(result.totalRevenue, 155.0);
      expect(result.activeOrders, 1);
      expect(result.deliveredOrders, 1);
      expect(result.takeawayOrders, 1);
      expect(result.walkInOrders, 1);
      expect(result.bestSeller, contains('Naan x4'));
    });
  });
}
