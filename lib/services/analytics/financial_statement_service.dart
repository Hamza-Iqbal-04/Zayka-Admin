import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Models/IngredientModel.dart';
import '../../Models/expense_model.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../aggregators/aggregator_service.dart';
import '../expenses/expense_service.dart';
import 'profit_loss_service.dart';

class FinancialStatementSnapshot {
  final ProfitLossSnapshot incomeStatement;
  final CashFlowStatement cashFlow;
  final BalanceSheetStatement balanceSheet;
  final String? errorMessage;

  const FinancialStatementSnapshot({
    required this.incomeStatement,
    required this.cashFlow,
    required this.balanceSheet,
    this.errorMessage,
  });

  bool get hasError => errorMessage != null;

  factory FinancialStatementSnapshot.empty({String? errorMessage}) {
    final cashFlow = CashFlowStatement.empty();
    return FinancialStatementSnapshot(
      incomeStatement: ProfitLossSnapshot.empty(errorMessage: errorMessage),
      cashFlow: cashFlow,
      balanceSheet: BalanceSheetStatement.empty(),
      errorMessage: errorMessage,
    );
  }
}

class CashFlowStatement {
  final double beginningCashBalance;
  final double cashCollections;
  final double cardCollections;
  final double onlineCollections;
  final double walletCollections;
  final double aggregatorCollections;
  final double otherCollections;
  final double totalOperatingCashInflow;
  final double paidOperatingExpenses;
  final double paidSupplierPurchases;
  final double paidPayroll;
  final double totalOperatingCashOutflow;
  final double netCashFromOperations;
  final double netCashFromInvesting;
  final double netCashFromFinancing;
  final double netChangeInCash;
  final double endingCashBalance;
  final double registerCashBalance;
  final double registerVariance;
  final double aggregatorDeductionsWithheld;
  final double aggregatorReceivableCreated;
  final int cashCollectionOrderCount;
  final int expensePaymentCount;
  final double reconciliationDiscrepancy;

  const CashFlowStatement({
    required this.beginningCashBalance,
    required this.cashCollections,
    required this.cardCollections,
    required this.onlineCollections,
    required this.walletCollections,
    required this.aggregatorCollections,
    required this.otherCollections,
    required this.totalOperatingCashInflow,
    required this.paidOperatingExpenses,
    required this.paidSupplierPurchases,
    required this.paidPayroll,
    required this.totalOperatingCashOutflow,
    required this.netCashFromOperations,
    required this.netCashFromInvesting,
    required this.netCashFromFinancing,
    required this.netChangeInCash,
    required this.endingCashBalance,
    required this.registerCashBalance,
    required this.registerVariance,
    required this.aggregatorDeductionsWithheld,
    required this.aggregatorReceivableCreated,
    required this.cashCollectionOrderCount,
    required this.expensePaymentCount,
    this.reconciliationDiscrepancy = 0,
  });

  factory CashFlowStatement.empty() => const CashFlowStatement(
        beginningCashBalance: 0,
        cashCollections: 0,
        cardCollections: 0,
        onlineCollections: 0,
        walletCollections: 0,
        aggregatorCollections: 0,
        otherCollections: 0,
        totalOperatingCashInflow: 0,
        paidOperatingExpenses: 0,
        paidSupplierPurchases: 0,
        paidPayroll: 0,
        totalOperatingCashOutflow: 0,
        netCashFromOperations: 0,
        netCashFromInvesting: 0,
        netCashFromFinancing: 0,
        netChangeInCash: 0,
        endingCashBalance: 0,
        registerCashBalance: 0,
        registerVariance: 0,
        aggregatorDeductionsWithheld: 0,
        aggregatorReceivableCreated: 0,
        cashCollectionOrderCount: 0,
        expensePaymentCount: 0,
        reconciliationDiscrepancy: 0,
      );
}

class BalanceSheetStatement {
  final DateTime asOf;
  final double cashAndCashEquivalents;
  final double accountsReceivable;
  final double aggregatorReceivable;
  final double inventoryValue;
  final double otherCurrentAssets;
  final double totalAssets;
  final double accountsPayable;
  final double supplierPayable;
  final double payrollPayable;
  final double accruedExpenses;
  final double totalLiabilities;
  final double currentPeriodNetIncome;
  final double retainedEarningsEstimate;
  final double ownerEquity;
  final double totalEquity;
  final double balanceCheck;
  final int openCustomerInvoiceCount;
  final int openSupplierDocumentCount;

  const BalanceSheetStatement({
    required this.asOf,
    required this.cashAndCashEquivalents,
    required this.accountsReceivable,
    required this.aggregatorReceivable,
    required this.inventoryValue,
    required this.otherCurrentAssets,
    required this.totalAssets,
    required this.accountsPayable,
    required this.supplierPayable,
    required this.payrollPayable,
    required this.accruedExpenses,
    required this.totalLiabilities,
    required this.currentPeriodNetIncome,
    required this.retainedEarningsEstimate,
    required this.ownerEquity,
    required this.totalEquity,
    required this.balanceCheck,
    required this.openCustomerInvoiceCount,
    required this.openSupplierDocumentCount,
  });

  factory BalanceSheetStatement.empty({DateTime? asOf}) {
    final date = asOf ?? DateTime.now();
    return BalanceSheetStatement(
      asOf: date,
      cashAndCashEquivalents: 0,
      accountsReceivable: 0,
      aggregatorReceivable: 0,
      inventoryValue: 0,
      otherCurrentAssets: 0,
      totalAssets: 0,
      accountsPayable: 0,
      supplierPayable: 0,
      payrollPayable: 0,
      accruedExpenses: 0,
      totalLiabilities: 0,
      currentPeriodNetIncome: 0,
      retainedEarningsEstimate: 0,
      ownerEquity: 0,
      totalEquity: 0,
      balanceCheck: 0,
      openCustomerInvoiceCount: 0,
      openSupplierDocumentCount: 0,
    );
  }

  bool get isBalanced => balanceCheck.abs() < 0.01;
}

class _PaymentBreakdown {
  double cash = 0;
  double card = 0;
  double online = 0;
  double wallet = 0;
  double aggregator = 0;
  double other = 0;

  double get total => cash + card + online + wallet + aggregator + other;
}

class FinancialStatementService {
  final FirebaseFirestore _db;

