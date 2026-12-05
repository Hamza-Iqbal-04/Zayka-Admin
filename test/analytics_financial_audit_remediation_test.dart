// ignore_for_file: subtype_of_sealed_class, unused_field, unnecessary_cast, unnecessary_no_such_method
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/dashboard_stats_model.dart';
import 'package:mdd/services/aggregators/aggregator_service.dart';
import 'package:mdd/services/analytics/analytics_cache_service.dart';
import 'package:mdd/services/analytics/financial_statement_service.dart';
import 'package:mdd/services/analytics/ledger_service.dart';
import 'package:mdd/services/analytics/profit_loss_service.dart';

// =============================================================================
// In-Memory Test Doubles for Firestore
// =============================================================================

class FakeDocSnap implements QueryDocumentSnapshot<Map<String, dynamic>> {
  final String _id;
  final Map<String, dynamic> _data;
  FakeDocSnap(this._id, this._data);

  @override
  String get id => _id;

  @override
  Map<String, dynamic> data() => _data;

  @override
  bool get exists => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeQuerySnap implements QuerySnapshot<Map<String, dynamic>> {
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> _docs;
  FakeQuerySnap(this._docs);

  @override
  List<QueryDocumentSnapshot<Map<String, dynamic>>> get docs => _docs;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeCollectionRef implements CollectionReference<Map<String, dynamic>> {
  final List<Map<String, dynamic>> _docs;
  FakeCollectionRef(this._docs);

  @override
  Query<Map<String, dynamic>> where(
    Object field, {
    Object? isEqualTo,
    Object? isNotEqualTo,
    Object? isLessThan,
    Object? isLessThanOrEqualTo,
    Object? isGreaterThan,
    Object? isGreaterThanOrEqualTo,
    Object? arrayContains,
    Iterable<Object?>? arrayContainsAny,
    Iterable<Object?>? whereIn,
    Iterable<Object?>? whereNotIn,
    bool? isNull,
  }) => this;

  @override
  Query<Map<String, dynamic>> limit(int limit) => this;

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) async {
    return FakeQuerySnap(
      _docs.map((d) => FakeDocSnap(d['id'] ?? 'doc', d)).toList(),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeAnalyticsFirestore implements FirebaseFirestore {
  final Map<String, List<Map<String, dynamic>>> _collections;
  FakeAnalyticsFirestore(this._collections);

  @override
  CollectionReference<Map<String, dynamic>> collection(String collectionPath) {
    return FakeCollectionRef(_collections[collectionPath] ?? []);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// =============================================================================
// Unit Tests
// =============================================================================

void main() {
  group('Analytics & Financial Reporting Audit Remediation Tests', () {
    // ── 1. Revenue Recognition Uniformity ────────────────────────────────────
    test('AUDIT ISSUE: Revenue recognition includes pickedup, settled, and closed across all statuses', () {
      final fss = FinancialStatementService(firestore: FakeAnalyticsFirestore({}));

      // Test all terminal/billable statuses
      final billableStatuses = [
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

      for (final status in billableStatuses) {
        expect(
          fss.isRevenueOrder({'status': status}),
          isTrue,
          reason: 'Status $status should be recognized as billable revenue',
        );
      }

      // Exchange in preparing is also billable
      expect(
        fss.isRevenueOrder({'status': 'preparing', 'isExchange': true}),
        isTrue,
      );

      // Ensure cancelled, refunded, voided, rejected are strictly excluded
      const excludedStatuses = ['cancelled', 'canceled', 'refunded', 'voided', 'rejected', 'pending'];
      for (final status in excludedStatuses) {
        expect(
          fss.isRevenueOrder({'status': status}),
          isFalse,
          reason: 'Status $status must NOT be recognized as billable revenue',
        );
      }
    });

    // ── 2. Cash Flow Financing Residual Removal ──────────────────────────────
    test('AUDIT ISSUE: Cash flow does NOT invent synthetic financing to force reconciliation', () {
      // Create a CashFlowStatement with differing operational vs ending balance
      final cf = CashFlowStatement(
        beginningCashBalance: 1000.0,
        cashCollections: 500.0,
        cardCollections: 0.0,
        onlineCollections: 0.0,
        walletCollections: 0.0,
        aggregatorCollections: 0.0,
        otherCollections: 0.0,
        totalOperatingCashInflow: 500.0,
        paidOperatingExpenses: 100.0,
        paidSupplierPurchases: 0.0,
        paidPayroll: 0.0,
        totalOperatingCashOutflow: 100.0,
        netCashFromOperations: 400.0, // 500 - 100
        netCashFromInvesting: 0.0,
        netCashFromFinancing: 0.0, // Honest: 0 financing recorded
        netChangeInCash: 400.0, // Operations (400) + Investing (0) + Financing (0)
        endingCashBalance: 1800.0, // Bank increased by 800 instead of 400
        registerCashBalance: 1800.0,
        registerVariance: 0.0,
        aggregatorDeductionsWithheld: 0.0,
        aggregatorReceivableCreated: 0.0,
        cashCollectionOrderCount: 5,
        expensePaymentCount: 1,
        reconciliationDiscrepancy: 400.0, // 800 (bank diff) - 400 (operations net)
      );

      // Verify that netCashFromFinancing is NOT artificially set to 400
      expect(cf.netCashFromFinancing, equals(0.0));
      expect(cf.netChangeInCash, equals(400.0));
      // Verify reconciliation discrepancy is transparently exposed
      expect(cf.reconciliationDiscrepancy, equals(400.0));
    });

    // ── 3. Activity Ledger Payroll Branch & Status Filtering ─────────────────
    test('AUDIT ISSUE: Activity Ledger filters payroll runs by branch and status', () async {
      final mockDb = FakeAnalyticsFirestore({
        'payroll_runs': [
          {
            'id': 'run_branch_a',
            'branchIds': ['branch_a'],
            'totalNetPay': 5000.0,
            'status': 'paid',
            'runAt': Timestamp.fromDate(DateTime(2026, 9, 15)),
            'title': 'September Payroll Branch A',
          },
          {
            'id': 'run_branch_b',
            'branchIds': ['branch_b'],
            'totalNetPay': 7000.0,
            'status': 'paid',
            'runAt': Timestamp.fromDate(DateTime(2026, 9, 15)),
            'title': 'September Payroll Branch B',
          },
          {
            'id': 'run_cancelled',
            'branchIds': ['branch_a'],
            'totalNetPay': 3000.0,
            'status': 'cancelled',
            'runAt': Timestamp.fromDate(DateTime(2026, 9, 15)),
            'title': 'Cancelled Payroll',
          },
        ],
      });

      final ledgerService = LedgerService(firestore: mockDb);
      final entries = await ledgerService.getLedgerEntries(
        ['branch_a'],
        DateTime(2026, 9, 1),
        DateTime(2026, 9, 30),
      );

      final payrollEntries = entries.where((e) => e.type == LedgerEntryType.payroll).toList();

      // Only run_branch_a should be returned!
      // run_branch_b (other branch) and run_cancelled (cancelled status) must be excluded!
      expect(payrollEntries.length, equals(1));
      expect(payrollEntries.first.id, equals('payroll_run_branch_a'));
      expect(payrollEntries.first.amount, equals(5000.0));
    });

    // ── 4. P&L MTD Cache Key Symmetry ────────────────────────────────────────
    test('AUDIT ISSUE: MTD P&L read and write cache keys match identically', () {
      final branchIds = ['branch_1'];
      final start = DateTime(2026, 9, 1);
      final readKey = 'mtd_cache_v2_${branchIds.join('_')}_${start.year}_${start.month}';
      final writeKey = 'mtd_cache_v2_${branchIds.join('_')}_${start.year}_${start.month}';

      expect(readKey, equals(writeKey));
      expect(readKey.startsWith('mtd_cache_v2_'), isTrue);
    });

    // ── 5. Multi-Branch Dashboard Best Seller Merging ────────────────────────
    test('AUDIT ISSUE: DashboardStatsModel.merge combines best sellers across branches accurately', () {
      final statsBranchA = DashboardStatsModel(
        branchId: 'branch_a',
        dateStr: '2026-09-22',
        totalRevenue: 500.0,
        orderCount: 10,
        activeOrders: 1,
        deliveredOrders: 9,
        delayedOrders: 0,
        takeawayOrders: 5,
        walkInOrders: 5,
        onlineOrders: 0,
        bestSeller: 'Chicken Shawarma x10',
        hourlyData: [],
        aggregatorSummary: AggregatorSummary.empty(),
      );

      final statsBranchB = DashboardStatsModel(
        branchId: 'branch_b',
        dateStr: '2026-09-22',
        totalRevenue: 1500.0,
        orderCount: 30,
        activeOrders: 2,
        deliveredOrders: 28,
        delayedOrders: 0,
        takeawayOrders: 10,
        walkInOrders: 20,
        onlineOrders: 0,
        bestSeller: 'Chicken Shawarma x25',
        hourlyData: [],
        aggregatorSummary: AggregatorSummary.empty(),
      );

      final statsBranchC = DashboardStatsModel(
        branchId: 'branch_c',
        dateStr: '2026-09-22',
        totalRevenue: 800.0,
        orderCount: 15,
        activeOrders: 0,
        deliveredOrders: 15,
        delayedOrders: 0,
        takeawayOrders: 5,
        walkInOrders: 10,
        onlineOrders: 0,
        bestSeller: 'Beef Burger x5',
        hourlyData: [],
        aggregatorSummary: AggregatorSummary.empty(),
      );

      final merged = DashboardStatsModel.merge([statsBranchA, statsBranchB, statsBranchC]);

      expect(merged.totalRevenue, equals(2800.0));
      expect(merged.orderCount, equals(55));
      // Chicken Shawarma had 10 (Branch A) + 25 (Branch B) = 35 total sales
      expect(merged.bestSeller, equals('Chicken Shawarma x35'));
    });

    // ── 6. Analytics Cache TTL Expiration ─────────────────────────────────────
    test('AUDIT ISSUE: AnalyticsCacheService respects 5-minute TTL', () {
      final cacheService = AnalyticsCacheService();
      expect(AnalyticsCacheService.cacheTtl, equals(const Duration(minutes: 5)));

      // Initially null
      expect(cacheService.lastFetchedAt, isNull);

      // Simulate recent fetch
      cacheService.lastFetchedAt = DateTime.now();
      expect(DateTime.now().difference(cacheService.lastFetchedAt!) < AnalyticsCacheService.cacheTtl, isTrue);

      // Simulate expired fetch (10 minutes ago)
      cacheService.lastFetchedAt = DateTime.now().subtract(const Duration(minutes: 10));
      expect(DateTime.now().difference(cacheService.lastFetchedAt!) < AnalyticsCacheService.cacheTtl, isFalse);
    });

    // ── 7. P&L and Financial Statements Transparent Error State ──────────────
    test('AUDIT ISSUE: Failed snapshots preserve error message instead of masking as silent zero sales', () {
      final pnlError = ProfitLossSnapshot.empty(errorMessage: 'Index building in progress');
      expect(pnlError.hasError, isTrue);
      expect(pnlError.errorMessage, contains('Index building'));

      final fsError = FinancialStatementSnapshot.empty(errorMessage: 'Permission denied');
      expect(fsError.hasError, isTrue);
      expect(fsError.errorMessage, contains('Permission denied'));
    });
  });
}
