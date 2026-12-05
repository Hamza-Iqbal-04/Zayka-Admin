import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/analytics/financial_statement_service.dart';

void main() {
  group('CashFlowStatement / BalanceSheetStatement Unit Tests', () {
    test('CashFlowStatement.empty returns zeroed statement', () {
      final empty = CashFlowStatement.empty();
      expect(empty.beginningCashBalance, 0);
      expect(empty.endingCashBalance, 0);
      expect(empty.totalOperatingCashInflow, 0);
      expect(empty.totalOperatingCashOutflow, 0);
      expect(empty.netChangeInCash, 0);
    });

    test('BalanceSheetStatement.empty returns zeroed statement with date', () {
      final now = DateTime.now();
      final empty = BalanceSheetStatement.empty(asOf: now);
      expect(empty.asOf, now);
      expect(empty.totalAssets, 0);
      expect(empty.totalLiabilities, 0);
      expect(empty.totalEquity, 0);
      expect(empty.balanceCheck, 0);
      expect(empty.isBalanced, isTrue);
    });

    test('BalanceSheetStatement checks equality check logic', () {
      final bsBalanced = BalanceSheetStatement(
        asOf: DateTime.now(),
        cashAndCashEquivalents: 1000,
        accountsReceivable: 200,
        aggregatorReceivable: 300,
        inventoryValue: 500,
        otherCurrentAssets: 0,
        totalAssets: 2000,
        accountsPayable: 400,
        supplierPayable: 300,
        payrollPayable: 200,
        accruedExpenses: 100,
        totalLiabilities: 1000,
        currentPeriodNetIncome: 500,
        retainedEarningsEstimate: 500,
        ownerEquity: 500,
        totalEquity: 1000,
        balanceCheck: 0, // Assets - Liabilities - Equity = 2000 - 1000 - 1000 = 0
        openCustomerInvoiceCount: 5,
        openSupplierDocumentCount: 2,
      );
      expect(bsBalanced.isBalanced, isTrue);

      final bsImbalanced = BalanceSheetStatement(
        asOf: DateTime.now(),
        cashAndCashEquivalents: 1000,
        accountsReceivable: 200,
        aggregatorReceivable: 300,
        inventoryValue: 500,
        otherCurrentAssets: 0,
        totalAssets: 2000,
        accountsPayable: 400,
        supplierPayable: 300,
        payrollPayable: 200,
        accruedExpenses: 100,
        totalLiabilities: 1000,
        currentPeriodNetIncome: 500,
        retainedEarningsEstimate: 500,
        ownerEquity: 500,
        totalEquity: 1000,
        balanceCheck: 10.0, // Non-zero indicates imbalanced
        openCustomerInvoiceCount: 5,
        openSupplierDocumentCount: 2,
      );
      expect(bsImbalanced.isBalanced, isFalse);
    });
  });
}