  FinancialStatementService({FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  Future<FinancialStatementSnapshot> getStatementSnapshot(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    try {
      if (end.isBefore(start)) return FinancialStatementSnapshot.empty();

      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
      final startOfDay = TimeUtils.startOfRestaurantDay(start);
      final endOfDay = TimeUtils.endOfRestaurantDay(end);

      final isFullMonth = _isFullCalendarMonth(startOfDay, endOfDay);
      final now = DateTime.now();
      final isCompleted = isFullMonth &&
          (endOfDay.year < now.year ||
              (endOfDay.year == now.year && endOfDay.month < now.month));

      final cacheId = _cacheKey(normalizedBranchIds, startOfDay.year, startOfDay.month);
      final cacheRef = _db.collection('financial_statement_cache').doc(cacheId);

      if (isCompleted) {
        try {
          final cacheSnap = await cacheRef.get();
          if (cacheSnap.exists) {
            final data = cacheSnap.data()!;
            final inc = data['incomeStatement'];
            final cf = data['cashFlow'];
            final bs = data['balanceSheet'];
            if (inc is Map && cf is Map && bs is Map) {
              return FinancialStatementSnapshot(
                incomeStatement: ProfitLossSnapshot.fromMap(
                    Map<String, dynamic>.from(inc)),
                cashFlow: cashFlowFromMap(Map<String, dynamic>.from(cf)),
                balanceSheet:
                    balanceSheetFromMap(Map<String, dynamic>.from(bs)),
              );
            }
          }
        } catch (e) {
          debugPrint('FinancialStatementService cache read skipped: $e');
        }
      }

      final results = await Future.wait([
        AggregatorService().getConfigsOnce(),
        ProfitLossService().getPnLSnapshot(
          normalizedBranchIds,
          startOfDay,
          endOfDay,
        ),
        _fetchOrdersForRange(
          normalizedBranchIds,
          startOfDay,
          endOfDay,
        ),
        _fetchExpensesForScope(normalizedBranchIds),
      ]);

      final configs = results[0] as List<AggregatorConfig>;
      final pnl = results[1] as ProfitLossSnapshot;
      final periodOrders = results[2] as List<Map<String, dynamic>>;
      final expenseDocs = results[3] as List<ExpenseModel>;

      final cashFlow = await _buildCashFlow(
        branchIds: normalizedBranchIds,
        start: startOfDay,
        end: endOfDay,
        orders: periodOrders,
        expenseDocs: expenseDocs,
        configs: configs,
      );

      final balanceSheet = await _buildBalanceSheet(
        branchIds: normalizedBranchIds,
        asOf: endOfDay,
        pnl: pnl,
        expenseDocs: expenseDocs,
        configs: configs,
      );

      final snapshot = FinancialStatementSnapshot(
        incomeStatement: pnl,
        cashFlow: cashFlow,
        balanceSheet: balanceSheet,
      );

      if (isCompleted) {
        try {
          await cacheRef.set({
            'incomeStatement': pnl.toMap(),
            'cashFlow': cashFlowToMap(cashFlow),
            'balanceSheet': balanceSheetToMap(balanceSheet),
            'cachedAt': FieldValue.serverTimestamp(),
            'isCompleted': true,
          });
        } catch (e) {
          debugPrint('FinancialStatementService cache write skipped: $e');
        }
      }

      return snapshot;
    } catch (e, st) {
      debugPrint('FinancialStatementService error: $e\n$st');
      return FinancialStatementSnapshot.empty(
        errorMessage: 'Failed to generate financial statements. Please try again.',
      );
    }
  }

  Future<CashFlowStatement> _buildCashFlow({
    required List<String> branchIds,
    required DateTime start,
    required DateTime end,
    required List<Map<String, dynamic>> orders,
    required List<ExpenseModel> expenseDocs,
    required List<AggregatorConfig> configs,
  }) async {
    final beginningCash = await _cashEquivalentBalanceAsOf(
      start.subtract(const Duration(microseconds: 1)),
      branchIds,
      configs,
      expenseDocs: expenseDocs,
    );
    final endingCash = await _cashEquivalentBalanceAsOf(
      end,
      branchIds,
      configs,
      expenseDocs: expenseDocs,
    );
    final registerCash = await _cashBalanceAsOf(end, branchIds);
    final registerVariance = await _registerVarianceForRange(
      start: start,
      end: end,
      branchIds: branchIds,
    );

    final collections = _PaymentBreakdown();
    double aggregatorDeductionsWithheld = 0;
    double aggregatorReceivableCreated = 0;
    int cashCollectionOrderCount = 0;

    for (final order in orders) {
      if (!_isRevenueOrder(order)) continue;
      final charge = AggregatorService.calculateOrderCharge(
        order,
        configs: configs,
      );
      final payments = _paymentBreakdownForOrder(order, charge);
      if (payments.total > 0) {
        collections.cash += payments.cash;
        collections.card += payments.card;
        collections.online += payments.online;
        collections.wallet += payments.wallet;
        collections.aggregator += payments.aggregator;
        collections.other += payments.other;
        cashCollectionOrderCount++;
      }

      if (charge.isAggregator) {
        aggregatorDeductionsWithheld += charge.totalAggregatorDeduction;
        if (!_isAggregatorSettled(order)) {
          aggregatorReceivableCreated += charge.netReceivableFromAggregator;
        }
      }
    }

    double paidOperating = 0;
    double paidSupplier = 0;
    double paidPayroll = 0;
    int expensePaymentCount = 0;

    for (final expense in expenseDocs) {
      if (ExpenseService.isCancelledOrVoided(expense)) continue;
      final proration = _expenseProrationForScope(expense, branchIds);
      if (proration <= 0) continue;
      for (final payment in expense.paymentHistory) {
        if (payment.paidAt.isBefore(start) || payment.paidAt.isAfter(end)) {
          continue;
        }
        final amount = _roundMoney(payment.amount * proration);
        if (amount <= 0) continue;
        expensePaymentCount++;
        if (_isPayrollExpense(expense)) {
          paidPayroll += amount;
        } else if (_isSupplierPurchaseExpense(expense)) {
          paidSupplier += amount;
        } else {
          paidOperating += amount;
        }
      }
    }

    final inflow = _roundMoney(collections.total);
    final outflow = _roundMoney(paidOperating + paidSupplier + paidPayroll);
    final netOperations = _roundMoney(inflow - outflow);
    const investing = 0.0;
    // Genuine financing activities (equity injections or loans, 0 unless documented)
    const financing = 0.0;
    final netChange = _roundMoney(netOperations + investing + financing);
    final statementNetChange = _roundMoney(endingCash - beginningCash);
    // Discrepancy between actual cash balance movements and operating cash flows.
    // Preserving this honestly prevents masking cash errors or theft with fictional financing entries.
    final reconciliationDiscrepancy = _roundMoney(statementNetChange - netChange);

    return CashFlowStatement(
      beginningCashBalance: _roundMoney(beginningCash),
      cashCollections: _roundMoney(collections.cash),
      cardCollections: _roundMoney(collections.card),
      onlineCollections: _roundMoney(collections.online),
      walletCollections: _roundMoney(collections.wallet),
      aggregatorCollections: _roundMoney(collections.aggregator),
      otherCollections: _roundMoney(collections.other),
      totalOperatingCashInflow: inflow,
      paidOperatingExpenses: _roundMoney(paidOperating),
      paidSupplierPurchases: _roundMoney(paidSupplier),
      paidPayroll: _roundMoney(paidPayroll),
      totalOperatingCashOutflow: outflow,
      netCashFromOperations: netOperations,
      netCashFromInvesting: investing,
      netCashFromFinancing: financing,
      netChangeInCash: netChange,
      endingCashBalance: _roundMoney(endingCash),
      registerCashBalance: _roundMoney(registerCash),
      registerVariance: _roundMoney(registerVariance),
      aggregatorDeductionsWithheld: _roundMoney(aggregatorDeductionsWithheld),
      aggregatorReceivableCreated: _roundMoney(aggregatorReceivableCreated),
      cashCollectionOrderCount: cashCollectionOrderCount,
      expensePaymentCount: expensePaymentCount,
      reconciliationDiscrepancy: reconciliationDiscrepancy,
    );
  }

  Future<BalanceSheetStatement> _buildBalanceSheet({
    required List<String> branchIds,
    required DateTime asOf,
    required ProfitLossSnapshot pnl,
    required List<ExpenseModel> expenseDocs,
    required List<AggregatorConfig> configs,
  }) async {
    // ── BS-1 FIX: Use receivable-focused queries instead of fetching all
    // historical orders with a hard 5000-doc limit. This ensures no
    // receivables are missed for high-volume businesses.
    final receivableResult = await _computeReceivablesAsOf(
      branchIds: branchIds,
      asOf: asOf,
      configs: configs,
    );
    final customerReceivable = receivableResult.customerReceivable;
    final aggregatorReceivable = receivableResult.aggregatorReceivable;
    final openCustomerInvoices = receivableResult.openInvoiceCount;

    final inventoryValue = await _inventoryValueAsOf(branchIds, asOf);
    final expensePayables = _expensePayablesAsOf(
      expenseDocs,
      asOf,
      branchIds,
    );
    final supplierPayables = await _supplierPayableAsOf(
      branchIds,
      asOf,
      expenseDocs,
    );
    final payrollPayable = await _payrollPayableAsOf(
      branchIds,
      asOf,
      expenseDocs,
    );

    final accountsPayable = _roundMoney(
      expensePayables['accountsPayable'] ?? 0,
    );
    final accruedExpenses = _roundMoney(
      expensePayables['accruedExpenses'] ?? 0,
    );

    final cash = await _cashEquivalentBalanceAsOf(
      asOf,
      branchIds,
      configs,
      expenseDocs: expenseDocs,
    );
    final ar = _roundMoney(customerReceivable);
    final aggAr = _roundMoney(aggregatorReceivable);
    final inventory = _roundMoney(inventoryValue);
    const otherAssets = 0.0;
    final totalAssets =
        _roundMoney(cash + ar + aggAr + inventory + otherAssets);
    final totalLiabilities = _roundMoney(
      accountsPayable +
          supplierPayables.amount +
          payrollPayable +
          accruedExpenses,
    );

    // ── BS-2 FIX: Compute retained earnings independently from cumulative
    // historical net income (all prior months), so the balance sheet
    // identity (Assets = Liabilities + Equity) is genuinely verified
    // rather than being tautologically true.
    final retainedEarnings =
        await _computeRetainedEarnings(branchIds, asOf, pnl);
    final totalEquity =
        _roundMoney(retainedEarnings + pnl.netProfit);
    // balanceCheck should be zero if books are balanced.
    // Assets − Liabilities − Equity ≠ 0 indicates a real discrepancy.
    final balanceCheck =
        _roundMoney(totalAssets - totalLiabilities - totalEquity);

    return BalanceSheetStatement(
      asOf: asOf,
      cashAndCashEquivalents: cash,
      accountsReceivable: ar,
      aggregatorReceivable: aggAr,
      inventoryValue: inventory,
      otherCurrentAssets: otherAssets,
      totalAssets: totalAssets,
      accountsPayable: accountsPayable,
      supplierPayable: supplierPayables.amount,
      payrollPayable: _roundMoney(payrollPayable),
      accruedExpenses: accruedExpenses,
      totalLiabilities: totalLiabilities,
      currentPeriodNetIncome: _roundMoney(pnl.netProfit),
      retainedEarningsEstimate: retainedEarnings,
      ownerEquity: retainedEarnings,
      totalEquity: totalEquity,
      balanceCheck: balanceCheck,
      openCustomerInvoiceCount: openCustomerInvoices,
      openSupplierDocumentCount: supplierPayables.count,
    );
  }

  Future<List<Map<String, dynamic>>> _fetchOrdersForRange(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    final normalized = ExpenseService.normalizeBranchIds(branchIds);
    Query<Map<String, dynamic>> base = _db
        .collection(AppConstants.collectionOrders)
        .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(end));

    return _fetchOrderMaps(base, normalized);
  }

  Future<List<Map<String, dynamic>>> _fetchOrdersUpTo(
    List<String> branchIds,
    DateTime asOf,
  ) async {
    final normalized = ExpenseService.normalizeBranchIds(branchIds);
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};

    Future<void> fetchPaged(Query<Map<String, dynamic>> query) async {
      DocumentSnapshot? lastDoc;
      var hasMore = true;
      while (hasMore) {
        var pageQuery = query.limit(5000);
        if (lastDoc != null) {
          pageQuery = pageQuery.startAfterDocument(lastDoc);
        }
        final snap = await pageQuery.get();
        if (snap.docs.isEmpty) break;
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
        lastDoc = snap.docs.last;
        hasMore = snap.docs.length == 5000;
      }
    }

    Query<Map<String, dynamic>> base = _db
        .collection(AppConstants.collectionOrders)
        .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(asOf))
        .orderBy('timestamp', descending: true);

