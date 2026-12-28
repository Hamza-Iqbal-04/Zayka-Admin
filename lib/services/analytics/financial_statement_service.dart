import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Models/IngredientModel.dart';
import '../../Models/expense_model.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../../utils/currency_formatter.dart';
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
  bool get recipeStockControlEnabled =>
      balanceSheet.recipeStockControlEnabled &&
      incomeStatement.recipeStockControlEnabled;
  bool get inventoryBasisReliable => balanceSheet.inventoryBasisReliable;
  bool get isCogsReliable => incomeStatement.isCogsReliable;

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
  /// Sum of POS register paid-ins in range (operating drawer cash adjustment).
  final double registerPaidIns;
  /// Sum of POS register paid-outs in range (operating drawer cash adjustment).
  final double registerPaidOuts;
  /// Sum of POS register cash drops in range (drawer-to-safe transfers).
  final double registerCashDrops;
  final double aggregatorDeductionsWithheld;
  final double aggregatorReceivableCreated;
  final int cashCollectionOrderCount;
  final int expensePaymentCount;
  final double reconciliationDiscrepancy;
  final List<String> warnings;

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
    this.registerPaidIns = 0,
    this.registerPaidOuts = 0,
    this.registerCashDrops = 0,
    required this.aggregatorDeductionsWithheld,
    required this.aggregatorReceivableCreated,
    required this.cashCollectionOrderCount,
    required this.expensePaymentCount,
    this.reconciliationDiscrepancy = 0,
    this.warnings = const [],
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
        registerPaidIns: 0,
        registerPaidOuts: 0,
        registerCashDrops: 0,
        aggregatorDeductionsWithheld: 0,
        aggregatorReceivableCreated: 0,
        cashCollectionOrderCount: 0,
        expensePaymentCount: 0,
        reconciliationDiscrepancy: 0,
        warnings: [],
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
  /// Collected output tax/VAT liability less recorded tax remittances as of [asOf].
  final double taxPayable;
  /// Collected staff tips liability less recorded tip payouts as of [asOf].
  final double tipsPayable;
  final double totalLiabilities;
  final double currentPeriodNetIncome;
  final double retainedEarningsEstimate;
  final double ownerEquity;
  final double totalEquity;
  final double balanceCheck;
  final int openCustomerInvoiceCount;
  final int openSupplierDocumentCount;
  final double walletPointsLiability;
  final double companyPrepaidWalletBalance;
  /// False when recipe stock control is disabled (purchase-only inventory) or
  /// when historical inventory-as-of lookup fell back/failed.
  final bool inventoryBasisReliable;
  /// Whether `supply_chain.recipes` stock control is enabled.
  final bool recipeStockControlEnabled;
  /// True when the historical inventory-as-of ledger query failed.
  final bool inventoryAsOfFallbackUsed;
  final List<String> warnings;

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
    this.taxPayable = 0.0,
    this.tipsPayable = 0.0,
    required this.totalLiabilities,
    required this.currentPeriodNetIncome,
    required this.retainedEarningsEstimate,
    required this.ownerEquity,
    required this.totalEquity,
    required this.balanceCheck,
    required this.openCustomerInvoiceCount,
    required this.openSupplierDocumentCount,
    this.walletPointsLiability = 0.0,
    this.companyPrepaidWalletBalance = 0.0,
    this.inventoryBasisReliable = true,
    this.recipeStockControlEnabled = true,
    this.inventoryAsOfFallbackUsed = false,
    this.warnings = const [],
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
      taxPayable: 0,
      tipsPayable: 0,
      totalLiabilities: 0,
      currentPeriodNetIncome: 0,
      retainedEarningsEstimate: 0,
      ownerEquity: 0,
      totalEquity: 0,
      balanceCheck: 0,
      openCustomerInvoiceCount: 0,
      openSupplierDocumentCount: 0,
      walletPointsLiability: 0,
      companyPrepaidWalletBalance: 0,
      inventoryBasisReliable: true,
      recipeStockControlEnabled: true,
      inventoryAsOfFallbackUsed: false,
      warnings: const [],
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

  double get cashEquivalentTotal =>
      cash + card + online + aggregator + other;

  double get total => cash + card + online + wallet + aggregator + other;

  void scale(double factor) {
    final safe = factor.isFinite ? factor.clamp(0.0, 1.0).toDouble() : 0.0;
    cash *= safe;
    card *= safe;
    online *= safe;
    wallet *= safe;
    aggregator *= safe;
    other *= safe;
  }
}

class FinancialStatementService {
  static const int _kCacheSchemaVersion = 2;
  static const int _kStockMovementFallbackMaxPages = 5;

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
      final now = TimeUtils.nowQatar();
      final endInTz = TimeUtils.getRestaurantTime(endOfDay);
      final isCompleted = isFullMonth &&
          (endInTz.year < now.year ||
              (endInTz.year == now.year && endInTz.month < now.month));

      final startInTz = TimeUtils.getRestaurantTime(startOfDay);
      final cacheId =
          _cacheKey(normalizedBranchIds, startInTz.year, startInTz.month);
      final cacheRef = _db.collection('financial_statement_cache').doc(cacheId);

