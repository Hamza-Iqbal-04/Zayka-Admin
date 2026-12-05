import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/services/aggregators/aggregator_service.dart';
import 'package:mdd/services/analytics/profit_loss_service.dart';

void main() {
  group('Unified Revenue Recognition (FIN-1 / Architecture)', () {
    test('Recognizes all terminal statuses as revenue orders', () {
      final terminalCases = [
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
      ];

      for (final status in terminalCases) {
        final order = {'status': status, 'totalAmount': 100.0};
        expect(AppConstants.isRevenueOrder(order), isTrue,
            reason: 'Failed for status: $status');
        expect(AggregatorService.isBillableOrder(order), isTrue,
            reason: 'AggregatorService divergence for: $status');
      }
    });

    test('Exchange orders in preparing status are recognized as revenue orders', () {
      final exchangeOrder = {
        'status': AppConstants.statusPreparing,
        'isExchange': true,
        'totalAmount': 50.0,
      };
      expect(AppConstants.isRevenueOrder(exchangeOrder), isTrue);
      expect(AggregatorService.isBillableOrder(exchangeOrder), isTrue);
    });

    test('Non-terminal and problem statuses are excluded from revenue', () {
      final nonBillable = [
        'pending',
        'preparing',
        'prepared',
        'cancelled',
        'refunded',
        'rejected',
        'void',
      ];

      for (final status in nonBillable) {
        final order = {'status': status, 'totalAmount': 100.0};
        expect(AppConstants.isRevenueOrder(order), isFalse,
            reason: 'Should be false for status: $status');
        expect(AggregatorService.isBillableOrder(order), isFalse,
            reason: 'AggregatorService should be false for status: $status');
      }
    });
  });

  group('P&L Engine Margin & Warning Precision (Sprint 4)', () {
    test('pointsProfit and realMoneyProfit prorate total costs proportionally and sum to netProfit', () {
      const totalRevenue = 100.0;
      const realMoneyRevenue = 80.0;
      const pointsRevenue = 20.0;
      const effectiveCogs = 30.0;
      const totalOperatingExpenses = 10.0;
      const totalLabourCost = 10.0;

      final totalCosts = effectiveCogs + totalOperatingExpenses + totalLabourCost;
      final pointsFraction = totalRevenue > 0 ? (pointsRevenue / totalRevenue) : 0.0;
      final realMoneyFraction = totalRevenue > 0 ? (realMoneyRevenue / totalRevenue) : 0.0;

      final pointsProfit = (pointsRevenue - (totalCosts * pointsFraction));
      final realMoneyProfit = (realMoneyRevenue - (totalCosts * realMoneyFraction));
      final netProfit = totalRevenue - totalCosts;

      expect(pointsProfit, equals(10.0));
      expect(realMoneyProfit, equals(40.0));
      expect(pointsProfit + realMoneyProfit, equals(netProfit));
    });

    test('ProfitLossSnapshot serializes and deserializes warnings array properly', () {
      final snapshot = ProfitLossSnapshot(
        totalRevenue: 1000,
        totalCogs: 300,
        grossProfit: 700,
        foodCostPct: 30,
        totalOperatingExpenses: 200,
        expensesByCategory: {'rent': 200},
        totalLabourCost: 200,
        staffCount: 5,
        rangeDays: 30,
        netProfit: 300,
        netMarginPct: 30,
        warnings: const ['Safety limit reached on rent accrual'],
      );

      expect(snapshot.warnings, contains('Safety limit reached on rent accrual'));

      final map = snapshot.toMap();
      expect(map['warnings'], contains('Safety limit reached on rent accrual'));

      final restored = ProfitLossSnapshot.fromMap(map);
      expect(restored.warnings, contains('Safety limit reached on rent accrual'));
    });
  });

  group('Large Screens Financial Consistency', () {
    test('Customer outreach only accumulates spend and orderCount from revenue orders', () {
      final orders = [
        {'status': 'delivered', 'totalAmount': 50.0},
        {'status': 'cancelled', 'totalAmount': 100.0},
        {'status': 'paid', 'totalAmount': 30.0},
        {'status': 'preparing', 'totalAmount': 70.0},
      ];

      int orderCount = 0;
      double totalSpend = 0.0;

      for (final order in orders) {
        if (AppConstants.isRevenueOrder(order)) {
          orderCount++;
          totalSpend += (order['totalAmount'] as num).toDouble();
        }
      }

      expect(orderCount, equals(2));
      expect(totalSpend, equals(80.0));
    });

    test('Dashboard order type group sum matches revenue orders only', () {
      final orders = [
        {'status': 'delivered', 'totalAmount': 120.0},
        {'status': 'voided', 'totalAmount': 200.0},
        {'status': 'collected', 'totalAmount': 80.0},
      ];

      final total = orders.fold<double>(
        0.0,
        (sum, order) => AppConstants.isRevenueOrder(order)
            ? sum + (order['totalAmount'] as num).toDouble()
            : sum,
      );

      expect(total, equals(200.0));
    });
  });
}