    if (normalized.isEmpty) {
      await fetchPaged(base);
    } else {
      for (var i = 0; i < normalized.length; i += 10) {
        final chunk = normalized.sublist(
          i,
          (i + 10).clamp(0, normalized.length),
        );
        await fetchPaged(base.where('branchIds', arrayContainsAny: chunk));
      }
    }

    return docsById.values.map((doc) {
      final data = doc.data();
      return {'docId': doc.id, ...data};
    }).toList();
  }

  /// BS-1 FIX: Fetch only unpaid/unsettled orders for receivable calculation.
  /// Replaced the old _fetchOrdersUpTo (with a hard 5000-doc limit) with a
  /// focused receivable computation that paginates through all orders without
  /// any document cap, ensuring high-volume businesses don't understate AR.
  Future<_ReceivableResult> _computeReceivablesAsOf({
    required List<String> branchIds,
    required DateTime asOf,
    required List<AggregatorConfig> configs,
  }) async {
    try {
      final normalized = ExpenseService.normalizeBranchIds(branchIds);
      double customerReceivable = 0;
      double aggregatorReceivable = 0;
      int openInvoiceCount = 0;

      // Paginate each query chunk independently so >10 branches never lose
      // cursor ordering across merged arrayContainsAny pages.
      final seenDocIds = <String>{};
      final queries = <Query<Map<String, dynamic>>>[];
      final base = _db
          .collection(AppConstants.collectionOrders)
          .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(asOf))
          .orderBy('timestamp', descending: true);
      if (normalized.isEmpty) {
        queries.add(base);
      } else {
        for (var i = 0; i < normalized.length; i += 10) {
          final chunk = normalized.sublist(
            i,
            (i + 10).clamp(0, normalized.length),
          );
          queries.add(base.where('branchIds', arrayContainsAny: chunk));
        }
      }

      for (final chunkQuery in queries) {
        DocumentSnapshot? lastDoc;
        var hasMore = true;
        while (hasMore) {
          var pageQuery = chunkQuery.limit(5000);
          if (lastDoc != null) {
            pageQuery = pageQuery.startAfterDocument(lastDoc);
          }
          final snap = await pageQuery.get();
          if (snap.docs.isEmpty) break;
          lastDoc = snap.docs.last;

          for (final doc in snap.docs) {
            if (!seenDocIds.add(doc.id)) continue;
            final data = <String, dynamic>{'docId': doc.id, ...doc.data()};
            if (!_isRevenueOrder(data)) continue;
            final charge = AggregatorService.calculateOrderCharge(
              data,
              configs: configs,
            );
            if (charge.isAggregator) {
              if (!_isAggregatorSettled(data)) {
                aggregatorReceivable += charge.netReceivableFromAggregator;
                openInvoiceCount++;
              }
              continue;
            }
            final outstanding = _orderOutstandingAmount(data);
            if (outstanding > 0) {
              customerReceivable += outstanding;
              openInvoiceCount++;
            }
          }

          if (snap.docs.length < 5000) hasMore = false;
        }
      }

      return _ReceivableResult(
        _roundMoney(customerReceivable),
        _roundMoney(aggregatorReceivable),
        openInvoiceCount,
      );
    } catch (e) {
      debugPrint('FinancialStatementService receivable computation error: $e');
      return const _ReceivableResult(0, 0, 0);
    }
  }

  /// BS-2 FIX: Compute retained earnings independently by summing net income
  /// from all completed prior months. This ensures the balance sheet identity
  /// (Assets = Liabilities + Equity) is a genuine verification rather than
  /// being tautologically true.
  Future<double> _computeRetainedEarnings(
    List<String> branchIds,
    DateTime asOf,
    ProfitLossSnapshot currentPnl,
  ) async {
    try {
      // Determine the start of the current period (month). Retained earnings
      // = cumulative net income of all *prior* completed months.
      final currentMonthStart = DateTime(asOf.year, asOf.month, 1);

      // Look back through business history (up to 10 years max)
      var lookbackStart = DateTime(
        currentMonthStart.year - 10,
        currentMonthStart.month,
        1,
      );

      // Short-circuit: determine earliest order/activity date scoped to branches
      final normalizedForEarliest = ExpenseService.normalizeBranchIds(branchIds);
      try {
        Query<Map<String, dynamic>> earliestQuery = _db
            .collection(AppConstants.collectionOrders)
            .orderBy('timestamp', descending: false)
            .limit(1);
        if (normalizedForEarliest.isNotEmpty &&
            normalizedForEarliest.length <= 10) {
          earliestQuery = earliestQuery.where(
            'branchIds',
            arrayContainsAny: normalizedForEarliest,
          );
        }
        final earliestOrderSnap = await earliestQuery.get();
        if (earliestOrderSnap.docs.isNotEmpty) {
          final ts = earliestOrderSnap.docs.first.data()['timestamp'];
          final orderDate = ts is Timestamp
              ? ts.toDate()
              : (ts is DateTime ? ts : null);
          if (orderDate != null) {
            final earliestMonth = DateTime(orderDate.year, orderDate.month, 1);
            if (earliestMonth.isAfter(lookbackStart)) {
              lookbackStart = earliestMonth;
            }
          }
        }
      } catch (e) {
        debugPrint('Earliest order lookup skipped: $e');
      }

      // If current period is the first month (or very early), no prior
      // retained earnings exist.
      if (!currentMonthStart.isAfter(lookbackStart)) return 0;

      // Collect all monthly ranges to evaluate
      final monthRanges = <({DateTime start, DateTime end})>[];
      var cursor = DateTime(lookbackStart.year, lookbackStart.month, 1);
      while (cursor.isBefore(currentMonthStart)) {
        final monthEnd =
            DateTime(cursor.year, cursor.month + 1, 0, 23, 59, 59);
        monthRanges.add((start: cursor, end: monthEnd));
        cursor = DateTime(cursor.year, cursor.month + 1, 1);
      }

      double cumulativeNetIncome = 0;
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);

      // Process in batches of 6 months, checking cache first
      for (var i = 0; i < monthRanges.length; i += 6) {
        final batch = monthRanges.sublist(
          i,
          (i + 6).clamp(0, monthRanges.length),
        );

        final batchResults = await Future.wait(batch.map((range) async {
          // Check financial_statement_cache first
          final cacheId = _cacheKey(
              normalizedBranchIds, range.start.year, range.start.month);
          try {
            final cacheSnap = await _db
                .collection('financial_statement_cache')
                .doc(cacheId)
                .get();
            if (cacheSnap.exists) {
              final data = cacheSnap.data();
              final inc = data?['incomeStatement'];
              if (inc is Map && inc['netProfit'] is num) {
                return (inc['netProfit'] as num).toDouble();
              }
            }
          } catch (_) {}

          // Fall back to computing P&L snapshot for the month
          final pnl = await ProfitLossService().getPnLSnapshot(
            branchIds,
            range.start,
            range.end,
          );
          return pnl.netProfit;
        }));

        for (final netProfit in batchResults) {
          cumulativeNetIncome += netProfit;
        }
      }

      return _roundMoney(cumulativeNetIncome);
    } catch (e) {
      debugPrint('FinancialStatementService retained earnings error: $e');
      return 0;
    }
  }

  Future<List<Map<String, dynamic>>> _fetchOrderMaps(
    Query<Map<String, dynamic>> base,
    List<String> branchIds,
  ) async {
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    if (branchIds.isEmpty) {
      final snap = await base.get();
      for (final doc in snap.docs) {
        docsById[doc.id] = doc;
      }
    } else {
      for (var i = 0; i < branchIds.length; i += 10) {
        final chunk = branchIds.sublist(
          i,
          (i + 10).clamp(0, branchIds.length),
        );
        final snap =
            await base.where('branchIds', arrayContainsAny: chunk).get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      }
    }

    return docsById.values.map((doc) {
      final data = doc.data();
      return {'docId': doc.id, ...data};
    }).toList();
  }

  Future<List<ExpenseModel>> _fetchExpensesForScope(
      List<String> branchIds) async {
    final normalized = ExpenseService.normalizeBranchIds(branchIds);
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};

    if (normalized.isEmpty) {
      final snap = await _db.collection(AppConstants.collectionExpenses).get();
      for (final doc in snap.docs) {
        docsById[doc.id] = doc;
      }
    } else {
      for (var i = 0; i < normalized.length; i += 10) {
        final chunk = normalized.sublist(
          i,
          (i + 10).clamp(0, normalized.length),
        );
        final snap = await _db
            .collection(AppConstants.collectionExpenses)
            .where('branchIds', arrayContainsAny: chunk)
            .get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      }
    }

    return docsById.values.map(ExpenseModel.fromFirestore).toList();
  }

  Future<double> _cashBalanceAsOf(DateTime asOf, List<String> branchIds) async {
    try {
      final docs = await _fetchRegisterDocs(branchIds: branchIds, end: asOf);
      final latestByBranch = <String, ({String docId, Map<String, dynamic> data})>{};
      for (final doc in docs) {
        final data = doc.data();
        final ids = _branchIdsFromData(data);
        final openedAt = _date(data['openedAt']) ?? DateTime(0);
        // Key shared multi-branch registers by their sorted scope to prevent
        // double-counting the same physical drawer across multiple branches.
        final scopeKey = ids.isEmpty ? '__all__' : ids.join('|');
        final existing = latestByBranch[scopeKey];
        final existingOpened = _date(existing?.data['openedAt']) ?? DateTime(0);
        if (existing == null || openedAt.isAfter(existingOpened)) {
          latestByBranch[scopeKey] = (docId: doc.id, data: data);
        }
      }

      double total = 0;
      final countedDocIds = <String>{};
      for (final entry in latestByBranch.values) {
        if (!countedDocIds.add(entry.docId)) continue;
        final data = entry.data;
        final closedAt = _date(data['closedAt']);
        if (closedAt != null && !closedAt.isAfter(asOf)) {
          total += _safeDouble(data['closingBalance']);
          continue;
        }
        if (data.containsKey('expectedCashBalance') &&
            data['expectedCashBalance'] != null) {
          total += _safeDouble(data['expectedCashBalance']);
          continue;
        }
        total += _safeDouble(data['openingBalance']);
      }
      return _roundMoney(total);
    } catch (e) {
      debugPrint('FinancialStatementService cash balance error: $e');
      return 0;
    }
  }

  Future<double> _cashEquivalentBalanceAsOf(
    DateTime asOf,
    List<String> branchIds,
    List<AggregatorConfig> configs, {
    List<ExpenseModel>? expenseDocs,
  }) async {
    try {
      final anchor = await _findLatestCashAnchor(branchIds, asOf);
      final playForwardStart = anchor?.playForwardStart;
      final baseCash = anchor?.endingCashBalance ?? 0.0;

      final orders = playForwardStart != null
          ? await _fetchOrdersForRange(branchIds, playForwardStart, asOf)
          : await _fetchOrdersUpTo(branchIds, asOf);

      final collections = _PaymentBreakdown();
      for (final order in orders) {
        if (!_isRevenueOrder(order)) continue;
        final charge = AggregatorService.calculateOrderCharge(
          order,
          configs: configs,
        );
        final payments = _paymentBreakdownForOrder(order, charge);
        collections.cash += payments.cash;
        collections.card += payments.card;
        collections.online += payments.online;
        collections.wallet += payments.wallet;
        collections.aggregator += payments.aggregator;
        collections.other += payments.other;
      }

      final expenses = expenseDocs ?? await _fetchExpensesForScope(branchIds);
      double paidOut = 0;
      for (final expense in expenses) {
        if (ExpenseService.isCancelledOrVoided(expense)) continue;
        final proration = _expenseProrationForScope(expense, branchIds);
        if (proration <= 0) continue;
        for (final payment in expense.paymentHistory) {
          if (playForwardStart != null) {
            if (payment.paidAt.isAfter(asOf) || payment.paidAt.isBefore(playForwardStart)) {
              continue;
            }
            paidOut += payment.amount * proration;
          } else {
            if (!payment.paidAt.isAfter(asOf)) {
              paidOut += payment.amount * proration;
            }
          }
        }
      }

      if (playForwardStart != null) {
        return _roundMoney(baseCash + collections.total - paidOut);
      } else {
        final initialFloat = await _initialRegisterFloatAsOf(asOf, branchIds);
        return _roundMoney(initialFloat + collections.total - paidOut);
      }
    } catch (e) {
      debugPrint('FinancialStatementService cash equivalent error: $e');
      return 0;
    }
  }

  Future<double> _initialRegisterFloatAsOf(
    DateTime asOf,
    List<String> branchIds,
  ) async {
    try {
      final docs = await _fetchRegisterDocs(
        branchIds: branchIds,
        end: asOf,
      );
      final firstByBranch = <String, ({String docId, Map<String, dynamic> data})>{};
      for (final doc in docs) {
        final data = doc.data();
        final openedAt = _date(data['openedAt']) ?? DateTime(9999);
        final ids = _branchIdsFromData(data);
        final scopeKey = ids.isEmpty ? '__all__' : ids.join('|');
        final existing = firstByBranch[scopeKey];
        final existingOpened =
            _date(existing?.data['openedAt']) ?? DateTime(9999);
        if (existing == null || openedAt.isBefore(existingOpened)) {
          firstByBranch[scopeKey] = (docId: doc.id, data: data);
        }
      }

      double total = 0;
      final countedDocIds = <String>{};
      for (final entry in firstByBranch.values) {
        if (!countedDocIds.add(entry.docId)) continue;
        total += _safeDouble(entry.data['openingBalance']);
      }
      return _roundMoney(total);
    } catch (e) {
      debugPrint('FinancialStatementService initial float error: $e');
      return 0;
    }
  }

  Future<double> _registerVarianceForRange({
    required DateTime start,
    required DateTime end,
    required List<String> branchIds,
  }) async {
    try {
      final docs = await _fetchRegisterDocs(
        branchIds: branchIds,
        end: end,
      );
      double variance = 0;
      for (final doc in docs) {
        final data = doc.data();
        final closedAt = _date(data['closedAt']);
        if (closedAt == null ||
            closedAt.isBefore(start) ||
            closedAt.isAfter(end)) {
          continue;
        }
        final closing = _safeDouble(data['closingBalance']);
        final expectedCash = _firstPositive([
          data['expectedCashBalance'],
          data['expectedBalance'],
        ]);
        variance += closing - expectedCash;
      }
      return _roundMoney(variance);
    } catch (e) {
      debugPrint('FinancialStatementService register variance error: $e');
      return 0;
    }
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _fetchRegisterDocs({
    required List<String> branchIds,
    DateTime? start,
    required DateTime end,
  }) async {
    final normalized = ExpenseService.normalizeBranchIds(branchIds);
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    final collection = _db.collection('pos_registers');

    if (normalized.isEmpty) {
      final snap = await collection
          .where('openedAt', isLessThanOrEqualTo: Timestamp.fromDate(end))
          .limit(5000)
          .get();
      for (final doc in snap.docs) {
        docsById[doc.id] = doc;
      }
    } else {
      for (var i = 0; i < normalized.length; i += 10) {
        final chunk = normalized.sublist(
          i,
          (i + 10).clamp(0, normalized.length),
        );
        final snap = await collection
            .where('branchIds', arrayContainsAny: chunk)
            .limit(5000)
            .get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      }
    }
    return docsById.values.where((doc) {
      final openedAt = _date(doc.data()['openedAt']);
      if (openedAt == null || openedAt.isAfter(end)) return false;
      if (start != null && openedAt.isBefore(start)) return false;
      return true;
    }).toList();
  }

  Future<double> _inventoryValueAsOf(
      List<String> branchIds, DateTime asOf) async {
    try {
      final normalized = ExpenseService.normalizeBranchIds(branchIds);
      final ingredientDocs = await _fetchIngredientDocs(normalized);
      final ingredientsById = <String, IngredientModel>{};
      final ingredientBranches = <String, List<String>>{};

      for (final doc in ingredientDocs) {
        final ingredient = IngredientModel.fromFirestore(doc);
        if (!ingredient.isActive) continue;

        final stockedBranches = {
          ...ingredient.branchIds,
          ...ingredient.branchStocks.keys,
        }.where((id) => id.trim().isNotEmpty).toSet().toList();
        final relevantBranches = normalized.isEmpty
            ? stockedBranches
            : stockedBranches.where(normalized.contains).toList();
        if (relevantBranches.isEmpty) continue;

        ingredientsById[ingredient.id] = ingredient;
        ingredientBranches[ingredient.id] = relevantBranches;
      }

      if (ingredientsById.isEmpty) return 0;

      final latestByIngredientBranch = <String, _InventoryLedgerPoint>{};
      final movementDocs = await _fetchStockMovementDocs(normalized, asOf);

      for (final doc in movementDocs) {
        final data = doc.data();
        final ingredientId = _stringFromDynamic(
          data['ingredientId'] ?? data['itemId'] ?? data['productId'],
        );
        final ingredient = ingredientsById[ingredientId];
        if (ingredient == null) continue;

        final movementDate = _date(data['createdAt']) ??
            _date(data['timestamp']) ??
            _date(data['date']);
        if (movementDate == null || movementDate.isAfter(asOf)) continue;

        final balanceAfter = _firstPresentDouble([
          data['balanceAfter'],
          data['stockAfter'],
          data['newStock'],
          data['quantityAfter'],
        ]);
        if (balanceAfter == null) continue;

        final movementBranches = _movementBranchIds(data);
        final relevantBranches = ingredientBranches[ingredientId] ?? const [];
        final scopedMovementBranches = movementBranches
            .where((id) => relevantBranches.contains(id))
            .toSet()
            .toList();
        if (scopedMovementBranches.isEmpty) continue;

        final unitCost = _firstPositive([
          data['unitCost'],
          data['costPerUnit'],
          data['averageCost'],
          data['weightedAverageCost'],
          ingredient.costPerUnit,
        ]);

        for (final branchId in scopedMovementBranches) {
          final key = '$ingredientId::$branchId';
          final existing = latestByIngredientBranch[key];
          if (existing == null || movementDate.isAfter(existing.date)) {
            latestByIngredientBranch[key] = _InventoryLedgerPoint(
              date: movementDate,
              balanceAfter: balanceAfter,
              unitCost: unitCost,
            );
          }
        }
      }

      double total = 0;
      for (final entry in ingredientBranches.entries) {
        final ingredient = ingredientsById[entry.key];
        if (ingredient == null) continue;
        for (final branchId in entry.value) {
          final ledgerPoint =
              latestByIngredientBranch['${entry.key}::$branchId'];
          if (ledgerPoint != null) {
            final onHand =
                ledgerPoint.balanceAfter.clamp(0.0, double.infinity).toDouble();
            if (onHand > 0 && ledgerPoint.unitCost > 0) {
              total += onHand * ledgerPoint.unitCost;
            }
            continue;
          }

          // Legacy fallback: older seed/live data may have branch stock without
          // a movement ledger. Use it only when the ingredient existed by as-of.
          if (ingredient.createdAt.isAfter(asOf)) continue;
          final onHand = ingredient.getStock(branchId);
          if (onHand > 0 && ingredient.costPerUnit > 0) {
            total += onHand * ingredient.costPerUnit;
          }
        }
      }

      return _roundMoney(total);
    } catch (e) {
      debugPrint('FinancialStatementService inventory-as-of error: $e');
      return _inventoryValue(branchIds);
    }
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchIngredientDocs(
    List<String> branchIds,
  ) async {
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    if (branchIds.isEmpty) {
      final snap =
          await _db.collection(AppConstants.collectionIngredients).get();
      for (final doc in snap.docs) {
        docsById[doc.id] = doc;
      }
    } else {
      for (var i = 0; i < branchIds.length; i += 10) {
        final chunk = branchIds.sublist(
          i,
          (i + 10).clamp(0, branchIds.length),
        );
        final snap = await _db
            .collection(AppConstants.collectionIngredients)
            .where('branchIds', arrayContainsAny: chunk)
            .get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      }
      final globalSnap = await _db
          .collection(AppConstants.collectionIngredients)
          .where('isGlobal', isEqualTo: true)
          .get();
      for (final doc in globalSnap.docs) {
        docsById[doc.id] = doc;
      }
    }
    return docsById.values.toList();
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchStockMovementDocs(
    List<String> branchIds,
    DateTime asOf,
  ) async {
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    final collection = _db.collection(AppConstants.collectionStockMovements);

    if (branchIds.isEmpty) {
      final snap = await collection
          .where('createdAt', isLessThanOrEqualTo: Timestamp.fromDate(asOf))
          .get();
      for (final doc in snap.docs) {
        docsById[doc.id] = doc;
      }
    } else {
      for (var i = 0; i < branchIds.length; i += 10) {
        final chunk = branchIds.sublist(
          i,
          (i + 10).clamp(0, branchIds.length),
        );
        final snap =
            await collection.where('branchIds', arrayContainsAny: chunk).get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      }
    }

    return docsById.values.where((doc) {
      final date = _date(doc.data()['createdAt']) ??
          _date(doc.data()['timestamp']) ??
          _date(doc.data()['date']);
      return date != null && !date.isAfter(asOf);
    }).toList();
  }

  List<String> _movementBranchIds(Map<String, dynamic> data) {
    final ids = _branchIdsFromData(data);
    if (ids.isNotEmpty) return ids;

    final movementType =
        (data['movementType'] ?? '').toString().toLowerCase().trim();
    final fallback = <String>{};

    final source = _stringFromDynamic(data['sourceBranchId']);
    final destination = _stringFromDynamic(data['destinationBranchId']);
    if (movementType.contains('transfer_out') && source.isNotEmpty) {
      fallback.add(source);
    } else if (movementType.contains('transfer_in') && destination.isNotEmpty) {
      fallback.add(destination);
    }
    return fallback.toList();
  }

  Future<double> _inventoryValue(List<String> branchIds) async {
    try {
      final normalized = ExpenseService.normalizeBranchIds(branchIds);
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      if (normalized.isEmpty) {
        final snap =
            await _db.collection(AppConstants.collectionIngredients).get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < normalized.length; i += 10) {
          final chunk = normalized.sublist(
            i,
            (i + 10).clamp(0, normalized.length),
          );
          final snap = await _db
              .collection(AppConstants.collectionIngredients)
              .where('branchIds', arrayContainsAny: chunk)
              .get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
      }

      double total = 0;
      for (final doc in docsById.values) {
        final ingredient = IngredientModel.fromFirestore(doc);
        if (!ingredient.isActive) continue;
        final relevantBranches = normalized.isEmpty
            ? ingredient.branchIds
            : ingredient.branchIds.where(normalized.contains).toList();
        for (final branchId in relevantBranches) {
          final onHand = ingredient.getStock(branchId);
          if (onHand <= 0) continue;
          total += onHand * ingredient.costPerUnit;
        }
      }
      return _roundMoney(total);
    } catch (e) {
      debugPrint('FinancialStatementService inventory value error: $e');
      return 0;
    }
  }

  Map<String, double> _expensePayablesAsOf(
    List<ExpenseModel> expenses,
    DateTime asOf,
    List<String> branchIds,
  ) {
    double accountsPayable = 0;
    double accruedExpenses = 0;
    for (final expense in expenses) {
      if (ExpenseService.isCancelledOrVoided(expense)) continue;
      if (expense.startDate.isAfter(asOf)) continue;
      if (_isSupplierPurchaseExpense(expense) || _isPayrollExpense(expense)) {
        continue;
      }
      final proration = _expenseProrationForScope(expense, branchIds);
      if (proration <= 0) continue;
      final paid = expense.paymentHistory
              .where((payment) => !payment.paidAt.isAfter(asOf))
              .fold<double>(0, (runningSum, payment) => runningSum + payment.amount) *
          proration;
      final obligation =
          _expectedExpenseObligationAsOf(expense, asOf) * proration;
      final outstanding = _roundMoney(obligation - paid);
      if (outstanding <= 0) continue;
      if (expense.isRecurring) {
        accruedExpenses += outstanding;
      } else {
        accountsPayable += outstanding;
      }
    }
    return {
      'accountsPayable': _roundMoney(accountsPayable),
      'accruedExpenses': _roundMoney(accruedExpenses),
    };
  }

  double _expectedExpenseObligationAsOf(
    ExpenseModel expense,
    DateTime asOf,
  ) {
    if (expense.amount <= 0 || expense.startDate.isAfter(asOf)) return 0;
    if (!expense.isRecurring || expense.frequency == ExpenseFrequency.oneTime) {
      return expense.amount;
    }

    final stop = expense.endDate != null && expense.endDate!.isBefore(asOf)
        ? expense.endDate!
        : asOf;
    if (stop.isBefore(expense.startDate)) return 0;

    var cursor = DateTime(
      expense.startDate.year,
      expense.startDate.month,
      expense.startDate.day,
    );
    final stopDay = DateTime(stop.year, stop.month, stop.day, 23, 59, 59);
    var occurrences = 0;
    while (!cursor.isAfter(stopDay) && occurrences < 2400) {
      occurrences++;
      cursor = _nextExpenseOccurrence(cursor, expense.frequency);
    }
    return _roundMoney(occurrences * expense.amount);
  }

  DateTime _nextExpenseOccurrence(
      DateTime current, ExpenseFrequency frequency) {
    switch (frequency) {
      case ExpenseFrequency.daily:
        return current.isUtc
            ? DateTime.utc(current.year, current.month, current.day + 1,
                current.hour, current.minute, current.second)
            : DateTime(current.year, current.month, current.day + 1,
                current.hour, current.minute, current.second);
      case ExpenseFrequency.weekly:
        return current.isUtc
            ? DateTime.utc(current.year, current.month, current.day + 7,
                current.hour, current.minute, current.second)
            : DateTime(current.year, current.month, current.day + 7,
                current.hour, current.minute, current.second);
      case ExpenseFrequency.monthly:
        return current.isUtc
            ? DateTime.utc(current.year, current.month + 1, current.day,
                current.hour, current.minute, current.second)
            : DateTime(current.year, current.month + 1, current.day,
                current.hour, current.minute, current.second);
      case ExpenseFrequency.quarterly:
        return current.isUtc
            ? DateTime.utc(current.year, current.month + 3, current.day,
                current.hour, current.minute, current.second)
            : DateTime(current.year, current.month + 3, current.day,
                current.hour, current.minute, current.second);
      case ExpenseFrequency.yearly:
        return current.isUtc
            ? DateTime.utc(current.year + 1, current.month, current.day,
                current.hour, current.minute, current.second)
            : DateTime(current.year + 1, current.month, current.day,
                current.hour, current.minute, current.second);
      case ExpenseFrequency.oneTime:
        return DateTime(9999);
    }
  }

  Future<_PayableResult> _supplierPayableAsOf(
    List<String> branchIds,
    DateTime asOf,
    List<ExpenseModel> expenses,
  ) async {
    try {
      final normalized = ExpenseService.normalizeBranchIds(branchIds);
      final paidByPoId = <String, double>{};
      double expenseOnlyPayables = 0;
      int expenseOnlyCount = 0;
      for (final expense in expenses) {
        if (!_isSupplierPurchaseExpense(expense)) continue;
        if (ExpenseService.isCancelledOrVoided(expense)) continue;
        if (expense.startDate.isAfter(asOf)) continue;
        final poId = _stringFromDynamic(
            expense.id.startsWith('po_') ? expense.id.substring(3) : null);
        final linkedPoId = _stringFromDynamic(_expenseLinkedId(expense));
        final effectivePoId = linkedPoId.isNotEmpty ? linkedPoId : poId;
        final proration = _expenseProrationForScope(expense, normalized);
        if (proration <= 0) continue;
        final paid = expense.paymentHistory
                .where((payment) => !payment.paidAt.isAfter(asOf))
                .fold<double>(0, (runningSum, payment) => runningSum + payment.amount) *
            proration;
        if (effectivePoId.isEmpty) {
          final obligation = expense.amount * proration;
          final outstanding = _roundMoney(obligation - paid);
          if (outstanding > 0) {
            expenseOnlyPayables += outstanding;
            expenseOnlyCount++;
          }
          continue;
        }
        paidByPoId[effectivePoId] = (paidByPoId[effectivePoId] ?? 0) + paid;
      }

      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      Query<Map<String, dynamic>> base = _db
          .collection(AppConstants.collectionPurchaseOrders)
          .where('orderDate', isLessThanOrEqualTo: Timestamp.fromDate(asOf))
          .limit(5000);
      if (normalized.isEmpty) {
        final snap = await base.get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < normalized.length; i += 10) {
          final chunk = normalized.sublist(
            i,
            (i + 10).clamp(0, normalized.length),
          );
          final snap =
              await base.where('branchIds', arrayContainsAny: chunk).get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
      }

      double payable = 0;
      int count = 0;
      for (final doc in docsById.values) {
        final data = doc.data();
        final status = data['status']?.toString().toLowerCase() ?? '';
        if (status == 'cancelled' ||
            status == 'deleted' ||
            status == 'draft' ||
            status == 'submitted' ||
            status == 'approved' ||
            status == 'request_pending' ||
            status == 'request_rejected') {
          continue;
        }
        if (!_matchesBranchScope(data, normalized)) continue;
        final proration = _mapProrationForScope(data, normalized);
        if (proration <= 0) continue;
        final obligation = _purchaseOrderObligation(data) * proration;
        if (obligation <= 0) continue;
        final paid = _firstPositive([
          _safeDouble(data['paidAmount']) * proration,
          _safeDouble(data['amountPaid']) * proration,
          paidByPoId[doc.id],
        ]);
        final outstanding = _roundMoney(obligation - paid);
        if (outstanding <= 0) continue;
        payable += outstanding;
        count++;
      }
      return _PayableResult(
        _roundMoney(payable + expenseOnlyPayables),
        count + expenseOnlyCount,
      );
    } catch (e) {
      debugPrint('FinancialStatementService supplier payable error: $e');
      return const _PayableResult(0, 0);
    }
  }

  Future<double> _payrollPayableAsOf(
    List<String> branchIds,
    DateTime asOf,
    List<ExpenseModel> expenses,
  ) async {
    try {
      final normalized = ExpenseService.normalizeBranchIds(branchIds);
      final paidByRunId = <String, double>{};
      for (final expense in expenses) {
        if (!_isPayrollExpense(expense)) continue;
        if (ExpenseService.isCancelledOrVoided(expense)) continue;
        final runId = _stringFromDynamic(_expenseLinkedId(expense));
        if (runId.isEmpty) continue;
        final proration = _expenseProrationForScope(expense, normalized);
        if (proration <= 0) continue;
        final paid = expense.paymentHistory
                .where((payment) => !payment.paidAt.isAfter(asOf))
                .fold<double>(0, (runningSum, payment) => runningSum + payment.amount) *
            proration;
        paidByRunId[runId] = (paidByRunId[runId] ?? 0) + paid;
      }

      final List<QueryDocumentSnapshot<Map<String, dynamic>>> allPayrollDocs = [];
      QueryDocumentSnapshot<Map<String, dynamic>>? lastDoc;
      bool hasMore = true;
      const int pageSize = 500;

      while (hasMore) {
        Query<Map<String, dynamic>> query = _db
            .collection('payroll_runs')
            .orderBy('periodEnd')
            .where('periodEnd', isLessThanOrEqualTo: Timestamp.fromDate(asOf))
            .limit(pageSize);

        if (lastDoc != null) {
          query = query.startAfterDocument(lastDoc);
        }

        try {
          final pageSnap = await query.get();
          if (pageSnap.docs.isEmpty) {
            hasMore = false;
          } else {
            allPayrollDocs.addAll(pageSnap.docs);
            lastDoc = pageSnap.docs.last;
            if (pageSnap.docs.length < pageSize) {
              hasMore = false;
            }
          }
        } catch (e) {
          // If compound query index is missing, fallback to standard paginated scan
          Query<Map<String, dynamic>> fallbackQuery =
              _db.collection('payroll_runs').limit(pageSize);
          if (lastDoc != null) {
            fallbackQuery = fallbackQuery.startAfterDocument(lastDoc);
          }
          final fallbackSnap = await fallbackQuery.get();
          if (fallbackSnap.docs.isEmpty) {
            hasMore = false;
          } else {
            allPayrollDocs.addAll(fallbackSnap.docs);
            lastDoc = fallbackSnap.docs.last;
            if (fallbackSnap.docs.length < pageSize) {
              hasMore = false;
            }
          }
        }
      }

      double payable = 0;
      for (final doc in allPayrollDocs) {
        final data = doc.data();
        if (_isVoidPayableStatus(data)) continue;
        if (!_matchesBranchScope(data, normalized)) continue;
        final periodEnd = _payrollPeriodEnd(data);
        if (periodEnd == null || periodEnd.isAfter(asOf)) continue;
        final amount = _firstPositive([
              data['adjustedTotalNetPay'],
              data['totalNetPay'],
            ]) *
            _mapProrationForScope(data, normalized);
        final paid = paidByRunId[doc.id] ?? 0;
        final outstanding = _roundMoney(amount - paid);
        if (outstanding > 0) payable += outstanding;
      }

      payable += await _openPayrollAccrualAsOf(
        branchIds: normalized,
        asOf: asOf,
        expenses: expenses,
        payrollRuns: allPayrollDocs,
      );
      return _roundMoney(payable);
    } catch (e) {
      debugPrint('FinancialStatementService payroll payable error: $e');
      return 0;
    }
  }

  Future<double> _openPayrollAccrualAsOf({
    required List<String> branchIds,
    required DateTime asOf,
    required List<ExpenseModel> expenses,
    required Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> payrollRuns,
  }) async {
    final monthStart = DateTime(asOf.year, asOf.month, 1);
    final yearMonth = _yearMonthKey(monthStart);

    final hasClosedRunForMonth = payrollRuns.any((doc) {
      final data = doc.data();
      if (_isVoidPayableStatus(data)) return false;
      if (!_matchesBranchScope(data, branchIds)) return false;
      if (_safeInt(data['month']) != asOf.month ||
          _safeInt(data['year']) != asOf.year) {
        return false;
      }
      final periodEnd = _payrollPeriodEnd(data);
      return periodEnd != null && !periodEnd.isAfter(asOf);
    });
    if (hasClosedRunForMonth) return 0;

    final pnl = await ProfitLossService().getPnLSnapshot(
      branchIds,
      monthStart,
      asOf,
    );
    final accruedPayroll = pnl.totalLabourCost;
    if (accruedPayroll <= 0) return 0;

    double paidForThisPayrollMonth = 0;
    for (final expense in expenses) {
      if (!_isPayrollExpense(expense)) continue;
      if (ExpenseService.isCancelledOrVoided(expense)) continue;
      if (!_payrollExpenseBelongsToMonth(expense, yearMonth, monthStart)) {
        continue;
      }
      final proration = _expenseProrationForScope(expense, branchIds);
      if (proration <= 0) continue;
      for (final payment in expense.paymentHistory) {
        if (payment.paidAt.isBefore(monthStart) ||
            payment.paidAt.isAfter(asOf)) {
          continue;
        }
        paidForThisPayrollMonth += payment.amount * proration;
      }
    }

    return _roundMoney(
      (accruedPayroll - paidForThisPayrollMonth)
          .clamp(0.0, double.infinity)
          .toDouble(),
    );
  }

  bool _payrollExpenseBelongsToMonth(
    ExpenseModel expense,
    String yearMonth,
    DateTime monthStart,
  ) {
    final monthTags = expense.tags
        .map((tag) => tag.toLowerCase().trim())
        .where(_isYearMonthTag)
        .toSet();
    if (monthTags.isNotEmpty) return monthTags.contains(yearMonth);

    if (expense.startDate.year == monthStart.year &&
        expense.startDate.month == monthStart.month) {
      return true;
    }
    final lastPaid = expense.lastPaidDate;
    return lastPaid != null &&
        lastPaid.year == monthStart.year &&
        lastPaid.month == monthStart.month;
  }

  bool _isYearMonthTag(String value) {
    return RegExp(r'^\d{4}-\d{2}$').hasMatch(value);
  }

  String _yearMonthKey(DateTime value) {
    return '${value.year}-${value.month.toString().padLeft(2, '0')}';
  }

  _PaymentBreakdown _paymentBreakdownForOrder(
    Map<String, dynamic> order,
    AggregatorOrderCharge charge,
  ) {
    final breakdown = _PaymentBreakdown();
    final payments = order['payments'];
    if (payments is Iterable && payments.isNotEmpty) {
      for (final rawPayment in payments) {
        _addPaymentToBreakdown(rawPayment, breakdown);
      }
      return breakdown;
    }

    final paidAmount = _firstPositive([
      order['paidAmount'],
      order['amountPaid'],
      order['collectedAmount'],
    ]);
    final total = paidAmount > 0 ? paidAmount : _orderTotal(order);
    if (total <= 0) return breakdown;

    if (charge.isAggregator) {
      if (_isAggregatorSettled(order)) {
        breakdown.aggregator += charge.netReceivableFromAggregator;
      }
      return breakdown;
    }

    if (!_isPaidOrder(order)) return breakdown;
    _addAmountByMethod(_paymentMethod(order), total, breakdown);
    return breakdown;
  }

  void _addPaymentToBreakdown(dynamic rawPayment, _PaymentBreakdown breakdown) {
    if (rawPayment is! Map) return;
    final payment = Map<String, dynamic>.from(rawPayment);
    final nested = payment['payments'];
    if (nested is Iterable && nested.isNotEmpty) {
      for (final rawNested in nested) {
        _addPaymentToBreakdown(rawNested, breakdown);
      }
      return;
    }

    final amount = _firstPositive([
      payment['appliedAmount'],
      _safeDouble(payment['amount']) - _safeDouble(payment['change']),
      payment['amount'],
    ]);
    if (amount <= 0) return;
    _addAmountByMethod(payment['method']?.toString() ?? '', amount, breakdown);
  }

  void _addAmountByMethod(
    String rawMethod,
    double amount,
    _PaymentBreakdown breakdown,
  ) {
    final method = rawMethod.toLowerCase().trim();
    if (method.contains('cash') || method == 'cod') {
      breakdown.cash += amount;
    } else if (method.contains('card') ||
        method.contains('visa') ||
        method.contains('master') ||
        method.contains('debit') ||
        method.contains('credit')) {
      breakdown.card += amount;
    } else if (method.contains('aggregator') ||
        method.contains('talabat') ||
        method.contains('snoonu') ||
        method.contains('rafeeq') ||
        method.contains('keeta')) {
      breakdown.aggregator += amount;
    } else if (method.contains('wallet') ||
        method.contains('loyalty') ||
        method.contains('points')) {
      breakdown.wallet += amount;
    } else if (method.contains('online') ||
        method.contains('bank') ||
        method.contains('tap') ||
        method.contains('stripe') ||
        method.contains('upi')) {
      breakdown.online += amount;
    } else if (method.isEmpty) {
      breakdown.cash += amount;
    } else {
      breakdown.other += amount;
    }
  }

  bool isRevenueOrder(Map<String, dynamic> data) => _isRevenueOrder(data);

  bool _isRevenueOrder(Map<String, dynamic> data) {
    return AppConstants.isRevenueOrder(data);
  }

  bool _isPaidOrder(Map<String, dynamic> data) {
    final paymentStatus =
        data['paymentStatus']?.toString().toLowerCase().trim() ?? '';
    final status = _status(data);
    if (data['isPaid'] == true ||
        paymentStatus == 'paid' ||
        paymentStatus == 'settled') {
      return true;
    }
    if (paymentStatus == 'unpaid' ||
        paymentStatus == 'pending' ||
        paymentStatus == 'partial') {
      return false;
    }
    return status == 'paid' || status == 'collected' || status == 'delivered';
  }

  bool _isAggregatorSettled(Map<String, dynamic> data) {
    if (data['aggregatorSettled'] == true ||
        data['aggregatorPaidOut'] == true) {
      return true;
    }
    final settlement = [
      data['aggregatorSettlementStatus'],
      data['settlementStatus'],
      data['aggregatorPaymentStatus'],
    ].map((v) => v?.toString().toLowerCase().trim() ?? '').join(' ');
    return settlement.contains('settled') ||
        settlement.contains('paid_out') ||
        settlement.contains('remitted');
  }

  double _orderOutstandingAmount(Map<String, dynamic> data) {
    if (_isPaidOrder(data)) return 0;
    final total = _orderTotal(data);
    final paidFromPayments = _paymentBreakdownTotal(data['payments']);
    final paid = _firstPositive([
      data['paidAmount'],
      data['amountPaid'],
      data['collectedAmount'],
      paidFromPayments,
    ]);
    return _roundMoney((total - paid).clamp(0, double.infinity));
  }

  double _paymentBreakdownTotal(dynamic payments) {
    if (payments is! Iterable) return 0;
    double total = 0;
    for (final raw in payments) {
      if (raw is! Map) continue;
      final data = Map<String, dynamic>.from(raw);
      final nested = data['payments'];
      if (nested is Iterable && nested.isNotEmpty) {
        total += _paymentBreakdownTotal(nested);
      } else {
        total += _firstPositive([
          data['appliedAmount'],
          _safeDouble(data['amount']) - _safeDouble(data['change']),
          data['amount'],
        ]);
      }
    }
    return _roundMoney(total);
  }

  double _purchaseOrderObligation(Map<String, dynamic> data) {
    final lineItems = (data['lineItems'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item));
    double receivedTotal = 0;
    for (final item in lineItems) {
      final receivedQty = _safeDouble(item['receivedQty']);
      final unitCost = _safeDouble(item['unitCost']);
      if (receivedQty > 0 && unitCost > 0) {
        receivedTotal += receivedQty * unitCost;
      }
    }
    if (receivedTotal > 0) return _roundMoney(receivedTotal);
    final status = _status(data);
    if (status == 'partial') return 0;
    return _orderTotal(data);
  }

  bool _isPayrollExpense(ExpenseModel expense) {
    final sourceType =
        expense.extraFields['sourceType']?.toString().toLowerCase() ?? '';
    return sourceType == 'payroll' ||
        expense.category == ExpenseCategory.salaries ||
        expense.tags.any((tag) => tag.toLowerCase() == 'payroll') ||
        (expense.extraFields['linkedPayrollRunId']?.toString().isNotEmpty ??
            false) ||
        expense.id.startsWith('payroll_');
  }

  bool _isSupplierPurchaseExpense(ExpenseModel expense) {
    final tags = expense.tags.map((tag) => tag.toLowerCase()).toSet();
    final sourceType =
        expense.extraFields['sourceType']?.toString().toLowerCase() ?? '';
    final payableSource =
        expense.extraFields['payableSource']?.toString().toLowerCase() ?? '';
    return sourceType == 'purchase_order' ||
        sourceType == 'direct_receive' ||
        sourceType == 'supplier_direct_receive' ||
        payableSource == 'procurement' ||
        tags.contains('purchase_order') ||
        tags.contains('supplier') ||
        tags.contains('direct_receive') ||
        (expense.extraFields['linkedPurchaseOrderId']?.toString().isNotEmpty ??
            false) ||
        (expense.extraFields['linkedDirectReceiveId']?.toString().isNotEmpty ??
            false) ||
        expense.id.startsWith('po_') ||
        expense.vendorName?.toLowerCase().contains('supplier') == true;
  }

  dynamic _expenseLinkedId(ExpenseModel expense) {
    final linkedPayroll = expense.extraFields['linkedPayrollRunId'];
    if (linkedPayroll != null && linkedPayroll.toString().trim().isNotEmpty) {
      return linkedPayroll;
    }
    final linkedPo = expense.extraFields['linkedPurchaseOrderId'];
    if (linkedPo != null && linkedPo.toString().trim().isNotEmpty) {
      return linkedPo;
    }
    if (expense.id.startsWith('payroll_')) return expense.id.substring(8);
    if (expense.id.startsWith('po_')) return expense.id.substring(3);
    return null;
  }

  DateTime? _payrollPeriodEnd(Map<String, dynamic> data) {
    if (data.containsKey('endDate') && data['endDate'] != null) {
      final dateVal = _date(data['endDate']);
      if (dateVal != null) return dateVal;
    }
    final month = _safeInt(data['month']);
    final year = _safeInt(data['year']);
    if (month <= 0 || year <= 0) return _date(data['runAt']);
    return DateTime(year, month + 1, 0, 23, 59, 59);
  }

  bool _matchesBranchScope(Map<String, dynamic> data, List<String> branchIds) {
    if (branchIds.isEmpty) return true;
    final docBranchIds = _branchIdsFromData(data);
    if (docBranchIds.isEmpty) return false;
    return docBranchIds.any(branchIds.contains);
  }

  double _expenseProrationForScope(
    ExpenseModel expense,
    List<String> branchIds,
  ) {
    final normalized = ExpenseService.normalizeBranchIds(branchIds);
    if (normalized.isEmpty) return 1.0;
    return ExpenseService.prorationFactorForBranches(
      expense.branchIds,
      normalized,
    );
  }

  double _mapProrationForScope(
    Map<String, dynamic> data,
    List<String> branchIds,
  ) {
    final normalized = ExpenseService.normalizeBranchIds(branchIds);
    if (normalized.isEmpty) return 1.0;
    final docBranchIds = _branchIdsFromData(data);
    if (docBranchIds.isEmpty) return 0.0;
    final overlap = docBranchIds.where(normalized.contains).length;
    return overlap == 0 ? 0.0 : overlap / docBranchIds.length;
  }

  List<String> _branchIdsFromData(Map<String, dynamic> data) {
    final ids = <String>{};
    final raw = data['branchIds'];
    if (raw is Iterable) {
      ids.addAll(
          raw.map((id) => id.toString().trim()).where((id) => id.isNotEmpty));
    }
    return ids.toList()..sort();
  }

  bool _isVoidPayableStatus(Map<String, dynamic> data) {
    final status = _status(data);
    return status == 'cancelled' ||
        status == 'canceled' ||
        status == 'deleted' ||
        status == 'void' ||
        status == 'voided' ||
        status == 'rejected';
  }

  String _status(Map<String, dynamic> data) {
    return (data['status'] ?? data['orderStatus'] ?? '')
        .toString()
        .toLowerCase()
        .trim()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
  }

  String _paymentMethod(Map<String, dynamic> data) {
    return [
      data['paymentMethod'],
      data['payment_mode'],
      data['paymentType'],
      data['payment_method'],
    ].map((v) => v?.toString().toLowerCase() ?? '').join(' ');
  }

  double _orderTotal(Map<String, dynamic> data) {
    return _firstPositive([
      data['totalAmount'],
      data['grandTotal'],
      data['finalTotal'],
      data['netTotal'],
      data['amount'],
      data['total'],
    ]);
  }

  double _firstPositive(Iterable<dynamic> values) {
    for (final value in values) {
      final parsed = _safeDouble(value);
      if (parsed > 0) return parsed;
    }
    return 0;
  }

  double? _firstPresentDouble(Iterable<dynamic> values) {
    for (final value in values) {
      if (value is num) return value.toDouble();
      if (value is String) {
        final trimmed = value.replaceAll(',', '').trim();
        if (trimmed.isEmpty) continue;
        final parsed = double.tryParse(trimmed);
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  double _safeDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim()) ?? 0;
    }
    return 0;
  }

  int _safeInt(dynamic value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  DateTime? _date(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  String _stringFromDynamic(dynamic value) => value?.toString().trim() ?? '';

  double _roundMoney(double value) => double.parse(value.toStringAsFixed(2));

  static bool _isFullCalendarMonth(DateTime start, DateTime end) {
    if (start.year != end.year || start.month != end.month) return false;
    if (start.day != 1) return false;
    final lastDay = DateTime(end.year, end.month + 1, 0).day;
    return end.day == lastDay;
  }

  static String _cacheKey(List<String> branchIds, int year, int month) {
    final sorted = List<String>.from(branchIds)..sort();
    final key = sorted.isEmpty ? 'all' : sorted.join('_');
    return '${key}_${year}_$month';
  }

  Future<_CacheCashAnchor?> _findLatestCashAnchor(
    List<String> branchIds,
    DateTime asOf,
  ) async {
    try {
      var cursor = DateTime(asOf.year, asOf.month - 1, 1);
      for (var i = 0; i < 12; i++) {
        final cacheId = _cacheKey(branchIds, cursor.year, cursor.month);
        final cacheDoc = await _db.collection('financial_statement_cache').doc(cacheId).get();
        if (cacheDoc.exists) {
          final data = cacheDoc.data()!;
          final endingCash = (data['cashFlow']?['endingCashBalance'] as num?)?.toDouble() ?? 0.0;
          final startOfPlayForward = DateTime(cursor.year, cursor.month + 1, 1);
          return _CacheCashAnchor(
            endingCashBalance: endingCash,
            playForwardStart: TimeUtils.startOfRestaurantDay(startOfPlayForward),
          );
        }
        cursor = DateTime(cursor.year, cursor.month - 1, 1);
      }
    } catch (e) {
      debugPrint('FinancialStatementService _findLatestCashAnchor error: $e');
    }
    return null;
  }

  Map<String, dynamic> cashFlowToMap(CashFlowStatement cf) => {
    'beginningCashBalance': cf.beginningCashBalance,
    'cashCollections': cf.cashCollections,
    'cardCollections': cf.cardCollections,
    'onlineCollections': cf.onlineCollections,
    'walletCollections': cf.walletCollections,
    'aggregatorCollections': cf.aggregatorCollections,
    'otherCollections': cf.otherCollections,
    'totalOperatingCashInflow': cf.totalOperatingCashInflow,
    'paidOperatingExpenses': cf.paidOperatingExpenses,
    'paidSupplierPurchases': cf.paidSupplierPurchases,
    'paidPayroll': cf.paidPayroll,
    'totalOperatingCashOutflow': cf.totalOperatingCashOutflow,
    'netCashFromOperations': cf.netCashFromOperations,
    'netCashFromInvesting': cf.netCashFromInvesting,
    'netCashFromFinancing': cf.netCashFromFinancing,
    'netChangeInCash': cf.netChangeInCash,
    'endingCashBalance': cf.endingCashBalance,
    'registerCashBalance': cf.registerCashBalance,
    'registerVariance': cf.registerVariance,
    'aggregatorDeductionsWithheld': cf.aggregatorDeductionsWithheld,
    'aggregatorReceivableCreated': cf.aggregatorReceivableCreated,
    'cashCollectionOrderCount': cf.cashCollectionOrderCount,
    'expensePaymentCount': cf.expensePaymentCount,
    'reconciliationDiscrepancy': cf.reconciliationDiscrepancy,
  };

  CashFlowStatement cashFlowFromMap(Map<String, dynamic> map) => CashFlowStatement(
    beginningCashBalance: (map['beginningCashBalance'] as num?)?.toDouble() ?? 0,
    cashCollections: (map['cashCollections'] as num?)?.toDouble() ?? 0,
    cardCollections: (map['cardCollections'] as num?)?.toDouble() ?? 0,
    onlineCollections: (map['onlineCollections'] as num?)?.toDouble() ?? 0,
    walletCollections: (map['walletCollections'] as num?)?.toDouble() ?? 0,
    aggregatorCollections: (map['aggregatorCollections'] as num?)?.toDouble() ?? 0,
    otherCollections: (map['otherCollections'] as num?)?.toDouble() ?? 0,
    totalOperatingCashInflow: (map['totalOperatingCashInflow'] as num?)?.toDouble() ?? 0,
    paidOperatingExpenses: (map['paidOperatingExpenses'] as num?)?.toDouble() ?? 0,
    paidSupplierPurchases: (map['paidSupplierPurchases'] as num?)?.toDouble() ?? 0,
    paidPayroll: (map['paidPayroll'] as num?)?.toDouble() ?? 0,
    totalOperatingCashOutflow: (map['totalOperatingCashOutflow'] as num?)?.toDouble() ?? 0,
    netCashFromOperations: (map['netCashFromOperations'] as num?)?.toDouble() ?? 0,
    netCashFromInvesting: (map['netCashFromInvesting'] as num?)?.toDouble() ?? 0,
    netCashFromFinancing: (map['netCashFromFinancing'] as num?)?.toDouble() ?? 0,
    netChangeInCash: (map['netChangeInCash'] as num?)?.toDouble() ?? 0,
    endingCashBalance: (map['endingCashBalance'] as num?)?.toDouble() ?? 0,
    registerCashBalance: (map['registerCashBalance'] as num?)?.toDouble() ?? 0,
    registerVariance: (map['registerVariance'] as num?)?.toDouble() ?? 0,
    aggregatorDeductionsWithheld: (map['aggregatorDeductionsWithheld'] as num?)?.toDouble() ?? 0,
    aggregatorReceivableCreated: (map['aggregatorReceivableCreated'] as num?)?.toDouble() ?? 0,
    cashCollectionOrderCount: (map['cashCollectionOrderCount'] as num?)?.toInt() ?? 0,
    expensePaymentCount: (map['expensePaymentCount'] as num?)?.toInt() ?? 0,
    reconciliationDiscrepancy: (map['reconciliationDiscrepancy'] as num?)?.toDouble() ?? 0,
  );

  Map<String, dynamic> balanceSheetToMap(BalanceSheetStatement bs) => {
    'asOf': Timestamp.fromDate(bs.asOf),
    'cashAndCashEquivalents': bs.cashAndCashEquivalents,
    'accountsReceivable': bs.accountsReceivable,
    'aggregatorReceivable': bs.aggregatorReceivable,
    'inventoryValue': bs.inventoryValue,
    'otherCurrentAssets': bs.otherCurrentAssets,
    'totalAssets': bs.totalAssets,
    'accountsPayable': bs.accountsPayable,
    'supplierPayable': bs.supplierPayable,
    'payrollPayable': bs.payrollPayable,
    'accruedExpenses': bs.accruedExpenses,
    'totalLiabilities': bs.totalLiabilities,
    'currentPeriodNetIncome': bs.currentPeriodNetIncome,
    'retainedEarningsEstimate': bs.retainedEarningsEstimate,
    'ownerEquity': bs.ownerEquity,
    'totalEquity': bs.totalEquity,
    'balanceCheck': bs.balanceCheck,
    'openCustomerInvoiceCount': bs.openCustomerInvoiceCount,
    'openSupplierDocumentCount': bs.openSupplierDocumentCount,
  };

  BalanceSheetStatement balanceSheetFromMap(Map<String, dynamic> map) => BalanceSheetStatement(
    asOf: (map['asOf'] as Timestamp?)?.toDate() ?? DateTime.now(),
    cashAndCashEquivalents: (map['cashAndCashEquivalents'] as num?)?.toDouble() ?? 0,
    accountsReceivable: (map['accountsReceivable'] as num?)?.toDouble() ?? 0,
    aggregatorReceivable: (map['aggregatorReceivable'] as num?)?.toDouble() ?? 0,
    inventoryValue: (map['inventoryValue'] as num?)?.toDouble() ?? 0,
    otherCurrentAssets: (map['otherCurrentAssets'] as num?)?.toDouble() ?? 0,
    totalAssets: (map['totalAssets'] as num?)?.toDouble() ?? 0,
    accountsPayable: (map['accountsPayable'] as num?)?.toDouble() ?? 0,
    supplierPayable: (map['supplierPayable'] as num?)?.toDouble() ?? 0,
    payrollPayable: (map['payrollPayable'] as num?)?.toDouble() ?? 0,
    accruedExpenses: (map['accruedExpenses'] as num?)?.toDouble() ?? 0,
    totalLiabilities: (map['totalLiabilities'] as num?)?.toDouble() ?? 0,
    currentPeriodNetIncome: (map['currentPeriodNetIncome'] as num?)?.toDouble() ?? 0,
    retainedEarningsEstimate: (map['retainedEarningsEstimate'] as num?)?.toDouble() ?? 0,
    ownerEquity: (map['ownerEquity'] as num?)?.toDouble() ?? 0,
    totalEquity: (map['totalEquity'] as num?)?.toDouble() ?? 0,
    balanceCheck: (map['balanceCheck'] as num?)?.toDouble() ?? 0,
    openCustomerInvoiceCount: (map['openCustomerInvoiceCount'] as num?)?.toInt() ?? 0,
    openSupplierDocumentCount: (map['openSupplierDocumentCount'] as num?)?.toInt() ?? 0,
  );
}

class _PayableResult {
  final double amount;
  final int count;

  const _PayableResult(this.amount, this.count);
}

/// BS-1 FIX: Result of paginated receivable computation.
class _ReceivableResult {
  final double customerReceivable;
  final double aggregatorReceivable;
  final int openInvoiceCount;

  const _ReceivableResult(
    this.customerReceivable,
    this.aggregatorReceivable,
    this.openInvoiceCount,
  );
}

class _InventoryLedgerPoint {
  final DateTime date;
  final double balanceAfter;
  final double unitCost;

  const _InventoryLedgerPoint({
    required this.date,
    required this.balanceAfter,
    required this.unitCost,
  });
}

class _CacheCashAnchor {
  final double endingCashBalance;
  final DateTime playForwardStart;

  const _CacheCashAnchor({
    required this.endingCashBalance,
    required this.playForwardStart,
  });
}
