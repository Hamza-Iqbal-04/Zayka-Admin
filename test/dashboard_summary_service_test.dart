import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mdd/services/analytics/dashboard_summary_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('BranchDashboardLiveSummary', () {
    test('merges multi-branch counts accurately and tracks oldest timestamp', () {
      final t1 = DateTime(2026, 12, 24, 13, 0);
      final t2 = DateTime(2026, 12, 24, 13, 10);
      final merged = BranchDashboardLiveSummary.merge([
        BranchDashboardLiveSummary(
          branchId: 'b1',
          clockedInStaffCount: 6,
          lowStockAlertCount: 3,
          pendingTransferCount: 2,
          todayExpenseTotal: 120.5,
          mtdExpenseTotal: 1500.0,
          updatedAt: t2,
          exists: true,
        ),
        BranchDashboardLiveSummary(
          branchId: 'b2',
          clockedInStaffCount: 4,
          lowStockAlertCount: 1,
          pendingTransferCount: 5,
          todayExpenseTotal: 79.5,
          mtdExpenseTotal: 900.0,
          updatedAt: t1,
          exists: true,
        ),
      ]);

      expect(merged.exists, isTrue);
      expect(merged.clockedInStaffCount, 10);
      expect(merged.lowStockAlertCount, 4);
      expect(merged.pendingTransferCount, 7);
      expect(merged.todayExpenseTotal, 200.0);
      expect(merged.mtdExpenseTotal, 2400.0);
      expect(merged.updatedAt, t1);
    });

    test('persists and restores SWR cache cleanly', () async {
      final summary = BranchDashboardLiveSummary(
        branchId: 'b1',
        clockedInStaffCount: 8,
        lowStockAlertCount: 2,
        pendingTransferCount: 1,
        todayExpenseTotal: 340.0,
        mtdExpenseTotal: 4200.0,
        updatedAt: DateTime(2026, 12, 24, 13, 15),
        exists: true,
      );
      await DashboardSummaryService.saveCachedLiveSummary(['b1'], summary);
      final restored =
          await DashboardSummaryService.loadCachedLiveSummary(['b1']);

      expect(restored, isNotNull);
      expect(restored!.exists, isTrue);
      expect(restored.clockedInStaffCount, 8);
      expect(restored.lowStockAlertCount, 2);
      expect(restored.pendingTransferCount, 1);
      expect(restored.todayExpenseTotal, 340.0);
    });
  });

  group('BranchMonthlyPnlSummary', () {
    test('recomputes combined foodCostPct and netProfit across branches', () {
      final merged = BranchMonthlyPnlSummary.merge(
        [
          const BranchMonthlyPnlSummary(
            monthKey: '2026-12',
            totalRevenue: 1000.0,
            totalOrders: 40,
            totalCogs: 300.0,
            totalOperatingExpenses: 200.0,
            totalLabourCost: 100.0,
            netProfit: 400.0,
            foodCostPct: 30.0,
            exists: true,
          ),
          const BranchMonthlyPnlSummary(
            monthKey: '2026-12',
            totalRevenue: 3000.0,
            totalOrders: 120,
            totalCogs: 700.0,
            totalOperatingExpenses: 400.0,
            totalLabourCost: 300.0,
            netProfit: 1600.0,
            foodCostPct: 23.3,
            exists: true,
          ),
        ],
        monthKey: '2026-12',
      );

      expect(merged.totalRevenue, 4000.0);
      expect(merged.totalOrders, 160);
      expect(merged.totalCogs, 1000.0);
      expect(merged.netProfit, 2000.0);
      expect(merged.foodCostPct, 25.0);
    });

    test('persists and restores monthly P&L SWR cache', () async {
      const pnl = BranchMonthlyPnlSummary(
        monthKey: '2026-12',
        totalRevenue: 50000.0,
        totalOrders: 950,
        totalCogs: 14000.0,
        totalOperatingExpenses: 8000.0,
        totalLabourCost: 10000.0,
        netProfit: 18000.0,
        foodCostPct: 28.0,
        exists: true,
      );
      await DashboardSummaryService.saveCachedPnlSummary(
        ['b1', 'b2'],
        '2026-12',
        pnl,
      );
      final restored = await DashboardSummaryService.loadCachedPnlSummary(
        ['b2', 'b1'], // Order-independent key
        '2026-12',
      );

      expect(restored, isNotNull);
      expect(restored!.netProfit, 18000.0);
      expect(restored.foodCostPct, 28.0);
    });

    test('formatFreshness handles null and recent timestamps', () {
      expect(DashboardSummaryService.formatFreshness(null), 'Syncing...');
      expect(
        DashboardSummaryService.formatFreshness(
          DateTime.now().subtract(const Duration(seconds: 15)),
        ),
        'Updated just now',
      );
      expect(
        DashboardSummaryService.formatFreshness(
          DateTime.now().subtract(const Duration(minutes: 7)),
        ),
        'Updated 7m ago',
      );
    });

    test('scopeKey normalizes and sorts branch IDs deterministically', () {
      expect(DashboardSummaryService.scopeKey([]), 'all');
      expect(DashboardSummaryService.scopeKey(['  ', '']), 'all');
      expect(
        DashboardSummaryService.scopeKey(['b2', 'b1', 'b2', ' b1 ']),
        'b1_b2',
      );
    });
  });
}
