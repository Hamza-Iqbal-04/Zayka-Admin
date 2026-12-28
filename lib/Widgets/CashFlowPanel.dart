// lib/Widgets/CashFlowPanel.dart
// Industry-grade P&L Waterfall widget.
// Shows: Revenue → COGS → Gross Profit → Operating Expenses (by category) → Labour → NET PROFIT

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'qore_shimmer.dart';
import '../services/analytics/financial_statement_service.dart';
import '../services/analytics/profit_loss_service.dart';
import '../utils/currency_formatter.dart';
import 'TimeUtils.dart';

class CashFlowPanel extends StatefulWidget {
  final List<String> branchIds;
  final DateTimeRange dateRange;
  final bool isDark;
  final Color cardBg;
  final Color innerBoxBg;
  final Color glassBorder;
  final Color appText;
  final Color appTextVariant;
  final List<BoxShadow> shadows;
  final VoidCallback? onExpand;

  const CashFlowPanel({
    super.key,
    required this.branchIds,
    required this.dateRange,
    this.isDark = false,
    this.cardBg = Colors.white,
    this.innerBoxBg = const Color(0xFFF8F8F8),
    this.glassBorder = const Color(0xFFE0E0E0),
    this.appText = Colors.black87,
    this.appTextVariant = Colors.black54,
    this.shadows = const [],
    this.onExpand,
  });

  @override
  State<CashFlowPanel> createState() => _CashFlowPanelState();
}

class _CashFlowPanelState extends State<CashFlowPanel> {
  late Future<FinancialStatementSnapshot> _future;
  FinancialStatementSnapshot? _lastData;

  @override
  void initState() {
    super.initState();
    _fetchData();
  }

