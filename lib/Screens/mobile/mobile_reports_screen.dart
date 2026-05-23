import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../Widgets/ExportReportDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/mobile/qore_mobile_branch_selector.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';

enum MobileReportKind { sales, finance, operations }

class MobileReportsScreen extends StatelessWidget {
  const MobileReportsScreen({
    super.key,
    required this.kind,
  });

  final MobileReportKind kind;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final features = context.watch<AppFeatureService>();
    final sections = _sectionsFor(kind)
        .where(
          (section) => FeatureAccessMatrix.requirementForReportSection(
            section.key,
          ).allows(features, isDevAdmin: false),
        )
        .toList(growable: false);

    if (kind == MobileReportKind.sales && sections.isNotEmpty) {
      return _MobileSalesReportView(sections: sections);
    }

    return QoreMobileScaffold(
      child: sections.isEmpty
          ? QoreMobileAsyncState(
              title: '${_titleFor(kind)} is not enabled',
              message: 'Enabled report sections will appear here.',
              icon: _iconFor(kind),
            )
          : ListView(
              padding: qoreMobileContentPadding,
              children: [
                QoreMobileHeader(
                  title: _titleFor(kind),
                  subtitle: 'Choose a section or export the report',
                  icon: _iconFor(kind),
                  actions: [
                    IconButton(
                      tooltip: 'Export visible sections',
                      onPressed: () => ExportReportDialog.show(
                        context,
                        preSelectedSections:
                            sections.map((section) => section.key).toSet(),
                      ),
                      icon: const Icon(Icons.download_rounded),
                    ),
                  ],
                ),
                QoreMobileCard(
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${sections.length} section${sections.length == 1 ? '' : 's'} available',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w900,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      QoreMobileStatusBadge(
                        label: 'Tier allowed',
                        color: colors.success,
                        icon: Icons.verified_rounded,
                      ),
                    ],
                  ),
                ),
                for (final section in sections)
                  QoreMobileCard(
                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    onTap: () => ExportReportDialog.show(
                      context,
                      preSelectedSections: {section.key},
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: section.color.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Icon(section.icon, color: section.color),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                section.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.textPrimary,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                section.description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.textMuted,
                                  fontSize: 12.5,
                                  height: 1.25,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded,
                            color: colors.textMuted),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  static String _titleFor(MobileReportKind kind) {
    return switch (kind) {
      MobileReportKind.sales => 'Sales Report',
      MobileReportKind.finance => 'Finance Report',
      MobileReportKind.operations => 'Operations Report',
    };
  }

  static IconData _iconFor(MobileReportKind kind) {
    return switch (kind) {
      MobileReportKind.sales => Icons.bar_chart_rounded,
      MobileReportKind.finance => Icons.account_balance_rounded,
      MobileReportKind.operations => Icons.insights_rounded,
    };
  }

  static List<_MobileReportSection> _sectionsFor(MobileReportKind kind) {
    return switch (kind) {
      MobileReportKind.sales => const [
          _MobileReportSection(
            key: 'sales_summary',
            label: 'Sales Summary',
            description: 'Orders, revenue, AOV, and sales trend',
            icon: Icons.summarize_rounded,
            color: Color(0xFF2563EB),
          ),
          _MobileReportSection(
            key: 'order_details',
            label: 'Order Details',
            description: 'Line-by-line order listing',
            icon: Icons.list_alt_rounded,
            color: Color(0xFF7C3AED),
          ),
          _MobileReportSection(
            key: 'revenue_by_source',
            label: 'Revenue by Source',
            description: 'POS, app, aggregator, and website source split',
            icon: Icons.pie_chart_rounded,
            color: Color(0xFF0891B2),
          ),
          _MobileReportSection(
            key: 'revenue_by_branch',
            label: 'Revenue by Branch',
            description: 'Branch-wise sales and order split',
            icon: Icons.storefront_rounded,
            color: Color(0xFF2563EB),
          ),
          _MobileReportSection(
            key: 'aggregator_summary',
            label: 'Aggregator Overview',
            description: 'Aggregator orders, gross sales, and net total',
            icon: Icons.hub_rounded,
            color: Color(0xFF9333EA),
          ),
          _MobileReportSection(
            key: 'aggregator_commission',
            label: 'Aggregator Commission',
            description: 'Commissions, rider costs, and fees',
            icon: Icons.percent_rounded,
            color: Color(0xFFDB2777),
          ),
          _MobileReportSection(
            key: 'aggregator_sales_history',
            label: 'Aggregator History',
            description: 'Order-level history for aggregator sources',
            icon: Icons.receipt_long_rounded,
            color: Color(0xFF0F766E),
          ),
          _MobileReportSection(
            key: 'item_wise_sales',
            label: 'Item-wise Sales',
            description: 'Best-selling dishes and quantities',
            icon: Icons.restaurant_rounded,
            color: Color(0xFF059669),
          ),
          _MobileReportSection(
            key: 'customer_summary',
            label: 'Customer Orders',
            description: 'Customer order count and spend',
            icon: Icons.contact_mail_rounded,
            color: Color(0xFFEA580C),
          ),
        ],
      MobileReportKind.finance => const [
          _MobileReportSection(
            key: 'expense_summary',
            label: 'Expense Summary',
            description: 'Paid expenses and categories',
            icon: Icons.receipt_long_rounded,
            color: Color(0xFFDC2626),
          ),
          _MobileReportSection(
            key: 'cash_flow',
            label: 'Cash Flow',
            description: 'Cash in, cash out, and P&L movement',
            icon: Icons.account_balance_wallet_rounded,
            color: Color(0xFF0F766E),
          ),
          _MobileReportSection(
            key: 'balance_sheet',
            label: 'Balance Sheet',
            description: 'Assets, liabilities, and equity',
            icon: Icons.balance_rounded,
            color: Color(0xFF4F46E5),
          ),
          _MobileReportSection(
            key: 'profit_margin',
            label: 'Profit & Margin',
            description: 'Item cost, sales price, and margin',
            icon: Icons.trending_up_rounded,
            color: Color(0xFF16A34A),
          ),
          _MobileReportSection(
            key: 'payroll_summary',
            label: 'Payroll & Salaries',
            description: 'Payroll runs and salary totals',
            icon: Icons.payments_rounded,
            color: Color(0xFF9333EA),
          ),
        ],
      MobileReportKind.operations => const [
          _MobileReportSection(
            key: 'inventory_stock',
            label: 'Inventory & Stock',
            description: 'Stock levels, low alerts, and inventory value',
            icon: Icons.inventory_2_rounded,
            color: Color(0xFF2563EB),
          ),
          _MobileReportSection(
            key: 'supplier_summary',
            label: 'Supplier Purchases',
            description: 'POs, suppliers, ingredients, and received cost',
            icon: Icons.local_shipping_rounded,
            color: Color(0xFFEA580C),
          ),
          _MobileReportSection(
            key: 'staff_summary',
            label: 'Staff Summary',
            description: 'Staff count and operational HR summary',
            icon: Icons.groups_rounded,
            color: Color(0xFF7C3AED),
          ),
          _MobileReportSection(
            key: 'ck_transfers',
            label: 'CK Transfers',
            description: 'Central Kitchen stock and dish transfers',
            icon: Icons.factory_rounded,
            color: Color(0xFF0891B2),
          ),
          _MobileReportSection(
            key: 'promotions_performance',
            label: 'Promotions',
            description: 'Campaign, coupon, and deal usage',
            icon: Icons.campaign_rounded,
            color: Color(0xFFDB2777),
          ),
        ],
    };
  }
}

class _MobileSalesReportView extends StatefulWidget {
  const _MobileSalesReportView({required this.sections});