      if (isCompleted) {
        try {
          final cacheSnap = await cacheRef.get();
          if (cacheSnap.exists) {
            final data = cacheSnap.data()!;
            final schemaVersion = _safeInt(data['schemaVersion']);
            final inc = data['incomeStatement'];
            final cf = data['cashFlow'];
            final bs = data['balanceSheet'];
            if (schemaVersion == _kCacheSchemaVersion &&
                inc is Map &&
                cf is Map &&
                bs is Map) {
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
        _fetchOrderDocsForRange(
          normalizedBranchIds,
          startOfDay,
          endOfDay,
        ),
        _fetchExpensesForScope(normalizedBranchIds),
      ]);

      final configs = results[0] as List<AggregatorConfig>;
      final periodOrderDocs =
          results[1] as List<QueryDocumentSnapshot<Map<String, dynamic>>>;
      final periodOrders = periodOrderDocs
          .map((doc) => <String, dynamic>{'docId': doc.id, ...doc.data()})
          .toList();
      final expenseDocs = results[2] as List<ExpenseModel>;

      // Reuse already-loaded order docs inside P&L to eliminate duplicate Scans.
      final pnl = await ProfitLossService().getPnLSnapshot(
        normalizedBranchIds,
        startOfDay,
        endOfDay,
        preloadedOrders: periodOrderDocs,
      );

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
        start: startOfDay,
        asOf: endOfDay,
        pnl: pnl,
        endingCashBalance: cashFlow.endingCashBalance,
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
            'schemaVersion': _kCacheSchemaVersion,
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
    final warnings = <String>[];
    final beginningCash = await _cashEquivalentBalanceAsOf(
      start.subtract(const Duration(microseconds: 1)),
      branchIds,
      configs,
      expenseDocs: expenseDocs,
      warnings: warnings,
    );
    final endingCash = await _cashEquivalentBalanceAsOf(
      end,
      branchIds,
      configs,
      expenseDocs: expenseDocs,
      warnings: warnings,
    );
    final registerCash = await _cashBalanceAsOf(end, branchIds, warnings: warnings);
    final registerActivity = await _registerActivityForRange(
      start: start,
      end: end,
      branchIds: branchIds,
      warnings: warnings,
    );
    final registerVariance = registerActivity.variance;
    if (registerActivity.paidIns > 0 ||
        registerActivity.paidOuts > 0 ||
        registerActivity.cashDrops > 0) {
      warnings.add(
        'POS register drawer adjustments in period: '
        'paid-ins ${registerActivity.paidIns.toStringAsFixed(2)}, '
        'paid-outs ${registerActivity.paidOuts.toStringAsFixed(2)}, '
        'cash drops ${registerActivity.cashDrops.toStringAsFixed(2)}.',
      );
    }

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
      if (payments.cashEquivalentTotal > 0 || payments.wallet > 0) {
        collections.cash += payments.cash;
        collections.card += payments.card;
        collections.online += payments.online;
        collections.wallet += payments.wallet;
        collections.aggregator += payments.aggregator;
        collections.other += payments.other;
        if (payments.cashEquivalentTotal > 0) {
          cashCollectionOrderCount++;
        }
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

    // Exclude non-cash loyalty/points/wallet redemptions from Cash & Cash Equivalents inflow.
    final inflow = _roundMoney(collections.cashEquivalentTotal);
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
      registerPaidIns: registerActivity.paidIns,
      registerPaidOuts: registerActivity.paidOuts,
      registerCashDrops: registerActivity.cashDrops,
      aggregatorDeductionsWithheld: _roundMoney(aggregatorDeductionsWithheld),
      aggregatorReceivableCreated: _roundMoney(aggregatorReceivableCreated),
      cashCollectionOrderCount: cashCollectionOrderCount,
      expensePaymentCount: expensePaymentCount,
      reconciliationDiscrepancy: reconciliationDiscrepancy,
      warnings: warnings,
    );
  }

  Future<BalanceSheetStatement> _buildBalanceSheet({
    required List<String> branchIds,
    required DateTime start,
    required DateTime asOf,
    required ProfitLossSnapshot pnl,
    required double endingCashBalance,
    required List<ExpenseModel> expenseDocs,
    required List<AggregatorConfig> configs,
  }) async {
    final warnings = <String>[];
    // ── BS-1 FIX: Use receivable-focused queries instead of fetching all
    // historical orders with a hard 5000-doc limit. This ensures no
    // receivables are missed for high-volume businesses.
    final receivableResult = await _computeReceivablesAsOf(
      branchIds: branchIds,
      asOf: asOf,
      configs: configs,
      warnings: warnings,
    );
    final customerReceivable = receivableResult.customerReceivable;
    final aggregatorReceivable = receivableResult.aggregatorReceivable;
    final openCustomerInvoices = receivableResult.openInvoiceCount;

    final settledTaxAndTips = _settledTaxAndTipsAsOf(expenseDocs, asOf, branchIds);
    final taxPayable = _roundMoney(
      (receivableResult.collectedTax - settledTaxAndTips.taxSettled)
          .clamp(0.0, double.infinity)
          .toDouble(),
    );
    final tipsPayable = _roundMoney(
      (receivableResult.collectedTips - settledTaxAndTips.tipsSettled)
          .clamp(0.0, double.infinity)
          .toDouble(),
    );

    final recipeStockControlEnabled = pnl.recipeStockControlEnabled;
    final inventoryResult = await _inventoryValueAsOf(
      branchIds,
      asOf,
      warnings: warnings,
    );
    final inventoryValue = inventoryResult.value;
    final inventoryAsOfFallbackUsed = inventoryResult.fallbackUsed;
    final inventoryBasisReliable =
        recipeStockControlEnabled && !inventoryAsOfFallbackUsed;
    if (!recipeStockControlEnabled) {
      warnings.add(
        'Recipe stock control is disabled: Inventory Asset reflects purchases only (not reduced by recipe sales) and may overstate Inventory and Equity until a physical stocktake is performed.',
      );
    }

    final walletBalances = await _fetchWalletBalancesSafe(
      branchIds,
      warnings: warnings,
    );

    final expensePayables = _expensePayablesAsOf(
      expenseDocs,
      asOf,
      branchIds,
    );
    final supplierPayables = await _supplierPayableAsOf(
      branchIds,
      asOf,
      expenseDocs,
      warnings: warnings,
    );
    final payrollPayable = await _payrollPayableAsOf(
      branchIds,
      asOf,
      expenseDocs,
      warnings: warnings,
    );

    final accountsPayable = _roundMoney(
      expensePayables['accountsPayable'] ?? 0,
    );
    final accruedExpenses = _roundMoney(
      expensePayables['accruedExpenses'] ?? 0,
    );

    // Reuse Cash Flow ending cash balance to avoid a duplicate full-history scan.
    final cash = _roundMoney(endingCashBalance);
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
          accruedExpenses +
          taxPayable +
          tipsPayable,
    );

    // ── BS-2 FIX: Compute retained earnings strictly prior to [start] so
    // cross-month periods never double-count and mid-month ranges have no gap.
    final retainedEarnings = await _computeRetainedEarnings(
      branchIds,
      start,
      asOf,
      pnl,
      warnings: warnings,
    );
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
      taxPayable: taxPayable,
      tipsPayable: tipsPayable,
      totalLiabilities: totalLiabilities,
      currentPeriodNetIncome: _roundMoney(pnl.netProfit),
      retainedEarningsEstimate: retainedEarnings,
      ownerEquity: retainedEarnings,
      totalEquity: totalEquity,
      balanceCheck: balanceCheck,
      openCustomerInvoiceCount: openCustomerInvoices,
      openSupplierDocumentCount: supplierPayables.count,
      walletPointsLiability: walletBalances.walletPointsLiability,
      companyPrepaidWalletBalance: walletBalances.companyPrepaidWalletBalance,
      inventoryBasisReliable: inventoryBasisReliable,
      recipeStockControlEnabled: recipeStockControlEnabled,
      inventoryAsOfFallbackUsed: inventoryAsOfFallbackUsed,
      warnings: warnings,
    );
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchOrderDocsForRange(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    final normalized = ExpenseService.normalizeBranchIds(branchIds);
    Query<Map<String, dynamic>> base = _db
        .collection(AppConstants.collectionOrders)
        .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(end));

    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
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
    return docsById.values.toList();
  }

  Future<List<Map<String, dynamic>>> _fetchOrdersForRange(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    final docs = await _fetchOrderDocsForRange(branchIds, start, end);
    return docs.map((doc) => <String, dynamic>{'docId': doc.id, ...doc.data()}).toList();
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
    List<String>? warnings,
  }) async {
    try {
      final normalized = ExpenseService.normalizeBranchIds(branchIds);
      double customerReceivable = 0;
      double aggregatorReceivable = 0;
      double collectedTax = 0;
      double collectedTips = 0;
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
            // Accumulate output tax/VAT & staff tips collected (cash-settled or billed)
            // minus proportional refunds so Balance Sheet carries matching liabilities.
            final rawOrderTotal = _orderTotal(data);
            final orderRefund = _firstPositive([
              data['refundAmount'],
              data['refundedAmount'],
            ]).clamp(0.0, rawOrderTotal > 0 ? rawOrderTotal : double.infinity).toDouble();
            final retainedRatio = rawOrderTotal > 0
                ? ((rawOrderTotal - orderRefund) / rawOrderTotal)
                    .clamp(0.0, 1.0)
                    .toDouble()
                : 1.0;
            final orderTax = _firstPositive([
              data['taxAmount'],
              data['vatAmount'],
              data['totalTax'],
            ]);
            final orderTips = _firstPositive([
              data['tipAmount'],
              data['tips'],
              data['driverTip'],
              data['staffTip'],
            ]);
            if (orderTax > 0) collectedTax += orderTax * retainedRatio;
            if (orderTips > 0) collectedTips += orderTips * retainedRatio;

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
        collectedTax: _roundMoney(collectedTax),
        collectedTips: _roundMoney(collectedTips),
      );
    } catch (e) {
      debugPrint('FinancialStatementService receivable computation error: $e');
      warnings?.add('Receivables computation failed; AR values may be incomplete.');
      return const _ReceivableResult(0, 0, 0);
    }
  }

  /// BS-2 FIX: Compute retained earnings strictly prior to [start] (using
  /// restaurant-day boundaries) so cross-month ranges never double-count and
  /// mid-month ranges have no gap.
  Future<double> _computeRetainedEarnings(
    List<String> branchIds,
    DateTime start,
    DateTime asOf,
    ProfitLossSnapshot currentPnl, {
    List<String>? warnings,
  }) async {
    try {
      final startInTz = TimeUtils.getRestaurantTime(start);
      final periodStart = TimeUtils.startOfRestaurantDay(startInTz);
      final priorEnd = TimeUtils.endOfRestaurantDay(
        TimeUtils.restaurantDateTime(
          startInTz.year,
          startInTz.month,
          startInTz.day - 1,
        ),
      );
      final startMonthFirst = TimeUtils.startOfRestaurantDay(
        TimeUtils.restaurantDateTime(startInTz.year, startInTz.month, 1),
      );

      // Look back through business history (up to 10 years max)
      var lookbackStart = TimeUtils.startOfRestaurantDay(
        TimeUtils.restaurantDateTime(startInTz.year - 10, startInTz.month, 1),
      );

      // Short-circuit: determine earliest order date scoped to branches (chunked if > 10)
      final normalizedForEarliest = ExpenseService.normalizeBranchIds(branchIds);
      try {
        DateTime? earliestOrderDate;
        final earliestBase = _db
            .collection(AppConstants.collectionOrders)
            .orderBy('timestamp', descending: false)
            .limit(1);
        if (normalizedForEarliest.isEmpty) {
          final snap = await earliestBase.get();
          if (snap.docs.isNotEmpty) {
            earliestOrderDate = _date(snap.docs.first.data()['timestamp']);
          }
        } else {
          for (var i = 0; i < normalizedForEarliest.length; i += 10) {
            final chunk = normalizedForEarliest.sublist(
              i,
              (i + 10).clamp(0, normalizedForEarliest.length),
            );
            final snap = await earliestBase
                .where('branchIds', arrayContainsAny: chunk)
                .get();
            if (snap.docs.isNotEmpty) {
              final d = _date(snap.docs.first.data()['timestamp']);
              if (d != null &&
                  (earliestOrderDate == null || d.isBefore(earliestOrderDate))) {
                earliestOrderDate = d;
              }
            }
          }
        }
        if (earliestOrderDate != null) {
          final earliestInTz = TimeUtils.getRestaurantTime(earliestOrderDate);
          final earliestMonth = TimeUtils.startOfRestaurantDay(
            TimeUtils.restaurantDateTime(
              earliestInTz.year,
              earliestInTz.month,
              1,
            ),
          );
          if (earliestMonth.isAfter(lookbackStart)) {
            lookbackStart = earliestMonth;
          }
        }
      } catch (e) {
        debugPrint('Earliest order lookup skipped: $e');
      }

      if (!periodStart.isAfter(lookbackStart)) return 0;

      // Full prior calendar months strictly before start's month
      final monthRanges = <({DateTime start, DateTime end, bool fullMonth})>[];
      final lookbackInTz = TimeUtils.getRestaurantTime(lookbackStart);
      var cursor = TimeUtils.restaurantDateTime(
        lookbackInTz.year,
        lookbackInTz.month,
        1,
      );
      final startMonthDate = TimeUtils.restaurantDateTime(
        startInTz.year,
        startInTz.month,
        1,
      );
      while (cursor.isBefore(startMonthDate)) {
        final rangeStart = TimeUtils.startOfRestaurantDay(cursor);
        final lastDay = TimeUtils.restaurantDateTime(
          cursor.year,
          cursor.month + 1,
          0,
        );
        final rangeEnd = TimeUtils.endOfRestaurantDay(lastDay);
        monthRanges.add((start: rangeStart, end: rangeEnd, fullMonth: true));
        cursor = TimeUtils.restaurantDateTime(cursor.year, cursor.month + 1, 1);
      }

      // If start is mid-month, include the partial prior slice [1st .. start - 1 day]
      if (startInTz.day > 1 && !priorEnd.isBefore(startMonthFirst)) {
        monthRanges.add((
          start: startMonthFirst,
          end: priorEnd,
          fullMonth: false,
        ));
      }

      double cumulativeNetIncome = 0;
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);

      for (var i = 0; i < monthRanges.length; i += 6) {
        final batch = monthRanges.sublist(
          i,
          (i + 6).clamp(0, monthRanges.length),
        );

        final batchResults = await Future.wait(batch.map((range) async {
          if (range.fullMonth) {
            final rangeStartInTz = TimeUtils.getRestaurantTime(range.start);
            final cacheId = _cacheKey(
              normalizedBranchIds,
              rangeStartInTz.year,
              rangeStartInTz.month,
            );
            try {
              final cacheSnap = await _db
                  .collection('financial_statement_cache')
                  .doc(cacheId)
                  .get();
              if (cacheSnap.exists) {
                final data = cacheSnap.data();
                final schemaOk = (data?['schemaVersion'] as num?)?.toInt() ==
                    _kCacheSchemaVersion;
                final isCompleted = data?['isCompleted'] == true;
                final inc = data?['incomeStatement'];
                if (schemaOk &&
                    isCompleted &&
                    inc is Map &&
                    inc['netProfit'] is num) {
                  return _safeDouble(inc['netProfit']);
                }
              }
            } catch (_) {}
          }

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
      warnings?.add('Retained earnings computation failed; equity may be understated.');
      return 0;
    }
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

  Future<double> _cashBalanceAsOf(
    DateTime asOf,
    List<String> branchIds, {
    List<String>? warnings,
  }) async {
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
          total += _firstPresentDouble([data['closingBalance']]) ?? 0.0;
          continue;
        }
        // Prefer canonical expectedBalance (preserving 0.0), then expectedCashBalance,
        // then compute from drawer totals.
        final expected = _expectedRegisterCash(data);
        total += expected;
      }
      return _roundMoney(total);
    } catch (e) {
      debugPrint('FinancialStatementService cash balance error: $e');
      warnings?.add('Register cash balance lookup failed; register cash shown as 0.');
      return 0;
    }
  }

  @visibleForTesting
  static double expectedRegisterCashFor(Map<String, dynamic> data) {
    final explicit = _firstPresentDoubleStatic([
      data['expectedBalance'],
      data['expectedCashBalance'],
    ]);
    if (explicit != null) return explicit;
    final totalCashRefunds = safeDoubleValue(data['totalCashRefunds']);
    final totalNonCashRefunds = safeDoubleValue(data['totalNonCashRefunds']);
    final effectiveCashRefunds =
        (totalCashRefunds > 0 || totalNonCashRefunds > 0)
            ? totalCashRefunds
            : safeDoubleValue(data['totalRefunds']);
    return safeDoubleValue(data['openingBalance']) +
        safeDoubleValue(data['totalCashSales']) +
        safeDoubleValue(data['totalPaidIns']) -
        safeDoubleValue(data['totalCashDrops']) -
        safeDoubleValue(data['totalPaidOuts']) -
        effectiveCashRefunds;
  }

  double _expectedRegisterCash(Map<String, dynamic> data) =>
      expectedRegisterCashFor(data);

  Future<double> _cashEquivalentBalanceAsOf(
    DateTime asOf,
    List<String> branchIds,
    List<AggregatorConfig> configs, {
    List<ExpenseModel>? expenseDocs,
    List<String>? warnings,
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

      // Exclude non-cash loyalty/points/wallet tenders from cash & cash equivalents.
      if (playForwardStart != null) {
        return _roundMoney(baseCash + collections.cashEquivalentTotal - paidOut);
      } else {
        final initialFloat = await _initialRegisterFloatAsOf(asOf, branchIds);
        return _roundMoney(initialFloat + collections.cashEquivalentTotal - paidOut);
      }
    } catch (e) {
      debugPrint('FinancialStatementService cash equivalent error: $e');
      warnings?.add('Cash equivalent balance computation failed as of ${asOf.toIso8601String()}.');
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

  Future<_RegisterActivitySummary> _registerActivityForRange({
    required DateTime start,
    required DateTime end,
    required List<String> branchIds,
    List<String>? warnings,
  }) async {
    try {
      final docs = await _fetchRegisterDocs(
        branchIds: branchIds,
        end: end,
      );
      double variance = 0;
      double paidIns = 0;
      double paidOuts = 0;
      double cashDrops = 0;
      for (final doc in docs) {
        final data = doc.data();
        final closedAt = _date(data['closedAt']);
        final openedAt = _date(data['openedAt']);
        if (closedAt != null &&
            !closedAt.isBefore(start) &&
            !closedAt.isAfter(end)) {
          final closing = _firstPresentDouble([data['closingBalance']]) ?? 0.0;
          final expectedCash = _expectedRegisterCash(data);
          variance += closing - expectedCash;
        }
        final movements = data['cashMovements'];
        if (movements is Iterable && movements.isNotEmpty) {
          for (final raw in movements) {
            if (raw is! Map) continue;
            final mv = Map<String, dynamic>.from(raw);
            final ts = _date(mv['timestamp'] ?? mv['createdAt']) ??
                closedAt ??
                openedAt;
            if (ts != null && (ts.isBefore(start) || ts.isAfter(end))) {
              continue;
            }
            final amt = _safeDouble(mv['amount']);
            if (amt <= 0) continue;
            final type = (mv['type'] ?? '').toString().toLowerCase().trim();
            if (type == 'paid_in') {
              paidIns += amt;
            } else if (type == 'paid_out') {
              paidOuts += amt;
            } else if (type == 'cash_drop' || type == 'safe_drop') {
              cashDrops += amt;
            }
          }
        } else if (openedAt != null &&
            !openedAt.isBefore(start) &&
            !openedAt.isAfter(end)) {
          paidIns += _safeDouble(data['totalPaidIns']);
          paidOuts += _safeDouble(data['totalPaidOuts']);
          cashDrops += _safeDouble(data['totalCashDrops']);
        }
      }
      return _RegisterActivitySummary(
        variance: _roundMoney(variance),
        paidIns: _roundMoney(paidIns),
        paidOuts: _roundMoney(paidOuts),
        cashDrops: _roundMoney(cashDrops),
      );
    } catch (e) {
      debugPrint('FinancialStatementService register activity error: $e');
      warnings?.add('Register variance and drawer adjustment calculation failed.');
      return const _RegisterActivitySummary();
    }
  }

  _SettledTaxAndTips _settledTaxAndTipsAsOf(
    List<ExpenseModel> expenseDocs,
    DateTime asOf,
    List<String> branchIds,
  ) {
    double taxSettled = 0;
    double tipsSettled = 0;
    for (final expense in expenseDocs) {
      if (ExpenseService.isCancelledOrVoided(expense)) continue;
      final proration = _expenseProrationForScope(expense, branchIds);
      if (proration <= 0) continue;
      final cat = expense.category.name.toLowerCase().trim();
      final title = expense.title.toLowerCase().trim();
      final tagSet = expense.tags.map((t) => t.toLowerCase().trim()).toSet();
      final isTax = cat == 'tax' ||
          cat == 'vat' ||
          cat == 'tax_remittance' ||
          cat == 'taxes' ||
          tagSet.contains('tax_remittance') ||
          tagSet.contains('vat_remittance') ||
          title.contains('vat remittance') ||
          title.contains('tax remittance');
      final isTipPayout = cat == 'tips' ||
          cat == 'tip_payout' ||
          tagSet.contains('tip_payout') ||
          tagSet.contains('tips_payout') ||
          title.contains('tip payout') ||
          title.contains('tips payout');
      if (!isTax && !isTipPayout) continue;
      final paid = expense.paymentHistory
              .where((p) => !p.paidAt.isAfter(asOf))
              .fold<double>(0, (acc, p) => acc + p.amount) *
          proration;
      if (isTax) taxSettled += paid;
      if (isTipPayout) tipsSettled += paid;
    }
    return _SettledTaxAndTips(
      taxSettled: _roundMoney(taxSettled),
      tipsSettled: _roundMoney(tipsSettled),
    );
  }

  Future<_WalletBalances> _fetchWalletBalancesSafe(
    List<String> branchIds, {
    List<String>? warnings,
  }) async {
    try {
      final normalized = ExpenseService.normalizeBranchIds(branchIds);
      final normalizedSet = normalized.toSet();
      final dp = CurrencyFormatter.decimalPlaces < 0
          ? 2
          : CurrencyFormatter.decimalPlaces;
      final minorDivisor = math.pow(10, dp).toDouble();

      int pointValueMinor = 100;
      try {
        final settingsSnap =
            await _db.collection('config').doc('wallet_settings').get();
        final rawPv = settingsSnap.data()?['pointValueMinor'];
        final parsedPv = rawPv is num
            ? rawPv.toInt()
            : int.tryParse(rawPv?.toString() ?? '');
        if (parsedPv != null && parsedPv > 0) {
          pointValueMinor = parsedPv;
        }
      } catch (settingsErr) {
        warnings?.add(
          'Could not read config/wallet_settings ($settingsErr); defaulting point value to 100 minor units.',
        );
      }

      double pointsLiability = 0;
      final accountsSnap =
          await _db.collection('wallet_accounts').limit(2000).get();
      for (final doc in accountsSnap.docs) {
        final data = doc.data();
        if (!_matchesBranchScope(data, normalized)) continue;
        final kind = (data['type'] ?? data['walletType'] ?? '')
            .toString()
            .toLowerCase()
            .trim();
        if (kind.contains('company') || kind.contains('prepaid')) {
          continue;
        }
        final rawPoints = data['balancePoints'];
        if (rawPoints != null) {
          final balancePoints = rawPoints is num
              ? rawPoints.toDouble()
              : (double.tryParse(rawPoints.toString()) ?? 0.0);
          if (balancePoints > 0) {
            pointsLiability += (balancePoints * pointValueMinor) / minorDivisor;
          }
        } else {
          final ptsBal = _firstPositive([
            data['pointsMonetaryValue'],
            data['pointsValue'],
          ]);
          pointsLiability +=
              ptsBal > 0 ? ptsBal : _safeDouble(data['pointsLiability']);
        }
      }

      double companyPrepaid = 0;
      final companySnap =
          await _db.collection('company_wallets').limit(500).get();
      for (final doc in companySnap.docs) {
        final data = doc.data();
        if (normalizedSet.isNotEmpty) {
          final docMatchesId =
              normalizedSet.any((b) => doc.id == 'branch_wallet_$b');
          final docMatchesScope = _matchesBranchScope(data, normalized);
          if (!docMatchesId && !docMatchesScope) continue;
        }
        companyPrepaid += _safeDouble(data['balance']);
      }

      return _WalletBalances(
        walletPointsLiability: _roundMoney(pointsLiability),
        companyPrepaidWalletBalance: _roundMoney(companyPrepaid),
      );
    } catch (e) {
      warnings?.add(
        'Wallet balances could not be loaded for the Balance Sheet: $e',
      );
      return const _WalletBalances();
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
          .orderBy('openedAt', descending: true)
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
        QuerySnapshot<Map<String, dynamic>> snap;
        try {
          snap = await collection
              .where('branchIds', arrayContainsAny: chunk)
              .orderBy('openedAt', descending: true)
              .limit(5000)
              .get();
        } catch (_) {
          snap = await collection
              .where('branchIds', arrayContainsAny: chunk)
              .limit(5000)
              .get();
        }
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

  Future<_InventoryValueResult> _inventoryValueAsOf(
    List<String> branchIds,
    DateTime asOf, {
    List<String>? warnings,
  }) async {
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

      if (ingredientsById.isEmpty) {
        return const _InventoryValueResult(0, fallbackUsed: false);
      }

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
        // Never copy a scalar balanceAfter onto multiple branches — skip ambiguous multi-branch docs.
        if (movementBranches.length != 1) continue;
        final singleBranchId = movementBranches.first;
        final relevantBranches = ingredientBranches[ingredientId] ?? const [];
        if (!relevantBranches.contains(singleBranchId)) continue;

        final unitCost = _firstPositive([
          data['unitCost'],
          data['costPerUnit'],
          data['averageCost'],
          data['weightedAverageCost'],
          ingredient.costPerUnit,
        ]);

        final key = '$ingredientId::$singleBranchId';
        final existing = latestByIngredientBranch[key];
        if (existing == null || movementDate.isAfter(existing.date)) {
          latestByIngredientBranch[key] = _InventoryLedgerPoint(
            date: movementDate,
            balanceAfter: balanceAfter,
            unitCost: unitCost,
          );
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

      return _InventoryValueResult(_roundMoney(total), fallbackUsed: false);
    } catch (e) {
      debugPrint('FinancialStatementService inventory-as-of error: $e');
      warnings?.add(
        'Historical inventory ledger lookup failed; Inventory Asset set to 0 for accuracy rather than substituting live stock.',
      );
      return const _InventoryValueResult(0, fallbackUsed: true);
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
    const pageSize = 2000;

    Future<void> fetchPaged(
      Query<Map<String, dynamic>> baseQuery, {
      int? maxPages,
    }) async {
      DocumentSnapshot? lastDoc;
      var hasMore = true;
      var pages = 0;
      while (hasMore && (maxPages == null || pages < maxPages)) {
        var pageQuery = baseQuery.limit(pageSize);
        if (lastDoc != null) {
          pageQuery = pageQuery.startAfterDocument(lastDoc);
        }
        final snap = await pageQuery.get();
        if (snap.docs.isEmpty) break;
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
        lastDoc = snap.docs.last;
        pages++;
        hasMore = snap.docs.length == pageSize;
      }
    }

    final boundedBase = collection
        .where('createdAt', isLessThanOrEqualTo: Timestamp.fromDate(asOf))
        .orderBy('createdAt', descending: true);

    if (branchIds.isEmpty) {
      await fetchPaged(boundedBase);
    } else {
      for (var i = 0; i < branchIds.length; i += 10) {
        final chunk = branchIds.sublist(
          i,
          (i + 10).clamp(0, branchIds.length),
        );
        try {
          await fetchPaged(
            boundedBase.where('branchIds', arrayContainsAny: chunk),
          );
        } catch (_) {
          // Bounded fallback if composite index (branchIds + createdAt) is missing.
          await fetchPaged(
            collection.where('branchIds', arrayContainsAny: chunk),
            maxPages: _kStockMovementFallbackMaxPages,
          );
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
    final explicitBranchId = _stringFromDynamic(data['branchId']);
    if (explicitBranchId.isNotEmpty) return [explicitBranchId];

    final movementType =
        (data['movementType'] ?? '').toString().toLowerCase().trim();
    final source = _stringFromDynamic(data['sourceBranchId']);
    final destination = _stringFromDynamic(data['destinationBranchId']);
    if (movementType.contains('transfer_out') && source.isNotEmpty) {
      return [source];
    } else if (movementType.contains('transfer_in') && destination.isNotEmpty) {
      return [destination];
    }

    return _branchIdsFromData(data);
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
        final globalSnap = await _db
            .collection(AppConstants.collectionIngredients)
            .where('isGlobal', isEqualTo: true)
            .get();
        for (final doc in globalSnap.docs) {
          docsById[doc.id] = doc;
        }
      }

      double total = 0;
      for (final doc in docsById.values) {
        final ingredient = IngredientModel.fromFirestore(doc);
        if (!ingredient.isActive) continue;
        final stockedBranches = {
          ...ingredient.branchIds,
          ...ingredient.branchStocks.keys,
        }.where((id) => id.trim().isNotEmpty).toSet().toList();
        final relevantBranches = normalized.isEmpty
            ? stockedBranches
            : stockedBranches.where(normalized.contains).toList();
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
      if (expense.status == ExpenseStatus.paused) {
        continue;
      }
      final rawExpStatus =
          (expense.extraFields['status'] ?? expense.extraFields['payableStatus'] ?? '')
              .toString()
              .toLowerCase()
              .trim();
      if (rawExpStatus == 'draft' ||
          rawExpStatus == 'rejected' ||
          rawExpStatus == 'paused' ||
          rawExpStatus == 'void' ||
          rawExpStatus == 'voided' ||
          rawExpStatus == 'failed') {
        continue;
      }
      if (expense.startDate.isAfter(asOf)) continue;
      final expSourceType =
          expense.extraFields['sourceType']?.toString().toLowerCase() ?? '';
      if (_isSupplierPurchaseExpense(expense) ||
          (_isPayrollExpense(expense) && expSourceType != 'payroll_correction')) {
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

    final anchorDay = expense.startDate.day;
    var cursor = DateTime(
      expense.startDate.year,
      expense.startDate.month,
      expense.startDate.day,
    );
    final stopDay = DateTime(stop.year, stop.month, stop.day, 23, 59, 59);
    var occurrences = 0;
    while (!cursor.isAfter(stopDay) && occurrences < 2400) {
      occurrences++;
      cursor = nextExpenseOccurrence(
        cursor,
        expense.frequency,
        anchorDay: anchorDay,
      );
    }
    return _roundMoney(occurrences * expense.amount);
  }

  /// Advance [current] by [frequency], clamping day-of-month to the target
  /// month's last day (e.g. Jan 31 + 1m → Feb 28 / Feb 29 on leap years).
  @visibleForTesting
  static DateTime nextExpenseOccurrence(
    DateTime current,
    ExpenseFrequency frequency, {
    int? anchorDay,
  }) {
    DateTime build(int year, int month, int day) => current.isUtc
        ? DateTime.utc(year, month, day, current.hour, current.minute, current.second)
        : DateTime(year, month, day, current.hour, current.minute, current.second);

    DateTime addMonthsClamped(int monthsToAdd) {
      final totalMonths = current.year * 12 + (current.month - 1) + monthsToAdd;
      final targetYear = totalMonths ~/ 12;
      final targetMonth = (totalMonths % 12) + 1;
      final lastDay = DateTime.utc(targetYear, targetMonth + 1, 0).day;
      final clampedDay = (anchorDay ?? current.day).clamp(1, lastDay);
      return build(targetYear, targetMonth, clampedDay);
    }

    switch (frequency) {
      case ExpenseFrequency.daily:
        return build(current.year, current.month, current.day + 1);
      case ExpenseFrequency.weekly:
        return build(current.year, current.month, current.day + 7);
      case ExpenseFrequency.monthly:
        return addMonthsClamped(1);
      case ExpenseFrequency.quarterly:
        return addMonthsClamped(3);
      case ExpenseFrequency.yearly:
        return addMonthsClamped(12);
      case ExpenseFrequency.oneTime:
        return DateTime(9999);
    }
  }

  Future<_PayableResult> _supplierPayableAsOf(
    List<String> branchIds,
    DateTime asOf,
    List<ExpenseModel> expenses, {
    List<String>? warnings,
  }) async {
    try {
      final normalized = ExpenseService.normalizeBranchIds(branchIds);
      final paidByPoId = <String, double>{};
      double expenseOnlyPayables = 0;
      int expenseOnlyCount = 0;
      for (final expense in expenses) {
        if (!_isSupplierPurchaseExpense(expense)) continue;
        if (ExpenseService.isCancelledOrVoided(expense)) continue;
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
          // For standalone expense-only supplier payables, skip future-dated bills.
          if (expense.startDate.isAfter(asOf)) continue;
          final obligation = expense.amount * proration;
          final outstanding = _roundMoney(obligation - paid);
          if (outstanding > 0) {
            expenseOnlyPayables += outstanding;
            expenseOnlyCount++;
          }
          continue;
        }
        // Always record early payments <= asOf on Net-30 POs even when
        // expense.startDate (paymentDueDate) is after asOf.
        if (paid > 0 || !expense.startDate.isAfter(asOf)) {
          paidByPoId[effectivePoId] = (paidByPoId[effectivePoId] ?? 0) + paid;
        }
      }

      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      final Query<Map<String, dynamic>> base = _db
          .collection(AppConstants.collectionPurchaseOrders)
          .where('orderDate', isLessThanOrEqualTo: Timestamp.fromDate(asOf))
          .orderBy('orderDate', descending: true)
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
          QuerySnapshot<Map<String, dynamic>> snap;
          try {
            snap = await base.where('branchIds', arrayContainsAny: chunk).get();
          } catch (_) {
            snap = await _db
                .collection(AppConstants.collectionPurchaseOrders)
                .where('branchIds', arrayContainsAny: chunk)
                .where('orderDate', isLessThanOrEqualTo: Timestamp.fromDate(asOf))
                .limit(5000)
                .get();
          }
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
            status == 'rejected' ||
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
        // Prioritize historical expense paymentHistory (paidByPoId <= asOf)
        // over live PO paidAmount fields.
        final paid = paidByPoId.containsKey(doc.id)
            ? paidByPoId[doc.id]!
            : _firstPositive([
                _safeDouble(data['paidAmount']) * proration,
                _safeDouble(data['amountPaid']) * proration,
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
      warnings?.add('Supplier payable lookup failed; supplier payable may be understated.');
      return const _PayableResult(0, 0);
    }
  }

  Future<double> _payrollPayableAsOf(
    List<String> branchIds,
    DateTime asOf,
    List<ExpenseModel> expenses, {
    List<String>? warnings,
  }) async {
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

      // payroll_runs stores year, month, and endDate (ISO string or Timestamp) — NOT periodEnd.
      // Use year-bounded query with clean fallback resetting lastDoc to null.
      final allPayrollDocs = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
      final seenIds = <String>{};
      const pageSize = 500;
      QueryDocumentSnapshot<Map<String, dynamic>>? lastDoc;
      bool hasMore = true;
      bool useFallback = false;

      final asOfRestaurant = TimeUtils.getRestaurantTime(asOf);
      while (hasMore) {
        Query<Map<String, dynamic>> query = useFallback
            ? _db.collection('payroll_runs').limit(pageSize)
            : _db
                .collection('payroll_runs')
                .where('year', isLessThanOrEqualTo: asOfRestaurant.year)
                .limit(pageSize);

        if (lastDoc != null) {
          query = query.startAfterDocument(lastDoc);
        }

        try {
          final pageSnap = await query.get();
          if (pageSnap.docs.isEmpty) {
            hasMore = false;
          } else {
            for (final doc in pageSnap.docs) {
              if (seenIds.add(doc.id)) {
                allPayrollDocs.add(doc);
              }
            }
            lastDoc = pageSnap.docs.last;
            if (pageSnap.docs.length < pageSize) {
              hasMore = false;
            }
          }
        } catch (e) {
          if (useFallback) rethrow;
          // Reset cursor cleanly before switching to fallback scan.
          useFallback = true;
          lastDoc = null;
          allPayrollDocs.clear();
          seenIds.clear();
        }
      }

      double payable = 0;
      for (final doc in allPayrollDocs) {
        final data = doc.data();
        if (_isVoidPayableStatus(data)) continue;
        if (!_matchesBranchScope(data, normalized)) continue;
        final periodEnd = _payrollPeriodEnd(data);
        if (periodEnd == null || periodEnd.isAfter(asOf)) continue;
        final amount = (_firstPresentDouble([
                  data['adjustedTotalNetPay'],
                  data['totalNetPay'],
                ]) ??
                0.0) *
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
      warnings?.add('Payroll payable lookup failed: $e');
      return 0;
    }
  }

  Future<double> _openPayrollAccrualAsOf({
    required List<String> branchIds,
    required DateTime asOf,
    required List<ExpenseModel> expenses,
    required Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> payrollRuns,
  }) async {
    final asOfInTz = TimeUtils.getRestaurantTime(asOf);
    final monthStart =
        TimeUtils.restaurantDateTime(asOfInTz.year, asOfInTz.month, 1);
    final yearMonth = _yearMonthKey(monthStart);

    final hasClosedRunForMonth = payrollRuns.any((doc) {
      final data = doc.data();
      if (_isVoidPayableStatus(data)) return false;
      if (!_matchesBranchScope(data, branchIds)) return false;
      if (_safeInt(data['month']) != asOfInTz.month ||
          _safeInt(data['year']) != asOfInTz.year) {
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

  @visibleForTesting
  static bool payrollExpenseBelongsToMonth(
    ExpenseModel expense,
    String yearMonth,
    DateTime monthStart,
  ) {
    final monthTags = expense.tags
        .map((tag) => tag.toLowerCase().trim())
        .where((value) => RegExp(r'^\d{4}-\d{2}$').hasMatch(value))
        .toSet();
    if (monthTags.isNotEmpty) return monthTags.contains(yearMonth);

    // Prefer expense.startDate in restaurant timezone so a prior month's
    // payroll paid early in the next month (e.g. Dec payroll paid Jan 5) does
    // not reduce the next month's payroll accrual.
    final startInTz = TimeUtils.getRestaurantTime(expense.startDate);
    return startInTz.year == monthStart.year &&
        startInTz.month == monthStart.month;
  }

  bool _payrollExpenseBelongsToMonth(
    ExpenseModel expense,
    String yearMonth,
    DateTime monthStart,
  ) =>
      payrollExpenseBelongsToMonth(expense, yearMonth, monthStart);

  String _yearMonthKey(DateTime value) {
    return '${value.year}-${value.month.toString().padLeft(2, '0')}';
  }

  _PaymentBreakdown _paymentBreakdownForOrder(
    Map<String, dynamic> order,
    AggregatorOrderCharge charge,
  ) {
    final breakdown = _PaymentBreakdown();
    final rawTotal = _orderTotal(order);
    final orderRefund = _firstPositive([
      order['refundAmount'],
      order['refundedAmount'],
    ]).clamp(0.0, rawTotal > 0 ? rawTotal : double.infinity).toDouble();
    final isFullyRefunded = rawTotal > 0 && orderRefund >= rawTotal - 0.001;
    if (isFullyRefunded) return breakdown;

    // Check aggregator settlement BEFORE reading payments array to prevent
    // unsettled aggregator orders from counting as both Cash and Receivable.
    if (charge.isAggregator) {
      if (_isAggregatorSettled(order)) {
        final netAgg = charge.netReceivableFromAggregator;
        final refundRatio = rawTotal > 0
            ? ((rawTotal - orderRefund) / rawTotal).clamp(0.0, 1.0).toDouble()
            : 1.0;
        breakdown.aggregator += netAgg * refundRatio;
      }
      return breakdown;
    }

    final payments = order['payments'];
    if (payments is Iterable && payments.isNotEmpty) {
      for (final rawPayment in payments) {
        _addPaymentToBreakdown(rawPayment, breakdown);
      }
      if (orderRefund > 0 && breakdown.total > 0) {
        final retainedFactor =
            ((breakdown.total - orderRefund) / breakdown.total)
                .clamp(0.0, 1.0)
                .toDouble();
        breakdown.scale(retainedFactor);
      }
      return breakdown;
    }

    final paidAmount = _firstPositive([
      order['paidAmount'],
      order['amountPaid'],
      order['collectedAmount'],
    ]);
    final gross = paidAmount > 0 ? paidAmount : rawTotal;
    final net = (gross - orderRefund).clamp(0.0, double.infinity).toDouble();
    if (net <= 0) return breakdown;

    if (!_isPaidOrder(order)) return breakdown;
    _addAmountByMethod(_paymentMethod(order), net, breakdown);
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

    final appliedExplicit = _firstPresentDouble([payment['appliedAmount']]);
    final netFromAmount = payment.containsKey('amount')
        ? (_safeDouble(payment['amount']) - _safeDouble(payment['change']))
            .clamp(0.0, double.infinity)
        : null;
    final amount = appliedExplicit != null
        ? appliedExplicit.clamp(0.0, double.infinity)
        : (netFromAmount ?? _safeDouble(payment['amount']).clamp(0.0, double.infinity));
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
    } else if (ProfitLossService.isPointsOrLoyaltyMethod(method) ||
        method.contains('wallet')) {
      // Both loyalty points and prepaid/company wallet redemptions settle a
      // liability rather than bringing fresh cash inflow (cash enters on top-up).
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

  @visibleForTesting
  static bool isPaidOrderForTest(Map<String, dynamic> data) =>
      _isPaidOrderStatic(data);

  static bool _isPaidOrderStatic(Map<String, dynamic> data) {
    final paymentStatus =
        data['paymentStatus']?.toString().toLowerCase().trim() ?? '';
    final status = (data['status'] ?? data['orderStatus'] ?? '')
        .toString()
        .toLowerCase()
        .trim()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
    if (data['isPaid'] == true ||
        paymentStatus == 'paid' ||
        paymentStatus == 'settled') {
      return true;
    }
    if (data['isPaid'] == false ||
        data['isCredit'] == true ||
        data['isCreditSale'] == true ||
        paymentStatus == 'unpaid' ||
        paymentStatus == 'pending' ||
        paymentStatus == 'partial' ||
        paymentStatus == 'credit' ||
        paymentStatus == 'on_account' ||
        paymentStatus == 'due' ||
        paymentStatus == 'receivable') {
      return false;
    }
    if (paymentStatus.isEmpty) {
      final method = [
        data['paymentMethod'],
        data['payment_mode'],
        data['paymentType'],
        data['payment_method'],
      ]
          .map((v) => v?.toString().toLowerCase().trim() ?? '')
          .where((v) => v.isNotEmpty)
          .join(' ');
      final isCreditMethod = method == 'credit' ||
          method.contains('credit_account') ||
          method.contains('on_account') ||
          method.contains('invoice');
      if (isCreditMethod) return false;
      if (AppConstants.isRevenueOrder(data)) return true;
    }
    return status == 'paid' || status == 'collected' || status == 'delivered';
  }

  bool _isPaidOrder(Map<String, dynamic> data) => _isPaidOrderStatic(data);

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
        expense.id.startsWith('po_');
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
    return TimeUtils.restaurantDateTime(year, month + 1, 0, 23, 59, 59, 999);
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

  static double? _firstPresentDoubleStatic(Iterable<dynamic> values) {
    for (final value in values) {
      if (value is num) {
        final d = value.toDouble();
        if (d.isFinite) return d == 0 ? 0.0 : d;
      } else if (value is String) {
        final trimmed = value.replaceAll(',', '').trim();
        if (trimmed.isEmpty) continue;
        final parsed = double.tryParse(trimmed);
        if (parsed != null && parsed.isFinite) return parsed == 0 ? 0.0 : parsed;
      }
    }
    return null;
  }

  double? _firstPresentDouble(Iterable<dynamic> values) =>
      _firstPresentDoubleStatic(values);

  /// Safe numeric parser guarded against NaN, Infinity, and -0.0.
  @visibleForTesting
  static double safeDoubleValue(dynamic value) {
    double result = 0.0;
    if (value is num) {
      result = value.toDouble();
    } else if (value is String) {
      result = double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
    }
    if (!result.isFinite || result == 0) return 0.0;
    return result;
  }

  /// Safe 2-decimal monetary rounding guarded against NaN, Infinity, and -0.0.
  @visibleForTesting
  static double roundMoneyValue(double value) {
    if (!value.isFinite) return 0.0;
    final rounded = (value * 100).roundToDouble() / 100;
    return rounded == 0 ? 0.0 : rounded;
  }

  double _safeDouble(dynamic value) => safeDoubleValue(value);

  int _safeInt(dynamic value) {
    if (value is num && value.isFinite) return value.toInt();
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

  double _roundMoney(double value) => roundMoneyValue(value);

  static bool _isFullCalendarMonth(DateTime start, DateTime end) {
    final startTz = TimeUtils.getRestaurantTime(start);
    final endTz = TimeUtils.getRestaurantTime(end);
    if (startTz.year != endTz.year || startTz.month != endTz.month) return false;
    if (startTz.day != 1) return false;
    final lastDay = TimeUtils.restaurantDateTime(endTz.year, endTz.month + 1, 0).day;
    return endTz.day == lastDay;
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
      final asOfTz = TimeUtils.getRestaurantTime(asOf);
      var cursor = TimeUtils.restaurantDateTime(asOfTz.year, asOfTz.month - 1, 1);
      for (var i = 0; i < 12; i++) {
        final cacheId = _cacheKey(branchIds, cursor.year, cursor.month);
        final cacheDoc = await _db.collection('financial_statement_cache').doc(cacheId).get();
        if (cacheDoc.exists) {
          final data = cacheDoc.data()!;
          if (data['isCompleted'] == true &&
              _safeInt(data['schemaVersion']) == _kCacheSchemaVersion) {
            final endingCash =
                (data['cashFlow']?['endingCashBalance'] as num?)?.toDouble() ?? 0.0;
            final startOfPlayForward =
                TimeUtils.restaurantDateTime(cursor.year, cursor.month + 1, 1);
            return _CacheCashAnchor(
              endingCashBalance: endingCash,
              playForwardStart: TimeUtils.startOfRestaurantDay(startOfPlayForward),
            );
          }
        }
        cursor = TimeUtils.restaurantDateTime(cursor.year, cursor.month - 1, 1);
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
    'registerPaidIns': cf.registerPaidIns,
    'registerPaidOuts': cf.registerPaidOuts,
    'registerCashDrops': cf.registerCashDrops,
    'aggregatorDeductionsWithheld': cf.aggregatorDeductionsWithheld,
    'aggregatorReceivableCreated': cf.aggregatorReceivableCreated,
    'cashCollectionOrderCount': cf.cashCollectionOrderCount,
    'expensePaymentCount': cf.expensePaymentCount,
    'reconciliationDiscrepancy': cf.reconciliationDiscrepancy,
    'warnings': cf.warnings,
  };

  CashFlowStatement cashFlowFromMap(Map<String, dynamic> map) => CashFlowStatement(
    beginningCashBalance: _safeDouble(map['beginningCashBalance']),
    cashCollections: _safeDouble(map['cashCollections']),
    cardCollections: _safeDouble(map['cardCollections']),
    onlineCollections: _safeDouble(map['onlineCollections']),
    walletCollections: _safeDouble(map['walletCollections']),
    aggregatorCollections: _safeDouble(map['aggregatorCollections']),
    otherCollections: _safeDouble(map['otherCollections']),
    totalOperatingCashInflow: _safeDouble(map['totalOperatingCashInflow']),
    paidOperatingExpenses: _safeDouble(map['paidOperatingExpenses']),
    paidSupplierPurchases: _safeDouble(map['paidSupplierPurchases']),
    paidPayroll: _safeDouble(map['paidPayroll']),
    totalOperatingCashOutflow: _safeDouble(map['totalOperatingCashOutflow']),
    netCashFromOperations: _safeDouble(map['netCashFromOperations']),
    netCashFromInvesting: _safeDouble(map['netCashFromInvesting']),
    netCashFromFinancing: _safeDouble(map['netCashFromFinancing']),
    netChangeInCash: _safeDouble(map['netChangeInCash']),
    endingCashBalance: _safeDouble(map['endingCashBalance']),
    registerCashBalance: _safeDouble(map['registerCashBalance']),
    registerVariance: _safeDouble(map['registerVariance']),
    registerPaidIns: _safeDouble(map['registerPaidIns']),
    registerPaidOuts: _safeDouble(map['registerPaidOuts']),
    registerCashDrops: _safeDouble(map['registerCashDrops']),
    aggregatorDeductionsWithheld: _safeDouble(map['aggregatorDeductionsWithheld']),
    aggregatorReceivableCreated: _safeDouble(map['aggregatorReceivableCreated']),
    cashCollectionOrderCount: _safeInt(map['cashCollectionOrderCount']),
    expensePaymentCount: _safeInt(map['expensePaymentCount']),
    reconciliationDiscrepancy: _safeDouble(map['reconciliationDiscrepancy']),
    warnings: (map['warnings'] as List?)?.map((e) => e.toString()).toList() ?? const [],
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
    'taxPayable': bs.taxPayable,
    'tipsPayable': bs.tipsPayable,
    'totalLiabilities': bs.totalLiabilities,
    'currentPeriodNetIncome': bs.currentPeriodNetIncome,
    'retainedEarningsEstimate': bs.retainedEarningsEstimate,
    'ownerEquity': bs.ownerEquity,
    'totalEquity': bs.totalEquity,
    'balanceCheck': bs.balanceCheck,
    'openCustomerInvoiceCount': bs.openCustomerInvoiceCount,
    'openSupplierDocumentCount': bs.openSupplierDocumentCount,
    'walletPointsLiability': bs.walletPointsLiability,
    'companyPrepaidWalletBalance': bs.companyPrepaidWalletBalance,
    'inventoryBasisReliable': bs.inventoryBasisReliable,
    'recipeStockControlEnabled': bs.recipeStockControlEnabled,
    'inventoryAsOfFallbackUsed': bs.inventoryAsOfFallbackUsed,
    'warnings': bs.warnings,
  };

  BalanceSheetStatement balanceSheetFromMap(Map<String, dynamic> map) => BalanceSheetStatement(
    asOf: _date(map['asOf']) ?? DateTime.now(),
    cashAndCashEquivalents: _safeDouble(map['cashAndCashEquivalents']),
    accountsReceivable: _safeDouble(map['accountsReceivable']),
    aggregatorReceivable: _safeDouble(map['aggregatorReceivable']),
    inventoryValue: _safeDouble(map['inventoryValue']),
    otherCurrentAssets: _safeDouble(map['otherCurrentAssets']),
    totalAssets: _safeDouble(map['totalAssets']),
    accountsPayable: _safeDouble(map['accountsPayable']),
    supplierPayable: _safeDouble(map['supplierPayable']),
    payrollPayable: _safeDouble(map['payrollPayable']),
    accruedExpenses: _safeDouble(map['accruedExpenses']),
    taxPayable: _safeDouble(map['taxPayable']),
    tipsPayable: _safeDouble(map['tipsPayable']),
    totalLiabilities: _safeDouble(map['totalLiabilities']),
    currentPeriodNetIncome: _safeDouble(map['currentPeriodNetIncome']),
    retainedEarningsEstimate: _safeDouble(map['retainedEarningsEstimate']),
    ownerEquity: _safeDouble(map['ownerEquity']),
    totalEquity: _safeDouble(map['totalEquity']),
    balanceCheck: _safeDouble(map['balanceCheck']),
    openCustomerInvoiceCount: _safeInt(map['openCustomerInvoiceCount']),
    openSupplierDocumentCount: _safeInt(map['openSupplierDocumentCount']),
    walletPointsLiability: _safeDouble(map['walletPointsLiability']),
    companyPrepaidWalletBalance: _safeDouble(map['companyPrepaidWalletBalance']),
    inventoryBasisReliable: map['inventoryBasisReliable'] is bool
        ? map['inventoryBasisReliable'] as bool
        : true,
    recipeStockControlEnabled: map['recipeStockControlEnabled'] is bool
        ? map['recipeStockControlEnabled'] as bool
        : true,
    inventoryAsOfFallbackUsed: map['inventoryAsOfFallbackUsed'] == true,
    warnings: (map['warnings'] as List?)?.map((e) => e.toString()).toList() ?? const [],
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
  final double collectedTax;
  final double collectedTips;

  const _ReceivableResult(
    this.customerReceivable,
    this.aggregatorReceivable,
    this.openInvoiceCount, {
    this.collectedTax = 0.0,
    this.collectedTips = 0.0,
  });
}

class _RegisterActivitySummary {
  final double variance;
  final double paidIns;
  final double paidOuts;
  final double cashDrops;

  const _RegisterActivitySummary({
    this.variance = 0.0,
    this.paidIns = 0.0,
    this.paidOuts = 0.0,
    this.cashDrops = 0.0,
  });
}

class _SettledTaxAndTips {
  final double taxSettled;
  final double tipsSettled;

  const _SettledTaxAndTips({
    this.taxSettled = 0.0,
    this.tipsSettled = 0.0,
  });
}

class _WalletBalances {
  final double walletPointsLiability;
  final double companyPrepaidWalletBalance;

  const _WalletBalances({
    this.walletPointsLiability = 0.0,
    this.companyPrepaidWalletBalance = 0.0,
  });
}

class _InventoryValueResult {
  final double value;
  final bool fallbackUsed;

  const _InventoryValueResult(this.value, {required this.fallbackUsed});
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
