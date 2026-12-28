import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/expense_model.dart';
import 'package:mdd/Widgets/OrderService.dart';
import 'package:mdd/Widgets/TimeUtils.dart';
import 'package:mdd/services/analytics/ledger_service.dart';
import 'package:mdd/services/expenses/expense_service.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_register_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  TimeUtils.initialize();

  group('Operating-day cutoff (06:00 AM QAT)', () {
    test('02:30 AM QAT belongs to previous operating day', () {
      final dt = TimeUtils.restaurantDateTime(2026, 12, 28, 2, 30);
      final opStart = TimeUtils.operatingDayStart(dt);
      expect(opStart.year, 2026);
      expect(opStart.month, 12);
      expect(opStart.day, 27);
      expect(opStart.hour, 6);
    });

    test('calendar date range spans 06:00 to next day 06:00 exclusive', () {
      final d = TimeUtils.restaurantDateTime(2026, 12, 28, 12, 0);
      final start = TimeUtils.operatingDayStartForCalendarDate(d);
      final endExcl = TimeUtils.operatingDayEndExclusiveForCalendarDate(d);
      expect(start.hour, 6);
      expect(endExcl.difference(start), const Duration(hours: 24));
    });
  });

  group('PosOrderLifecycle.outstandingAmount', () {
    test('never masks partial payment balance when status is paid', () {
      expect(
        PosOrderLifecycle.outstandingAmount({
          'status': 'paid',
          'totalAmount': 100.0,
          'paidAmount': 40.0,
        }),
        60.0,
      );
    });

    test('overrides stale explicit balanceDue with total - paid', () {
      expect(
        PosOrderLifecycle.outstandingAmount({
          'status': 'preparing',
          'balanceDue': 12.75,
          'grandTotal': 80.0,
          'paidAmount': 10.0,
        }),
        70.0,
      );
    });
  });

  group('PosRegisterService.computeMetricsFromOrders', () {
    test('cross-shift order paid & refunded in S1 nets to 0 cash impact', () {
      final m = PosRegisterService.computeMetricsFromOrders(
        sessionId: 'S1',
        sessionOpenedAt: DateTime(2026, 12, 28, 8, 0),
        orders: [
          {
            'id': 'o1',
            'registerSessionId': 'S0',
            'paymentRegisterSessionIds': ['S1'],
            'status': 'refunded',
            'paymentStatus': 'refunded',
            'totalAmount': 50.0,
            'paidAmount': 50.0,
            'refundedAmount': 50.0,
            'payments': [
              {
                'method': 'cash',
                'amount': 50.0,
                'appliedAmount': 50.0,
                'status': 'refunded',
                'registerSessionId': 'S1',
              },
            ],
          },
        ],
        movements: const [],
      );

      expect(m.totalCashSales, 50.0);
      expect(m.totalCashRefunds, 50.0);
      expect(m.totalCashSales - m.effectiveCashRefunds, 0.0);
      expect(m.netSales, 0.0);
    });

    test('split order marked refunded reconstructs exact cash share', () {
      final m = PosRegisterService.computeMetricsFromOrders(
        sessionId: 'S1',
        sessionOpenedAt: DateTime(2026, 12, 28, 8, 0),
        orders: [
          {
            'id': 'o2',
            'registerSessionId': 'S1',
            'status': 'refunded',
            'paymentStatus': 'refunded',
            'totalAmount': 100.0,
            'paidAmount': 100.0,
            'refundedAmount': 100.0,
            'paymentMethod': 'split',
            'payments': [
              {
                'method': 'split',
                'status': 'refunded',
                'registerSessionId': 'S1',
                'splits': [
                  {
                    'method': 'cash',
                    'amount': 20.0,
                    'appliedAmount': 20.0,
                    'status': 'refunded',
                    'registerSessionId': 'S1',
                  },
                  {
                    'method': 'card',
                    'amount': 80.0,
                    'appliedAmount': 80.0,
                    'status': 'refunded',
                    'registerSessionId': 'S1',
                  },
                ],
              },
            ],
          },
        ],
        movements: const [],
      );

      expect(m.totalCashRefunds, 20.0);
      expect(m.totalNonCashRefunds, 80.0);
      expect(m.netSales, 0.0);
    });

    test('caps fallback refund at paidAmount when partially paid', () {
      final m = PosRegisterService.computeMetricsFromOrders(
        sessionId: 'S1',
        orders: [
          {
            'id': 'o3',
            'registerSessionId': 'S1',
            'status': 'refunded',
            'paymentStatus': 'refunded',
            'paymentMethod': 'cash',
            'totalAmount': 100.0,
            'paidAmount': 40.0,
          },
        ],
        movements: const [],
      );
      expect(m.totalCashRefunds, 40.0);
    });

    test('strips inclusive tax and scales partial refunds pro-rata', () {
      final m = PosRegisterService.computeMetricsFromOrders(
        sessionId: 'S1',
        orders: [
          {
            'id': 'o4',
            'registerSessionId': 'S1',
            'status': 'paid',
            'isPaid': true,
            'paymentStatus': 'paid',
            'paymentMethod': 'cash',
            'subtotal': 105.0,
            'inclusiveTaxAmount': 5.0,
            'taxAmount': 5.0,
            'totalAmount': 105.0,
          },
          {
            'id': 'o5',
            'registerSessionId': 'S1',
            'status': 'paid',
            'isPaid': true,
            'paymentStatus': 'paid',
            'paymentMethod': 'cash',
            'subtotal': 100.0,
            'totalAmount': 100.0,
            'refundedAmount': 20.0,
          },
        ],
        movements: const [],
      );

      expect(m.grossSales, closeTo(180.0, 0.01));
      expect(m.netSales, closeTo(180.0, 0.01));
      expect(m.totalInclusiveTax, closeTo(5.0, 0.01));
    });

    test('excludes partial deposits from averageTicket and handles legacy status:paid', () {
      final m = PosRegisterService.computeMetricsFromOrders(
        sessionId: 'S1',
        orders: [
          {
            'id': 'o6',
            'registerSessionId': 'S1',
            'status': 'paid',
            'paymentMethod': 'cash',
            'totalAmount': 100.0,
          },
          {
            'id': 'o7',
            'registerSessionId': 'S1',
            'status': 'preparing',
            'paymentStatus': 'partial',
            'totalAmount': 200.0,
            'paidAmount': 50.0,
            'payments': [
              {
                'method': 'cash',
                'amount': 50.0,
                'appliedAmount': 50.0,
                'registerSessionId': 'S1',
              },
            ],
          },
        ],
        movements: const [],
      );

      expect(m.totalOrders, 1);
      expect(m.totalCashSales, 150.0);
      expect(m.totalPartialDeposits, 50.0);
      expect(m.averageTicket, 100.0);
    });
  });

  group('LedgerSummary.fromEntries', () {
    test('ignores isDebit full-refund audit rows when summing revenue', () {
      final summary = LedgerSummary.fromEntries([
        LedgerEntry(
          id: 'sales_1',
          timestamp: DateTime(2026, 12, 28),
          type: LedgerEntryType.sales,
          title: 'Order #1',
          description: '',
          amount: 200.0,
          isDebit: false,
          sourceCollection: 'Orders',
          sourceDocId: '1',
          status: 'paid',
        ),
        LedgerEntry(
          id: 'refund_2',
          timestamp: DateTime(2026, 12, 28),
          type: LedgerEntryType.sales,
          title: 'Refund #2',
          description: '',
          amount: 100.0,
          isDebit: true,
          sourceCollection: 'Orders',
          sourceDocId: '2',
          status: 'refunded',
        ),
      ]);

      expect(summary.totalRevenue, 200.0);
      expect(summary.netCashFlow, 200.0);
    });
  });

  group('ExpenseService.calculateSpentOrDue', () {
    test('does not double-count late payment on recurring monthly rent', () {
      final rent = ExpenseModel(
        id: 'rent_1',
        title: 'Store Rent',
        category: ExpenseCategory.rent,
        amount: 10000.0,
        startDate: DateTime(2026, 1, 1),
        isRecurring: true,
        frequency: ExpenseFrequency.monthly,
        status: ExpenseStatus.active,
        branchIds: const ['b1'],
        createdBy: 'admin_1',
        createdByName: 'Admin',
        createdAt: DateTime(2026, 1, 1),
        paymentHistory: [
          ExpensePayment(
            id: 'p1',
            amount: 10000.0,
            paidAt: DateTime(2026, 2, 1),
            paidBy: 'admin_1',
            paidByName: 'Admin',
            paymentMethod: 'bank_transfer',
          ),
        ],
      );

      expect(
        ExpenseService.calculateSpentOrDue(
          rent,
          DateTime(2026, 2, 1),
          DateTime(2026, 2, 28, 23, 59, 59),
          const ['b1'],
        ),
        10000.0,
      );
      expect(
        ExpenseService.calculateSpentOrDue(
          rent,
          DateTime(2026, 1, 1),
          DateTime(2026, 2, 28, 23, 59, 59),
          const ['b1'],
        ),
        20000.0,
      );
    });
  });

  group('OrderService.orderRevenueAmount', () {
    test('supports netTotal, rejects negative values, and subtracts refunds', () {
      expect(
        OrderService.orderRevenueAmount({
          'netTotal': 120.0,
          'refundAmount': 20.0,
        }),
        100.0,
      );
      expect(
        OrderService.orderRevenueAmount({
          'totalAmount': -50.0,
          'grandTotal': 80.0,
          'refundedAmount': 15.0,
        }),
        65.0,
      );
    });
  });
}