  final List<_MobileReportSection> sections;

  @override
  State<_MobileSalesReportView> createState() => _MobileSalesReportViewState();
}

class _MobileSalesReportViewState extends State<_MobileSalesReportView> {
  late DateTimeRange _dateRange;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _dateRange = DateTimeRange(
      start: DateTime(now.year, now.month, 1),
      end: DateTime(now.year, now.month, now.day, 23, 59, 59),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final branchFilter = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);

    return QoreMobileScaffold(
      child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _salesOrdersStream(branchIds, userScope.isSuperAdmin),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return QoreMobileAsyncState(
              title: 'Sales report unavailable',
              message: 'Sales data could not refresh right now.',
              icon: Icons.cloud_off_rounded,
              onRetry: () => setState(() {}),
            );
          }
          if (snapshot.connectionState == ConnectionState.waiting &&
              !snapshot.hasData) {
            return const QoreMobileAsyncState(
              title: 'Loading sales report',
              message: 'Calculating sales for the selected period.',
              icon: Icons.bar_chart_rounded,
              isLoading: true,
            );
          }

          final rows = _buildSalesRows(snapshot.data?.docs ?? const []);
          final summary = _SalesSummary.fromRows(rows);

          return RefreshIndicator(
            color: colors.primary,
            onRefresh: () async => setState(() {}),
            child: ListView(
              padding: qoreMobileContentPadding,
              children: [
                QoreMobileHeader(
                  title: 'Sales Report',
                  subtitle: 'KPIs, source split, item sales, and orders',
                  icon: Icons.bar_chart_rounded,
                  actions: [
                    if (userScope.branchIds.length > 1)
                      const QoreMobileBranchSelector(
                        allowAllBranches: true,
                        compact: true,
                      ),
                    IconButton(
                      tooltip: 'Export sales report',
                      onPressed: () => ExportReportDialog.show(
                        context,
                        preSelectedSections: widget.sections
                            .map((section) => section.key)
                            .toSet(),
                      ),
                      icon: const Icon(Icons.download_rounded),
                    ),
                  ],
                ),
                QoreMobileCard(
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${DateFormat('MMM d').format(_dateRange.start)} - ${DateFormat('MMM d, yyyy').format(_dateRange.end)}',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _pickDateRange,
                        icon: const Icon(Icons.date_range_rounded, size: 18),
                        label: const Text('Change'),
                      ),
                    ],
                  ),
                ),
                _buildKpiGrid(summary),
                const QoreMobileSectionTitle(
                  title: 'Revenue by Source',
                  icon: Icons.pie_chart_rounded,
                ),
                _buildBreakdownCard(summary.revenueBySource,
                    emptyLabel: 'No source data yet'),
                const QoreMobileSectionTitle(
                  title: 'Item-wise Sales',
                  icon: Icons.restaurant_menu_rounded,
                ),
                _buildItemsCard(summary.itemQuantities, summary.itemRevenue),
                const QoreMobileSectionTitle(
                  title: 'Recent Orders',
                  icon: Icons.receipt_long_rounded,
                ),
                if (rows.isEmpty)
                  const QoreMobileAsyncState(
                    title: 'No sales found',
                    message: 'No completed orders match this date and branch.',
                    icon: Icons.receipt_long_outlined,
                  )
                else
                  for (final row in rows.take(12))
                    QoreMobileCard(
                      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  row.orderNumber,
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${row.sourceLabel} • ${DateFormat('MMM d, h:mm a').format(row.timestamp)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color: colors.textMuted, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            CurrencyFormatter.format(row.total),
                            style: TextStyle(
                              color: colors.primary,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ],
                      ),
                    ),
              ],
            ),
          );
        },
      ),
    );
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> _salesOrdersStream(
    List<String> branchIds,
    bool isSuperAdmin,
  ) {
    final base = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('timestamp',
            isGreaterThanOrEqualTo: Timestamp.fromDate(_dateRange.start))
        .where('timestamp',
            isLessThanOrEqualTo: Timestamp.fromDate(_dateRange.end))
        .orderBy('timestamp', descending: true)
        .limit(800);
    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: base,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin && branchIds.isEmpty,
      operation: 'mobile sales report',
    );
  }

  Future<void> _pickDateRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      initialDateRange: _dateRange,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _dateRange = DateTimeRange(
        start:
            DateTime(picked.start.year, picked.start.month, picked.start.day),
        end: DateTime(
          picked.end.year,
          picked.end.month,
          picked.end.day,
          23,
          59,
          59,
        ),
      );
    });
  }

  List<_SalesRow> _buildSalesRows(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    return docs
        .map((doc) => _SalesRow.fromDoc(doc))
        .where((row) => row.isSalesOrder)
        .toList(growable: false);
  }

  Widget _buildKpiGrid(_SalesSummary summary) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final cardWidth = constraints.maxWidth >= 360
              ? ((constraints.maxWidth - 12) / 2).floorToDouble()
              : constraints.maxWidth;
          return Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              SizedBox(
                width: cardWidth,
                child: QoreMobileStatCard(
                  title: 'Revenue',
                  value: CurrencyFormatter.format(summary.revenue),
                  icon: Icons.payments_rounded,
                  color: const Color(0xFF2563EB),
                ),
              ),
              SizedBox(
                width: cardWidth,
                child: QoreMobileStatCard(
                  title: 'Orders',
                  value: summary.orderCount.toString(),
                  icon: Icons.receipt_long_rounded,
                  color: const Color(0xFF059669),
                ),
              ),
              SizedBox(
                width: cardWidth,
                child: QoreMobileStatCard(
                  title: 'Average Order',
                  value: CurrencyFormatter.format(summary.averageOrder),
                  icon: Icons.trending_up_rounded,
                  color: const Color(0xFF7C3AED),
                ),
              ),
              SizedBox(
                width: cardWidth,
                child: QoreMobileStatCard(
                  title: 'Website',
                  value: CurrencyFormatter.format(
                    summary.revenueBySource['Website'] ?? 0,
                  ),
                  icon: Icons.language_rounded,
                  color: const Color(0xFFEA580C),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildBreakdownCard(
    Map<String, double> values, {
    required String emptyLabel,
  }) {
    final colors = context.appColors;
    final sorted = values.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return QoreMobileCard(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: sorted.isEmpty
          ? Text(emptyLabel, style: TextStyle(color: colors.textMuted))
          : Column(
              children: [
                for (final entry in sorted.take(8))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            entry.key,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        Text(
                          CurrencyFormatter.format(entry.value),
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _buildItemsCard(
    Map<String, int> quantities,
    Map<String, double> revenue,
  ) {
    final colors = context.appColors;
    final sorted = quantities.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return QoreMobileCard(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: sorted.isEmpty
          ? Text('No item sales yet.',
              style: TextStyle(color: colors.textMuted))
          : Column(
              children: [
                for (final entry in sorted.take(10))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            entry.key,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        QoreMobileStatusBadge(
                          label: '${entry.value} sold',
                          color: colors.primary,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          CurrencyFormatter.format(revenue[entry.key] ?? 0),
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

class _SalesRow {
  const _SalesRow({
    required this.orderNumber,
    required this.timestamp,
    required this.total,
    required this.status,
    required this.sourceLabel,
    required this.items,
  });

  final String orderNumber;
  final DateTime timestamp;
  final double total;
  final String status;
  final String sourceLabel;
  final List<Map<String, dynamic>> items;

  bool get isSalesOrder {
    const excluded = {'cancelled', 'void', 'refunded', 'draft'};
    return !excluded.contains(status);
  }

  factory _SalesRow.fromDoc(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data();
    final timestamp = (data['timestamp'] is Timestamp)
        ? (data['timestamp'] as Timestamp).toDate()
        : DateTime.tryParse(data['timestamp']?.toString() ?? '') ??
            DateTime.now();
    final items = (data['items'] is List)
        ? (data['items'] as List)
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList(growable: false)
        : const <Map<String, dynamic>>[];
    return _SalesRow(
      orderNumber:
          '#${data['dailyOrderNumber'] ?? data['orderNumber'] ?? doc.id.substring(0, doc.id.length < 8 ? doc.id.length : 8)}',
      timestamp: timestamp,
      total:
          _numValue(data['totalAmount'] ?? data['total'] ?? data['grandTotal']),
      status: (data['status'] ?? data['orderStatus'] ?? '')
          .toString()
          .toLowerCase(),
      sourceLabel: _sourceLabel(data),
      items: items,
    );
  }

  static String _sourceLabel(Map<String, dynamic> data) {
    final raw = (data['source'] ??
            data['orderSource'] ??
            data['Order_source'] ??
            data['platform'] ??
            data['Order_type'] ??
            '')
        .toString()
        .trim()
        .toLowerCase();
    if (raw.contains('website') || raw == 'web') return 'Website';
    if (raw.contains('aggregator') ||
        raw.contains('talabat') ||
        raw.contains('rafeeq') ||
        raw.contains('snoonu')) {
      return 'Aggregator';
    }
    if (raw.contains('take')) return 'Takeaway';
    if (raw.contains('delivery')) return 'Delivery';
    if (raw.contains('dine')) return 'Dine-In';
    if (raw.contains('pos')) return 'POS';
    return 'POS';
  }
}

class _SalesSummary {
  const _SalesSummary({
    required this.orderCount,
    required this.revenue,
    required this.revenueBySource,
    required this.itemQuantities,
    required this.itemRevenue,
  });

  final int orderCount;
  final double revenue;
  final Map<String, double> revenueBySource;
  final Map<String, int> itemQuantities;
  final Map<String, double> itemRevenue;

  double get averageOrder => orderCount == 0 ? 0 : revenue / orderCount;

  factory _SalesSummary.fromRows(List<_SalesRow> rows) {
    final bySource = <String, double>{};
    final itemQty = <String, int>{};
    final itemRev = <String, double>{};
    double total = 0;

    for (final row in rows) {
      total += row.total;
      bySource[row.sourceLabel] = (bySource[row.sourceLabel] ?? 0) + row.total;
      for (final item in row.items) {
        final name = (item['name'] ??
                item['itemName'] ??
                item['menuItemName'] ??
                item['title'] ??
                'Item')
            .toString();
        final qty = _numValue(item['quantity'] ?? item['qty']).round();
        final lineTotal =
            _numValue(item['lineTotal'] ?? item['total'] ?? item['price']) *
                (item.containsKey('lineTotal') || item.containsKey('total')
                    ? 1
                    : (qty <= 0 ? 1 : qty));
        itemQty[name] = (itemQty[name] ?? 0) + (qty <= 0 ? 1 : qty);
        itemRev[name] = (itemRev[name] ?? 0) + lineTotal;
      }
    }

    return _SalesSummary(
      orderCount: rows.length,
      revenue: total,
      revenueBySource: bySource,
      itemQuantities: itemQty,
      itemRevenue: itemRev,
    );
  }
}

double _numValue(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? 0;
}

class _MobileReportSection {
  const _MobileReportSection({
    required this.key,
    required this.label,
    required this.description,
    required this.icon,
    required this.color,
  });

  final String key;
  final String label;
  final String description;
  final IconData icon;
  final Color color;
}
