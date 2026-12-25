import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/expense_model.dart';
import 'package:mdd/services/analytics/financial_statement_service.dart';
import 'package:mdd/services/analytics/profit_loss_service.dart';

// ignore_for_file: subtype_of_sealed_class, unnecessary_no_such_method

class _MinimalFakeFirestore implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('ProfitLossService remediation helpers', () {
    test('nextExpenseOccurrence clamps month-end and leap years', () {
      // Non-leap year: Jan 31 + 1m -> Feb 28 (NOT Mar 3)
      final feb2025 = ProfitLossService.nextExpenseOccurrence(
        DateTime(2025, 1, 31),
        ExpenseFrequency.monthly,
        anchorDay: 31,
      );
      expect(feb2025, DateTime(2025, 2, 28));

      // Preserves anchorDay on subsequent month: Feb 28 (anchor 31) + 1m -> Mar 31
      final mar2025 = ProfitLossService.nextExpenseOccurrence(
        feb2025,
        ExpenseFrequency.monthly,
        anchorDay: 31,
      );
      expect(mar2025, DateTime(2025, 3, 31));

      // Leap year: Jan 31, 2024 + 1m -> Feb 29, 2024
      final feb2024 = ProfitLossService.nextExpenseOccurrence(
        DateTime(2024, 1, 31),
        ExpenseFrequency.monthly,
        anchorDay: 31,
      );
      expect(feb2024, DateTime(2024, 2, 29));

      // Quarterly: Nov 30 + 3m -> Feb 28 (non-leap)
      final qNext = ProfitLossService.nextExpenseOccurrence(
        DateTime(2024, 11, 30),
        ExpenseFrequency.quarterly,
        anchorDay: 30,
      );
      expect(qNext, DateTime(2025, 2, 28));

      // Yearly: Feb 29, 2024 + 1y -> Feb 28, 2025
      final yNext = ProfitLossService.nextExpenseOccurrence(
        DateTime(2024, 2, 29),
        ExpenseFrequency.yearly,
        anchorDay: 29,
      );
      expect(yNext, DateTime(2025, 2, 28));
    });

    test('calculateRangeDays is DST-safe via UTC', () {
      // Spans typical US spring-forward DST date (Mar 9, 2025)
      final days = ProfitLossService.calculateRangeDays(
        DateTime(2025, 3, 8),
        DateTime(2025, 3, 10),
      );
      expect(days, 3);
    });

    test('isPointsOrLoyaltyMethod excludes prepaid cash/company wallets', () {
      expect(ProfitLossService.isPointsOrLoyaltyMethod('wallet_points'), isTrue);
      expect(ProfitLossService.isPointsOrLoyaltyMethod('loyalty'), isTrue);
      expect(ProfitLossService.isPointsOrLoyaltyMethod('points'), isTrue);
      expect(ProfitLossService.isPointsOrLoyaltyMethod('reward_points'), isTrue);
      expect(ProfitLossService.isPointsOrLoyaltyMethod('wallet'), isFalse);
      expect(ProfitLossService.isPointsOrLoyaltyMethod('cash_wallet'), isFalse);
      expect(ProfitLossService.isPointsOrLoyaltyMethod('company_wallet'), isFalse);
      expect(ProfitLossService.isPointsOrLoyaltyMethod('cash'), isFalse);
      expect(ProfitLossService.isPointsOrLoyaltyMethod('card'), isFalse);
    });

    test('ProfitLossSnapshot category labels include aggregator keys', () {
      expect(
        ProfitLossService.categoryLabel('aggregator_commission'),
        'Aggregator Deductions',
      );
      expect(
        ProfitLossService.categoryLabel('aggregator_own_rider'),
        'Own Rider Delivery Cost',
      );
    });

    test('computeOrderRevenueBreakdown handles deliveryFee, exclusive tax, tips, fallbacks, and ex-tax refunds', () {
      // Delivery fee must NOT be misclassified as exclusive tax or tip
      final deliveryOnly = ProfitLossService.computeOrderRevenueBreakdown({
        'subtotal': 100.0,
        'deliveryFee': 15.0,
        'exclusiveTaxAmount': 5.0,
        'tipAmount': 10.0,
        'finalTotal': 115.0,
      });
      expect(deliveryOnly.rawAmt, 115.0);
      expect(deliveryOnly.taxStripped, 0.0);
      expect(deliveryOnly.tipStripped, 0.0);
      expect(deliveryOnly.netRevenue, 115.0);
      expect(deliveryOnly.netTax, 0.0);

      // Exclusive tax + tip actually included in netTotal
      final exclAndTip = ProfitLossService.computeOrderRevenueBreakdown({
        'subtotal': 100.0,
        'deliveryFee': 10.0,
        'exclusiveTaxAmount': 5.0,
        'tipAmount': 10.0,
        'netTotal': 125.0,
      });
      expect(exclAndTip.taxStripped, 5.0);
      expect(exclAndTip.tipStripped, 10.0);
      expect(exclAndTip.netRevenue, 110.0);
      expect(exclAndTip.netTax, 5.0);

      // Inclusive tax does not suppress tip stripping when tip is above subtotal
      final inclAndTip = ProfitLossService.computeOrderRevenueBreakdown({
        'subtotal': 100.0,
        'inclusiveTaxAmount': 5.0,
        'tipAmount': 10.0,
        'total': 110.0,
      });
      expect(inclAndTip.taxStripped, 5.0);
      expect(inclAndTip.tipStripped, 10.0);
      expect(inclAndTip.netRevenue, 95.0);

      // Partial/full refund computes ex-tax refund so grossSales never inflates by refunded tax
      final partialRefund = ProfitLossService.computeOrderRevenueBreakdown({
        'subtotal': 100.0,
        'exclusiveTaxAmount': 10.0,
        'totalAmount': 110.0,
        'refundAmount': 55.0,
      });
      expect(partialRefund.netRevenue, closeTo(50.0, 0.001));
      expect(partialRefund.refundExTax, closeTo(50.0, 0.001));
      expect(partialRefund.netTax, closeTo(5.0, 0.001));

      final fullRefund = ProfitLossService.computeOrderRevenueBreakdown({
        'subtotal': 100.0,
        'exclusiveTaxAmount': 10.0,
        'totalAmount': 110.0,
        'refundAmount': 110.0,
      });
      expect(fullRefund.netRevenue, 0.0);
      expect(fullRefund.refundExTax, closeTo(100.0, 0.001));
      expect(fullRefund.netTax, 0.0);

      // Legacy order without subtotal does not strip exclusive tax if total cannot cover delivery + tax
      final legacySmall = ProfitLossService.computeOrderRevenueBreakdown({
        'deliveryFee': 50.0,
        'exclusiveTaxAmount': 10.0,
        'totalAmount': 55.0,
      });
      expect(legacySmall.taxStripped, 0.0);
      expect(legacySmall.netTax, 0.0);
      expect(legacySmall.netRevenue, 55.0);

      // Explicit taxIncludedInTotal: false prevents stripping even without subtotal
      final legacyExcluded = ProfitLossService.computeOrderRevenueBreakdown({
        'exclusiveTaxAmount': 10.0,
        'taxIncludedInTotal': false,
        'totalAmount': 100.0,
      });
      expect(legacyExcluded.taxStripped, 0.0);
      expect(legacyExcluded.netTax, 0.0);
    });
  });

  group('FinancialStatementService remediation helpers', () {
    test('nextExpenseOccurrence clamps month-end identically', () {
      expect(
        FinancialStatementService.nextExpenseOccurrence(
          DateTime(2025, 1, 31),
          ExpenseFrequency.monthly,
          anchorDay: 31,
        ),
        DateTime(2025, 2, 28),
      );
      expect(
        FinancialStatementService.nextExpenseOccurrence(
          DateTime(2024, 1, 31),
          ExpenseFrequency.monthly,
          anchorDay: 31,
        ),
        DateTime(2024, 2, 29),
      );
      expect(
        FinancialStatementService.nextExpenseOccurrence(
          DateTime(2024, 2, 29),
          ExpenseFrequency.yearly,
        ),
        DateTime(2025, 2, 28),
      );
    });

    test('safeDoubleValue and roundMoneyValue guard NaN/Infinity/-0.0', () {
      expect(FinancialStatementService.safeDoubleValue(double.nan), 0.0);
      expect(FinancialStatementService.safeDoubleValue(double.infinity), 0.0);
      expect(
        FinancialStatementService.safeDoubleValue(double.negativeInfinity),
        0.0,
      );
      expect(FinancialStatementService.safeDoubleValue(-0.0).isNegative, isFalse);
      expect(FinancialStatementService.safeDoubleValue('1,234.56'), 1234.56);

      expect(FinancialStatementService.roundMoneyValue(double.nan), 0.0);
      expect(FinancialStatementService.roundMoneyValue(double.infinity), 0.0);
      expect(FinancialStatementService.roundMoneyValue(-0.001), 0.0);
      expect(FinancialStatementService.roundMoneyValue(-0.001).isNegative, isFalse);
      expect(FinancialStatementService.roundMoneyValue(12.345), 12.35);
    });

    test('CashFlowStatement and BalanceSheetStatement serialize warnings and ISO asOf', () {
      final fss = FinancialStatementService(firestore: _MinimalFakeFirestore());

      final cf = CashFlowStatement.empty();
      expect(cf.warnings, isEmpty);
      final cfWithWarnings = fss.cashFlowFromMap({
        ...fss.cashFlowToMap(cf),
        'totalOperatingCashInflow': double.nan,
        'warnings': ['Test CF warning'],
      });
      expect(cfWithWarnings.totalOperatingCashInflow, 0.0);
      expect(cfWithWarnings.warnings, ['Test CF warning']);

      final cfDefaultWarnings = fss.cashFlowFromMap({});
      expect(cfDefaultWarnings.warnings, isEmpty);

      final bs = fss.balanceSheetFromMap({
        'asOf': '2026-09-30T23:59:59.000',
        'cashAndCashEquivalents': 250.5,
        'warnings': ['Payroll payable lookup failed'],
      });
      expect(bs.asOf.year, 2026);
      expect(bs.asOf.month, 9);
      expect(bs.asOf.day, 30);
      expect(bs.cashAndCashEquivalents, 250.5);
      expect(bs.warnings, ['Payroll payable lookup failed']);

      final bsRoundTrip = fss.balanceSheetFromMap(fss.balanceSheetToMap(bs));
      expect(bsRoundTrip.warnings, ['Payroll payable lookup failed']);
      expect(bsRoundTrip.cashAndCashEquivalents, 250.5);
    });

    test('expectedRegisterCashFor falls back to totalRefunds when split fields are zero', () {
      expect(
        FinancialStatementService.expectedRegisterCashFor({
          'openingBalance': 100.0,
          'totalCashSales': 50.0,
          'totalRefunds': 20.0,
          'totalCashRefunds': 0.0,
          'totalNonCashRefunds': 0.0,
        }),
        130.0,
      );

      // When non-cash refund is populated, do NOT subtract legacy totalRefunds from cash drawer
      expect(
        FinancialStatementService.expectedRegisterCashFor({
          'openingBalance': 100.0,
          'totalCashSales': 50.0,
          'totalRefunds': 20.0,
          'totalCashRefunds': 0.0,
          'totalNonCashRefunds': 20.0,
        }),
        150.0,
      );
    });

    test('payrollExpenseBelongsToMonth prefers tags and startDate over lastPaidDate', () {
      final decPayrollPaidJan = ExpenseModel(
        id: 'payroll_dec',
        title: 'December Payroll',
        category: ExpenseCategory.salaries,
        frequency: ExpenseFrequency.oneTime,
        amount: 5000.0,
        status: ExpenseStatus.completed,
        startDate: DateTime(2026, 12, 1),
        lastPaidDate: DateTime(2027, 1, 5),
        branchIds: const ['b1'],
        createdBy: 'admin',
        createdByName: 'Admin',
        createdAt: DateTime(2026, 12, 1),
        updatedAt: DateTime(2027, 1, 5),
        tags: const ['payroll'],
        isRecurring: false,
      );
      expect(
        FinancialStatementService.payrollExpenseBelongsToMonth(
          decPayrollPaidJan,
          '2027-01',
          DateTime(2027, 1, 1),
        ),
        isFalse,
      );
      expect(
        FinancialStatementService.payrollExpenseBelongsToMonth(
          decPayrollPaidJan,
          '2026-12',
          DateTime(2026, 12, 1),
        ),
        isTrue,
      );

      final taggedPayroll = decPayrollPaidJan.copyWith(
        tags: const ['payroll', '2027-01'],
      );
      expect(
        FinancialStatementService.payrollExpenseBelongsToMonth(
          taggedPayroll,
          '2027-01',
          DateTime(2027, 1, 1),
        ),
        isTrue,
      );
    });

    test('isPaidOrderForTest aligns with terminal revenue statuses unless credit/unpaid', () {
      // Completed cash order without paymentStatus or payments[] is paid
      expect(
        FinancialStatementService.isPaidOrderForTest({
          'status': 'completed',
          'paymentMethod': 'cash',
        }),
        isTrue,
      );
      // Credit card order completed without paymentStatus is paid
      expect(
        FinancialStatementService.isPaidOrderForTest({
          'status': 'served',
          'paymentMethod': 'credit card',
        }),
        isTrue,
      );
      // Credit account order without paymentStatus is NOT paid
      expect(
        FinancialStatementService.isPaidOrderForTest({
          'status': 'completed',
          'paymentMethod': 'credit_account',
        }),
        isFalse,
      );
      // Plain credit order without paymentStatus is NOT paid
      expect(
        FinancialStatementService.isPaidOrderForTest({
          'status': 'completed',
          'paymentMethod': 'credit',
        }),
        isFalse,
      );
      // Explicit unpaid paymentStatus stays unpaid even if delivered
      expect(
        FinancialStatementService.isPaidOrderForTest({
          'status': 'delivered',
          'paymentStatus': 'unpaid',
        }),
        isFalse,
      );
    });
  });
}
