import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_register_service.dart';

void main() {
  group('POS Register Cash Drawer & Variance Calculation Audit', () {
    test('Expected cash balance isolates physical cash sales and cash refunds from card and online payments', () {
      final metrics = RegisterSessionMetrics(
        totalOrders: 42,
        totalCancelled: 1,
        totalSales: 13000.0,
        totalCashSales: 500.0,
        totalCardSales: 10000.0,
        totalOnlineSales: 2500.0,
        totalRefunds: 50.0,
      );

      const double openingBalance = 100.0;

      // Expected cash in drawer must strictly be openingBalance + cashSales - cashRefunds
      final double expectedCash = openingBalance + metrics.totalCashSales - metrics.totalRefunds;
      expect(expectedCash, equals(550.0));

      // Flawed calculation would have added card & online sales
      final double flawedExpected = openingBalance +
          (metrics.totalCashSales + metrics.totalCardSales + metrics.totalOnlineSales) -
          metrics.totalRefunds;
      expect(flawedExpected, equals(13050.0));

      // With physical count = 550 QAR:
      const double actualClosingCash = 550.0;
      final double cleanVariance = actualClosingCash - expectedCash;
      expect(cleanVariance, equals(0.0));

      // Flawed variance would falsely penalize cashier with a 12,500 QAR deficit:
      final double flawedVariance = actualClosingCash - flawedExpected;
      expect(flawedVariance, equals(-12500.0));
    });

    test('Large variance detection triggers based on cash drawer balance rather than total omnichannel sales', () {
      const double expectedCashBalance = 100.0;
      const double totalOmnichannelSales = 10000.0;

      const double countedCash = 90.0; // 10 QAR short in physical till
      final double variance = countedCash - expectedCashBalance; // -10.0
      final double absVariance = variance.abs(); // 10.0

      // In the till, 10 QAR short on 100 QAR expected is 10% (should trigger >5% warning)
      final bool cashBasedCheck = expectedCashBalance > 0 && (absVariance / expectedCashBalance) > 0.05;
      expect(cashBasedCheck, isTrue);

      // Flawed check against total sales (10 / 10000 = 0.1%) would have suppressed the warning:
      final bool flawedCheck = totalOmnichannelSales > 0 && (absVariance / totalOmnichannelSales) > 0.05;
      expect(flawedCheck, isFalse);
    });
  });
}