  @override
  void didUpdateWidget(CashFlowPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.branchIds, widget.branchIds) ||
        oldWidget.dateRange != widget.dateRange) {
      _fetchData();
    }
  }

  void _fetchData() {
    final start = TimeUtils.startOfRestaurantDay(widget.dateRange.start);
    final end = TimeUtils.endOfRestaurantDay(widget.dateRange.end);
    _future = FinancialStatementService()
        .getStatementSnapshot(widget.branchIds, start, end);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<FinancialStatementSnapshot>(
      future: _future,
      builder: (context, snapshot) {
        final isLoading = snapshot.connectionState == ConnectionState.waiting;
        if (snapshot.hasData) {
          _lastData = snapshot.data;
        }

        return Container(
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            color: widget.cardBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: widget.glassBorder),
            boxShadow: widget.shadows,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF6C63FF).withOpacity(0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.account_balance_outlined,
                        color: Color(0xFF6C63FF), size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Financial Statements',
                            style: TextStyle(
                                color: widget.appText,
                                fontSize: 18,
                                fontWeight: FontWeight.w800)),
                        Text('P&L, cash movement, and balance sheet snapshot',
                            style: TextStyle(
                                color: widget.appTextVariant.withOpacity(0.6),
                                fontSize: 13)),
                      ],
                    ),
                  ),
                  if (isLoading)
                    const Padding(
                      padding: EdgeInsets.only(right: 12),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  if (widget.onExpand != null)
                    IconButton(
                      icon: Icon(Icons.fullscreen_rounded,
                          color: widget.appTextVariant),
                      tooltip: 'View Full Report',
                      onPressed: widget.onExpand,
                    ),
                ],
              ),
              const SizedBox(height: 24),

              AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: _lastData == null && isLoading
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Column(
                          children: [
                            QoreKpiGridSkeleton(count: 4, cardHeight: 92),
                            SizedBox(height: 16),
                            QoreTableSkeleton(rows: 4, columns: 3),
                          ],
                        ),
                      )
                    : snapshot.hasError && _lastData == null
                        ? _errorRow('Failed to load financial statements.')
                        : (_lastData ?? snapshot.data!).hasError
                            ? _errorRow((_lastData ?? snapshot.data!).errorMessage ??
                                'Failed to load financial statements.')
                            : _buildStatements(_lastData ?? snapshot.data!),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStatements(FinancialStatementSnapshot statement) {
    final cf = statement.cashFlow;
    final bs = statement.balanceSheet;
    final hasDiscrepancy = cf.reconciliationDiscrepancy.abs() >= 0.01;
    final warnings = <String>{
      ...statement.incomeStatement.warnings,
      ...cf.warnings,
      ...bs.warnings,
    }.toList();
    return Column(
      children: [
        _statementKpis(statement),
        if (hasDiscrepancy) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFF59E0B).withOpacity(0.1),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: const Color(0xFFF59E0B).withOpacity(0.35)),
            ),
            child: Row(
              children: [
                const Icon(Icons.info_outline_rounded,
                    color: Color(0xFFF59E0B), size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Cash reconciliation discrepancy: ${cf.reconciliationDiscrepancy < 0 ? '−' : '+'}${CurrencyFormatter.format(cf.reconciliationDiscrepancy.abs())}. Review register floats, cash drops, or manual adjustments.',
                    style: const TextStyle(
                      color: Color(0xFFB45309),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (warnings.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFF59E0B).withOpacity(0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: const Color(0xFFF59E0B).withOpacity(0.25)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: warnings
                  .map((w) => Text(
                        '• $w',
                        style: TextStyle(
                          color: widget.appTextVariant.withOpacity(0.85),
                          fontSize: 11,
                        ),
                      ))
                  .toList(),
            ),
          ),
        ],
        const SizedBox(height: 18),
        _buildWaterfall(statement),
      ],
    );
  }

  Widget _statementKpis(FinancialStatementSnapshot statement) {
    final cf = statement.cashFlow;
    final bs = statement.balanceSheet;
    final netColor = cf.netChangeInCash >= 0
        ? const Color(0xFF22C55E)
        : const Color(0xFFEF4444);
    final balanceColor =
        bs.isBalanced ? const Color(0xFF22C55E) : const Color(0xFFEF4444);

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 760;
        final cards = [
          _statementKpiCard(
            'Cash In',
            CurrencyFormatter.format(cf.totalOperatingCashInflow),
            Icons.arrow_downward_rounded,
            const Color(0xFF22C55E),
          ),
          _statementKpiCard(
            'Cash Out',
            CurrencyFormatter.format(cf.totalOperatingCashOutflow),
            Icons.arrow_upward_rounded,
            const Color(0xFFEF4444),
          ),
          _statementKpiCard(
            'Net Cash Change',
            CurrencyFormatter.format(cf.netChangeInCash),
            Icons.account_balance_wallet_outlined,
            netColor,
          ),
          _statementKpiCard(
            'Balance Check',
            CurrencyFormatter.format(bs.balanceCheck),
            Icons.balance_rounded,
            balanceColor,
          ),
        ];

        if (compact) {
          return Column(
            children: cards
                .map((card) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: card,
                    ))
                .toList(),
          );
        }

        return Row(
          children: [
            for (var i = 0; i < cards.length; i++) ...[
              Expanded(child: cards[i]),
              if (i != cards.length - 1) const SizedBox(width: 10),
            ],
          ],
        );
      },
    );
  }

  Widget _statementKpiCard(
    String label,
    String value,
    IconData icon,
    Color color,
  ) {
    return Container(
      constraints: const BoxConstraints(minHeight: 84),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: widget.innerBoxBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: widget.glassBorder),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color.withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: widget.appTextVariant.withOpacity(0.65),
                        fontSize: 11,
                        fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: color,
                        fontSize: 14,
                        fontWeight: FontWeight.w900)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWaterfall(FinancialStatementSnapshot statement) {
    final pnl = statement.incomeStatement;
    final cf = statement.cashFlow;
    final bs = statement.balanceSheet;
    final hasStatementBalances = cf.beginningCashBalance != 0 ||
        cf.endingCashBalance != 0 ||
        cf.registerCashBalance != 0 ||
        cf.totalOperatingCashInflow != 0 ||
        cf.totalOperatingCashOutflow != 0 ||
        bs.totalAssets != 0 ||
        bs.totalLiabilities != 0 ||
        bs.totalEquity != 0;
    final noData = pnl.totalRevenue == 0 &&
        pnl.totalOperatingExpenses == 0 &&
        pnl.totalLabourCost == 0 &&
        pnl.aggregatorOrderCount == 0 &&
        !hasStatementBalances;

    if (noData) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Center(
          child: Column(
            children: [
              Icon(Icons.bar_chart_outlined,
                  size: 52, color: widget.appTextVariant.withOpacity(0.2)),
              const SizedBox(height: 12),
              Text('No data for this period.',
                  style: TextStyle(
                      color: widget.appTextVariant.withOpacity(0.5),
                      fontSize: 14)),
              const SizedBox(height: 6),
              Text('Add expenses and process orders to see your P&L.',
                  style: TextStyle(
                      color: widget.appTextVariant.withOpacity(0.35),
                      fontSize: 12)),
            ],
          ),
        ),
      );
    }

    final profitColor =
        pnl.netProfit >= 0 ? const Color(0xFF22C55E) : const Color(0xFFEF4444);
    final grossColor = pnl.grossProfit >= 0
        ? const Color(0xFF3B82F6)
        : const Color(0xFFEF4444);

    return Column(
      children: [
        // ── Revenue ─────────────────────────────────────────────────────────
        _waterfallHeader(
          label: 'Total Revenue',
          icon: Icons.account_balance_wallet_rounded,
          amount: pnl.totalRevenue,
          pct: 100.0,
          color: const Color(0xFF3B82F6),
          isPositive: true,
          isHeader: true,
        ),
        if (pnl.totalDiscounts > 0 || pnl.totalRefunds > 0 || pnl.totalTax > 0) ...[
          if (pnl.grossSales > pnl.totalRevenue)
            _subtotalRow(
              label: '→ Gross Sales (before discounts/refunds)',
              amount: pnl.grossSales,
              pct: pnl.totalRevenue > 0
                  ? (pnl.grossSales / pnl.totalRevenue) * 100
                  : 0,
              colorOverride: const Color(0xFF64748B),
              isAddition: true,
            ),
          if (pnl.totalDiscounts > 0)
            _subtotalRow(
              label: '→ Discounts & Promos Given',
              amount: pnl.totalDiscounts,
              pct: pnl.totalRevenue > 0
                  ? (pnl.totalDiscounts / pnl.totalRevenue) * 100
                  : 0,
              colorOverride: const Color(0xFFF59E0B),
            ),
          if (pnl.totalRefunds > 0)
            _subtotalRow(
              label: '→ Partial Refunds Deducted',
              amount: pnl.totalRefunds,
              pct: pnl.totalRevenue > 0
                  ? (pnl.totalRefunds / pnl.totalRevenue) * 100
                  : 0,
              colorOverride: const Color(0xFFEF4444),
            ),
          if (pnl.totalTax > 0)
            _subtotalRow(
              label: '→ Tax / VAT Recorded in Orders',
              amount: pnl.totalTax,
              pct: pnl.totalRevenue > 0
                  ? (pnl.totalTax / pnl.totalRevenue) * 100
                  : 0,
              colorOverride: const Color(0xFF6366F1),
              isAddition: true,
            ),
        ],
        if (pnl.pointsRevenue > 0) ...[
          _subtotalRow(
            label: '→ Real Money (Cash, Card, Online)',
            amount: pnl.realMoneyRevenue,
            pct: pnl.totalRevenue > 0 ? (pnl.realMoneyRevenue / pnl.totalRevenue) * 100 : 0,
            colorOverride: const Color(0xFF3B82F6),
            isAddition: true,
          ),
          _subtotalRow(
            label: '→ Loyalty Points',
            amount: pnl.pointsRevenue,
            pct: pnl.totalRevenue > 0 ? (pnl.pointsRevenue / pnl.totalRevenue) * 100 : 0,
            colorOverride: const Color(0xFFF59E0B),
            isAddition: true,
          ),
        ],
        _divider(),

        // ── COGS ────────────────────────────────────────────────────────────
        _waterfallRow(
          label: 'Cost of Goods Sold (COGS)',
          subtitle: () {
            final parts = <String>['Dish costs × quantities sold'];
            if (pnl.wasteLoss > 0) {
              parts.add('+ ${CurrencyFormatter.format(pnl.wasteLoss)} waste');
            }
            if (pnl.interBranchTransferCredit > 0) {
              parts.add(
                  '− ${CurrencyFormatter.format(pnl.interBranchTransferCredit)} transfer-out credit');
            }
            return parts.join(' ');
          }(),
          icon: Icons.restaurant_rounded,
          amount: pnl.totalCogs,
          pct: pnl.foodCostPct,
          color: const Color(0xFFF59E0B),
          isDeduction: true,
          badgeText: pnl.isCogsReliable
              ? _fcBadge(pnl.foodCostPct)
              : (pnl.cogsBasis == 'periodic_inventory'
                  ? 'Periodic Est.'
                  : 'Incomplete'),
          badgeColor: !pnl.isCogsReliable
              ? const Color(0xFFF59E0B)
              : (pnl.foodCostPct <= 30
                  ? const Color(0xFF22C55E)
                  : pnl.foodCostPct <= 40
                      ? const Color(0xFFF59E0B)
                      : const Color(0xFFEF4444)),
        ),
        _divider(dashed: true),

        // ── Gross Profit ────────────────────────────────────────────────────
        _waterfallHeader(
          label: 'Gross Profit',
          icon: Icons.bar_chart_rounded,
          amount: pnl.grossProfit,
          pct: pnl.totalRevenue > 0
              ? (pnl.grossProfit / pnl.totalRevenue) * 100
              : 0,
          color: grossColor,
          isPositive: pnl.grossProfit >= 0,
          isHeader: true,
          subtitle: 'Revenue minus food cost',
        ),

        if (pnl.totalOperatingExpenses > 0 || pnl.totalLabourCost > 0) ...[
          const SizedBox(height: 16),
          _sectionLabel('OPERATING EXPENSES DEDUCTED FROM PROFIT'),
          const SizedBox(height: 8),

          if (pnl.aggregatorDeductions > 0)
            _waterfallRow(
              label: 'Aggregator Deductions',
              subtitle:
                  '${pnl.aggregatorOrderCount} orders · gross ${CurrencyFormatter.format(pnl.aggregatorGrossSales)}',
              icon: Icons.local_offer_rounded,
              amount: pnl.aggregatorDeductions,
              pct: pnl.totalRevenue > 0
                  ? (pnl.aggregatorDeductions / pnl.totalRevenue) * 100
                  : 0,
              color: const Color(0xFFE11D48),
              isDeduction: true,
            ),

          if (pnl.aggregatorOwnRiderCost > 0)
            _waterfallRow(
              label: 'Own Rider Cost for Aggregators',
              subtitle: 'Delivery rate paid outside aggregator settlement',
              icon: Icons.two_wheeler_rounded,
              amount: pnl.aggregatorOwnRiderCost,
              pct: pnl.totalRevenue > 0
                  ? (pnl.aggregatorOwnRiderCost / pnl.totalRevenue) * 100
                  : 0,
              color: const Color(0xFF7C3AED),
              isDeduction: true,
            ),

          // ── Expense categories (skip aggregator keys shown above) ─────
          ...pnl.expensesByCategory.entries
              .where((e) =>
                  e.value > 0 &&
                  e.key != 'aggregator_commission' &&
                  e.key != 'aggregator_own_rider')
              .map((e) => _waterfallRow(
                    label: ProfitLossService.categoryLabel(e.key),
                    icon: ProfitLossService.categoryIcon(e.key),
                    amount: e.value,
                    pct: pnl.totalRevenue > 0
                        ? (e.value / pnl.totalRevenue) * 100
                        : 0,
                    color: const Color(0xFFEF4444),
                    isDeduction: true,
                  )),

          if (pnl.totalOperatingExpenses > 0)
            _subtotalRow(
              label: 'Total Operating Expenses',
              amount: pnl.totalOperatingExpenses,
              pct: pnl.totalRevenue > 0
                  ? (pnl.totalOperatingExpenses / pnl.totalRevenue) * 100
                  : 0,
            ),

          // ── Labour Cost ────────────────────────────────────────────────
          if (pnl.totalLabourCost > 0) ...[
            const SizedBox(height: 8),
            _waterfallRow(
              label: 'Labour Cost (Salary, Prorated)',
              subtitle: pnl.labourCostFromSavedRun
                  ? '${pnl.staffCount} staff from locked payroll snapshot'
                  : '${pnl.staffCount} staff projected from attendance for ${pnl.rangeDays} days',
              icon: Icons.engineering_rounded,
              amount: pnl.totalLabourCost,
              pct: pnl.totalRevenue > 0
                  ? (pnl.totalLabourCost / pnl.totalRevenue) * 100
                  : 0,
              color: const Color(0xFF8B5CF6),
              isDeduction: true,
            ),
          ],

          _divider(dashed: true),
        ],

        // ── Net Profit ──────────────────────────────────────────────────────
        const SizedBox(height: 4),
        _waterfallHeader(
          label: 'NET PROFIT',
          icon: pnl.netProfit >= 0 ? Icons.check_circle_rounded : Icons.warning_amber_rounded,
          amount: pnl.netProfit,
          pct: pnl.netMarginPct,
          color: profitColor,
          isPositive: pnl.netProfit >= 0,
          isHeader: true,
          isNetProfit: true,
          subtitle: 'After COGS, expenses & labour costs',
        ),

        if (pnl.pointsRevenue > 0 || pnl.pointsProfit != 0) ...[
          _subtotalRow(
            label: '→ Real Money Net Profit',
            amount: pnl.realMoneyProfit,
            pct: pnl.totalRevenue > 0
                ? (pnl.realMoneyProfit / pnl.totalRevenue) * 100
                : 0,
            colorOverride: pnl.realMoneyProfit >= 0
                ? const Color(0xFF3B82F6)
                : const Color(0xFFEF4444),
            isAddition: true,
          ),
          _subtotalRow(
            label: '→ Loyalty / Points Net Margin',
            amount: pnl.pointsProfit,
            pct: pnl.totalRevenue > 0
                ? (pnl.pointsProfit / pnl.totalRevenue) * 100
                : 0,
            colorOverride: pnl.pointsProfit >= 0
                ? const Color(0xFFF59E0B)
                : const Color(0xFFEF4444),
            isAddition: true,
          ),
        ],

        // ── Insight bar ─────────────────────────────────────────────────────
        const SizedBox(height: 16),
        _insightBar(pnl),
      ],
    );
  }

  Widget _waterfallHeader({
    required String label,
    required IconData icon,
    required double amount,
    required double pct,
    required Color color,
    required bool isPositive,
    required bool isHeader,
    bool isNetProfit = false,
    String? subtitle,
  }) {
    return Container(
      padding:
          EdgeInsets.symmetric(horizontal: 16, vertical: isNetProfit ? 16 : 12),
      decoration: BoxDecoration(
        color: color.withOpacity(isNetProfit ? 0.1 : 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: color.withOpacity(isNetProfit ? 0.4 : 0.15),
            width: isNetProfit ? 1.5 : 1),
      ),
      child: Row(
        children: [
          Icon(icon, size: 22, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(
                        fontSize: isNetProfit ? 15 : 14,
                        fontWeight: FontWeight.w800,
                        color: color,
                        letterSpacing: isNetProfit ? 0.5 : 0)),
                if (subtitle != null)
                  Text(subtitle,
                      style: TextStyle(
                          fontSize: 11,
                          color: widget.appTextVariant.withOpacity(0.6))),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${amount < 0 ? '−' : ''}${CurrencyFormatter.format(amount.abs())}',
                style: TextStyle(
                    fontSize: isNetProfit ? 18 : 16,
                    fontWeight: FontWeight.w900,
                    color: color),
              ),
              Text('${pct.toStringAsFixed(1)}% of revenue',
                  style: TextStyle(
                      fontSize: 10,
                      color: widget.appTextVariant.withOpacity(0.6))),
            ],
          ),
        ],
      ),
    );
  }

  Widget _waterfallRow({
    required String label,
    required IconData icon,
    required double amount,
    required double pct,
    required Color color,
    required bool isDeduction,
    String? subtitle,
    String? badgeText,
    Color? badgeColor,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
      child: Row(
        children: [
          // indent line
          Container(
              width: 3,
              height: 40,
              margin: const EdgeInsets.only(right: 12),
              decoration: BoxDecoration(
                  color: color.withOpacity(0.25),
                  borderRadius: BorderRadius.circular(2))),
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                        child: Text(label,
                            style: TextStyle(
                                fontSize: 13,
                                color: widget.appText,
                                fontWeight: FontWeight.w600))),
                    if (badgeText != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                            color: (badgeColor ?? color).withOpacity(0.1),
                            borderRadius: BorderRadius.circular(4)),
                        child: Text(badgeText,
                            style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: badgeColor ?? color)),
                      ),
                    ],
                  ],
                ),
                if (subtitle != null)
                  Text(subtitle,
                      style: TextStyle(
                          fontSize: 10,
                          color: widget.appTextVariant.withOpacity(0.55))),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Row(
                children: [
                  Text(isDeduction ? '− ' : '',
                      style: TextStyle(
                          color: color,
                          fontWeight: FontWeight.w900,
                          fontSize: 13)),
                  Text(CurrencyFormatter.format(amount),
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: color)),
                ],
              ),
              Text('${pct.toStringAsFixed(1)}%',
                  style: TextStyle(
                      fontSize: 10,
                      color: widget.appTextVariant.withOpacity(0.5))),
            ],
          ),
        ],
      ),
    );
  }

  Widget _subtotalRow({
    required String label,
    required double amount,
    required double pct,
    Color? colorOverride,
    bool isAddition = false,
  }) {
    final color = colorOverride ?? const Color(0xFFEF4444);
    final sign = isAddition
        ? (amount < 0 ? '−' : '')
        : '− ';
    return Container(
      margin: const EdgeInsets.only(top: 4, left: 4, right: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withOpacity(0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.15)),
      ),
      child: Row(
        children: [
          const SizedBox(width: 14),
          Expanded(
            child: Text(label,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: widget.appText)),
          ),
          Text('$sign${CurrencyFormatter.format(amount.abs())}',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: color)),
          const SizedBox(width: 8),
          Text('${pct.toStringAsFixed(1)}%',
              style: TextStyle(
                  fontSize: 10, color: widget.appTextVariant.withOpacity(0.5))),
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 4),
        child: Text(text,
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.2,
                color: widget.appTextVariant.withOpacity(0.5))),
      );

  Widget _divider({bool dashed = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: dashed
            ? LayoutBuilder(
                builder: (context, constraints) {
                  final boxWidth = 4.0;
                  final dashCount =
                      (constraints.constrainWidth() / (2 * boxWidth)).floor();
                  return Flex(
                    direction: Axis.horizontal,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: List.generate(dashCount, (_) {
                      return SizedBox(
                        width: boxWidth,
                        height: 1,
                        child: DecoratedBox(
                          decoration: BoxDecoration(color: widget.glassBorder),
                        ),
                      );
                    }),
                  );
                },
              )
            : Divider(color: widget.glassBorder, height: 1),
      );

  Widget _insightBar(ProfitLossSnapshot pnl) {
    final netColor =
        pnl.netProfit >= 0 ? const Color(0xFF22C55E) : const Color(0xFFEF4444);
    final icon = pnl.netProfit >= 0
        ? Icons.check_circle_outline_rounded
        : Icons.warning_amber_rounded;
    String message;
    if (pnl.totalRevenue == 0) {
      message = 'No revenue recorded for this period.';
    } else if (pnl.netProfit >= 0) {
      message = 'Net margin is ${pnl.netMarginPct.toStringAsFixed(1)}%. '
          'Food cost ${pnl.foodCostPct.toStringAsFixed(1)}% + expenses ${pnl.totalRevenue > 0 ? ((pnl.totalOperatingExpenses / pnl.totalRevenue) * 100).toStringAsFixed(1) : '0.0'}% + labour ${pnl.totalRevenue > 0 ? ((pnl.totalLabourCost / pnl.totalRevenue) * 100).toStringAsFixed(1) : '0.0'}% of revenue. '
          'Aggregator deductions: ${CurrencyFormatter.format(pnl.aggregatorDeductions)} across ${pnl.aggregatorOrderCount} orders.';
    } else {
      message =
          'Operating at a loss. Total deductions (${CurrencyFormatter.format(pnl.totalCogs + pnl.totalOperatingExpenses + pnl.totalLabourCost)}) exceed revenue (${CurrencyFormatter.format(pnl.totalRevenue)}). Aggregator deductions: ${CurrencyFormatter.format(pnl.aggregatorDeductions)} across ${pnl.aggregatorOrderCount} orders.';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: netColor.withOpacity(0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: netColor.withOpacity(0.2)),
      ),
      child: Row(
        children: [
          Icon(icon, color: netColor, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(message,
                style: TextStyle(
                    color: netColor,
                    fontWeight: FontWeight.w600,
                    fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _errorRow(String msg) => Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            const Icon(Icons.error_outline, color: Color(0xFFEF4444), size: 18),
            const SizedBox(width: 8),
            Expanded(
                child: Text(msg,
                    style: TextStyle(
                        color: widget.appTextVariant.withOpacity(0.7),
                        fontSize: 13))),
          ],
        ),
      );

  String _fcBadge(double pct) {
    if (pct <= 30) return '✓ Healthy';
    if (pct <= 40) return '! High';
    return '!! Critical';
  }
}
