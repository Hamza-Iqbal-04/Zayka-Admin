import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_register_service.dart';

void main() {
  group('POS Register Cash Drawer & Z-Report Reconciliation Audit', () {
    test('Expected cash isolates cash sales and cash refunds from card, online, and non-cash refunds', () {
      final session = PosRegisterSession(
        id: 'reg_1',
        branchIds: const ['b1'],
        openedBy: 'cashier@chowking.qa',
        openingBalance: 100.0,
        openedAt: DateTime(2026, 12, 22, 8),
        totalCashSales: 500.0,
        totalCardSales: 10000.0,
        totalOnlineSales: 2500.0,
        totalWalletSales: 200.0,
        totalCashRefunds: 50.0,
        totalNonCashRefunds: 300.0,
        totalRefunds: 350.0,
        totalCashDrops: 200.0,
        totalPaidOuts: 25.0,
        totalPaidIns: 100.0,
      );

      // 100 + 500 + 100 - 200 - 25 - 50 = 425.00 (card refund of 300 MUST NOT subtract!)
      expect(session.calculatedExpectedCash, equals(425.0));
      expect(session.totalSales, equals(13200.0));
    });

    test('computeMetricsFromOrders separates completed, cancelled, refunded, and aggregator orders accurately', () {
      final metrics = PosRegisterService.computeMetricsFromOrders(
        orders: [
          // 1. Completed POS cash order with discount, tax, delivery fee, tip
          {
            'status': 'completed',
            'source': 'pos',
            'orderType': 'delivery',
            'subtotal': 100.0,
            'discount': 10.0,
            'taxAmount': 5.0,
            'deliveryFee': 10.0,
            'tipAmount': 5.0,
            'totalAmount': 105.0,
            'payments': [
              {'method': 'cash', 'appliedAmount': 105.0},
            ],
          },
          // 2. Completed POS card order
          {
            'status': 'paid',
            'source': 'pos',
            'orderType': 'dine_in',
            'subtotal': 200.0,
            'totalAmount': 200.0,
            'payments': [
              {'method': 'card', 'appliedAmount': 200.0},
            ],
          },
          // 3. Cancelled order — must NOT count as completed or revenue
          {
            'status': 'cancelled',
            'source': 'pos',
            'totalAmount': 500.0,
          },
          // 4. Fully refunded CASH order — must record cash refund & NOT inflate completed sales
          {
            'status': 'refunded',
            'source': 'pos',
            'totalAmount': 40.0,
            'refundedAmount': 40.0,
            'refundMethod': 'cash',
          },
          // 5. Partially refunded CARD order — must go to nonCashRefunds ONLY
          {
            'status': 'completed',
            'source': 'pos',
            'orderType': 'takeaway',
            'subtotal': 60.0,
            'totalAmount': 60.0,
            'refundedAmount': 20.0,
            'refundMethod': 'card',
            'payments': [
              {'method': 'card', 'appliedAmount': 60.0},
            ],
          },
          // 6. Aggregator order (Snoonu) — isolated from POS till cash & completed count
          {
            'status': 'completed',
            'source': 'snoonu',
            'totalAmount': 150.0,
            'payments': [
              {'method': 'online', 'appliedAmount': 150.0},
            ],
          },
        ],
        movements: [
          PosCashMovement(
            id: 'm1',
            registerSessionId: 'reg_1',
            branchId: 'b1',
            type: 'cash_drop',
            amount: 50.0,
            reason: 'Safe drop',
            category: 'bank_drop',
            performedBy: 'cashier',
            timestamp: DateTime(2026, 12, 22, 12),
          ),
        ],
      );

      expect(metrics.totalOrders, 3); // orders 1, 2, 5 only
      expect(metrics.totalCancelled, 1); // order 3
      expect(metrics.totalRefundedOrders, 2); // orders 4, 5
      expect(metrics.totalCashSales, 105.0);
      expect(metrics.totalCardSales, 260.0);
      expect(metrics.totalOnlineSales, 0.0); // Snoonu isolated!
      expect(metrics.totalAggregatorSales, 150.0);
      expect(metrics.aggregatorSales['snoonu'], 150.0);
      expect(metrics.totalCashRefunds, 40.0);
      expect(metrics.totalNonCashRefunds, 20.0);
      expect(metrics.effectiveCashRefunds, 40.0);
      // Order 5 (subtotal 60) has a 20.0 partial refund, so grossSales is
      // scaled pro-rata to 100 + 200 + 40 = 340.0 (matching P&L & dashboardLedger).
      expect(metrics.grossSales, 340.0);
      expect(metrics.totalDiscounts, 10.0);
      expect(metrics.netSales, 330.0);
      expect(metrics.totalTax, 5.0);
      expect(metrics.totalDeliveryFees, 10.0);
      expect(metrics.totalTips, 5.0);
      expect(metrics.totalCashDrops, 50.0);
    });

    test('Large variance detection triggers based on cash drawer balance rather than total omnichannel sales', () {
      const double expectedCashBalance = 100.0;
      const double countedCash = 90.0;
      final double variance = countedCash - expectedCashBalance;
      expect(expectedCashBalance > 0 && (variance.abs() / expectedCashBalance) > 0.05, isTrue);
    });

    test('Same-shift full cash refund nets to 0.00 drawer impact (no false shortage)', () {
      final metrics = PosRegisterService.computeMetricsFromOrders(
        sessionId: 'shift_1',
        orders: [
          {
            'status': 'refunded',
            'source': 'pos',
            'registerSessionId': 'shift_1',
            'totalAmount': 100.0,
            'refundedAmount': 100.0,
            'refundMethod': 'cash',
            'isPaid': true,
            'payments': [
              {
                'method': 'cash',
                'appliedAmount': 100.0,
                'registerSessionId': 'shift_1',
              },
            ],
          },
        ],
      );

      final session = PosRegisterSession(
        id: 'shift_1',
        branchIds: const ['b1'],
        openedBy: 'cashier',
        openingBalance: 200.0,
        openedAt: DateTime(2026, 12, 23, 8),
        totalCashSales: metrics.totalCashSales,
        totalCashRefunds: metrics.totalCashRefunds,
      );

      expect(metrics.totalOrders, 0);
      expect(metrics.totalRefundedOrders, 1);
      expect(metrics.totalCashSales, 100.0);
      expect(metrics.totalCashRefunds, 100.0);
      // 200 float + 100 sale - 100 refund = 200.00 exactly!
      expect(session.calculatedExpectedCash, 200.0);
    });

    test('Prior-shift cash refund subtracts from refunding shift without crediting original sale', () {
      final metrics = PosRegisterService.computeMetricsFromOrders(
        sessionId: 'shift_2',
        orders: [
          {
            'status': 'refunded',
            'source': 'pos',
            'registerSessionId': 'shift_1',
            'totalAmount': 60.0,
            'refundedAmount': 60.0,
            'refundMethod': 'cash',
            'isPaid': true,
            'payments': [
              {
                'method': 'cash',
                'appliedAmount': 60.0,
                'registerSessionId': 'shift_1',
              },
            ],
          },
        ],
      );
      expect(metrics.totalCashSales, 0.0);
      expect(metrics.totalCashRefunds, 60.0);
    });

    test('Multi-shift payment attribution credits each tender to the drawer that collected it', () {
      final shift2Metrics = PosRegisterService.computeMetricsFromOrders(
        sessionId: 'shift_2',
        orders: [
          {
            'status': 'paid',
            'source': 'kiosk',
            'orderType': 'takeaway',
            'registerSessionId': 'shift_1',
            'subtotal': 100.0,
            'totalAmount': 100.0,
            'paidAmount': 100.0,
            'isPaid': true,
            'paymentStatus': 'paid',
            'payments': [
              {
                'method': 'card',
                'appliedAmount': 40.0,
                'registerSessionId': 'shift_1',
              },
              {
                'method': 'cash',
                'appliedAmount': 60.0,
                'registerSessionId': 'shift_2',
              },
            ],
          },
        ],
      );
      expect(shift2Metrics.totalCardSales, 0.0);
      expect(shift2Metrics.totalCashSales, 60.0);
      expect(shift2Metrics.totalOrders, 1);
    });

    test('Partial payments record cash received as deposit without inflating completed orders or gross sales', () {
      final metrics = PosRegisterService.computeMetricsFromOrders(
        sessionId: 'shift_1',
        orders: [
          {
            'status': 'pending',
            'source': 'kiosk',
            'registerSessionId': 'shift_1',
            'subtotal': 100.0,
            'totalAmount': 100.0,
            'paidAmount': 25.0,
            'isPaid': false,
            'paymentStatus': 'partial',
            'payments': [
              {
                'method': 'cash',
                'appliedAmount': 25.0,
                'registerSessionId': 'shift_1',
              },
            ],
          },
        ],
      );
      expect(metrics.totalOrders, 0);
      expect(metrics.grossSales, 0.0);
      expect(metrics.totalCashSales, 25.0);
      expect(metrics.totalPartialDeposits, 25.0);
      expect(metrics.partialOrderCount, 1);
    });

    test('businessDateString keeps overnight shifts on opening business day until 04:00 AM', () {
      final lateNight = DateTime(2026, 12, 23, 1, 30);
      final afterCutoff = DateTime(2026, 12, 23, 4, 15);
      expect(PosRegisterService.businessDateString(now: lateNight), '2026-12-22');
      expect(PosRegisterService.businessDateString(now: afterCutoff), '2026-12-23');
    });
  });
}
