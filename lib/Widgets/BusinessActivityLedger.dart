// lib/Widgets/BusinessActivityLedger.dart
// Industry-grade Business Activity Ledger & Audit Log Widget.
// Provides complete transparency on all sales, waste entries, expenses, POs, and payroll.

import 'package:flutter/material.dart';
import 'qore_shimmer.dart';
import 'package:intl/intl.dart';
import '../services/analytics/ledger_service.dart';
import '../utils/currency_formatter.dart';
import '../services/export/csv_export_service.dart';

class BusinessActivityLedger extends StatefulWidget {
  final List<String> branchIds;
  final DateTimeRange dateRange;
  final bool isDark;
  final Color cardBg;
  final Color innerBoxBg;
  final Color glassBorder;
  final Color appText;
  final Color appTextVariant;
  final List<BoxShadow> shadows;

  const BusinessActivityLedger({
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
  });

  @override
  State<BusinessActivityLedger> createState() => _BusinessActivityLedgerState();
}

class _BusinessActivityLedgerState extends State<BusinessActivityLedger> {
  final LedgerService _ledgerService = LedgerService();
  late Future<List<LedgerEntry>> _future;

  LedgerEntryType? _activeFilter;
  String _searchQuery = '';
  int _pageSize = 25;
  int _currentPage = 0;

  @override
  void initState() {
    super.initState();
    _fetchLedger();
  }

  @override
  void didUpdateWidget(BusinessActivityLedger oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchIds != widget.branchIds ||
        oldWidget.dateRange != widget.dateRange) {
      _fetchLedger();
    }
  }

  void _fetchLedger() {
    setState(() {
      _currentPage = 0;
      _future = _ledgerService.getLedgerEntries(
        widget.branchIds,
        widget.dateRange.start,
        widget.dateRange.end,
      );
    });
  }

  void _exportCsv(BuildContext context, List<LedgerEntry> entries) {
    if (entries.isEmpty) return;

    final rows = <List<dynamic>>[
      [
        'Timestamp',
        'Type',
        'Title',
        'Description',
        'Amount',
        'Impact',
        'Status',
        'Source Collection',
        'Source ID'
      ],
      ...entries.map((e) => [
            DateFormat('yyyy-MM-dd HH:mm:ss').format(e.timestamp),
            e.type.displayName,
            e.title,
            e.description,
            e.amount,
            e.isDebit ? '-Debit' : '+Credit',
            e.status ?? 'N/A',
            e.sourceCollection,
            e.sourceDocId,
          ]),
    ];

    final fileName =
        'Business_Activity_Ledger_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.csv';
    CsvExportService.exportCustomRows(context, fileName, rows);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(24),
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
                  color: const Color(0xFF3B82F6).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.receipt_long_rounded,
                    color: Color(0xFF3B82F6), size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Business Activity Ledger',
                        style: TextStyle(
                            color: widget.appText,
                            fontSize: 18,
                            fontWeight: FontWeight.w800)),
                    Text(
                      'Complete audit log of sales, waste, expenses, purchases, and payroll',
                      style: TextStyle(
                          color: widget.appTextVariant.withOpacity(0.6),
                          fontSize: 13),
                    ),
                  ],
                ),
              ),
              FutureBuilder<List<LedgerEntry>>(
                future: _future,
                builder: (context, snapshot) {
                  final entries = snapshot.data ?? [];
                  return OutlinedButton.icon(
                    onPressed:
                        entries.isEmpty ? null : () => _exportCsv(context, entries),
                    icon: const Icon(Icons.download_rounded, size: 16),
                    label: const Text('Export CSV'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF3B82F6),
                      side: BorderSide(color: widget.glassBorder),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 20),

          // Main FutureBuilder
          FutureBuilder<List<LedgerEntry>>(
            future: _future,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: QoreTableSkeleton(rows: 5, columns: 4),
                );
              }

              if (snapshot.hasError) {
                return Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.red.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.red.withOpacity(0.2)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.error_outline, color: Colors.red),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Failed to load activity ledger: ${snapshot.error}',
                          style: const TextStyle(color: Colors.red),
                        ),
                      ),
                    ],
                  ),
                );
              }

              final allEntries = snapshot.data ?? [];
              final summary = LedgerSummary.fromEntries(allEntries);

              // Client-side filtering for search & category
              final filtered = allEntries.where((e) {
                if (_activeFilter != null && e.type != _activeFilter) {
                  return false;
                }
                if (_searchQuery.isNotEmpty) {
                  final q = _searchQuery.toLowerCase();
                  return e.title.toLowerCase().contains(q) ||
                      e.description.toLowerCase().contains(q) ||
                      e.sourceDocId.toLowerCase().contains(q) ||
                      (e.category != null &&
                          e.category!.toLowerCase().contains(q));
                }
                return true;
              }).toList();

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // KPI Summary Cards
                  _buildSummaryCards(summary),
                  const SizedBox(height: 20),

                  // Search and Filters Bar
                  _buildFilterBar(),
                  const SizedBox(height: 16),

                  // Table of Entries
                  if (filtered.isEmpty)
                    _buildEmptyState()
                  else
                    _buildLedgerTable(filtered),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryCards(LedgerSummary summary) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 800;
        final cards = [
          _kpiTile('Total Sales', CurrencyFormatter.format(summary.totalRevenue),
              Icons.payments_outlined, const Color(0xFF22C55E)),
          _kpiTile('Operating Expenses',
              CurrencyFormatter.format(summary.totalExpenses),
              Icons.receipt_long_outlined, Colors.orange),
          _kpiTile('Purchases (POs)',
              CurrencyFormatter.format(summary.totalPurchases),
              Icons.inventory_2_outlined, const Color(0xFF3B82F6)),
          _kpiTile('Payroll',
              CurrencyFormatter.format(summary.totalPayroll),
              Icons.engineering_outlined, const Color(0xFF8B5CF6)),
          _kpiTile('Waste (Non-Cash)',
              CurrencyFormatter.format(summary.totalWasteLoss),
              Icons.delete_outline, const Color(0xFFEF4444)),
          _kpiTile(
              'Net Cash Flow',
              '${summary.netCashFlow < 0 ? '−' : ''}${CurrencyFormatter.format(summary.netCashFlow.abs())}',
              Icons.bar_chart_rounded,
              summary.netCashFlow >= 0
                  ? const Color(0xFF22C55E)
                  : const Color(0xFFEF4444)),
        ];

        if (compact) {
          return Column(
            children: cards
                .map((c) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: c,
                    ))
                .toList(),
          );
        }

        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: cards
              .map((c) => SizedBox(
                    width: ((constraints.maxWidth - 24) / 3).clamp(180, 360),
                    child: c,
                  ))
              .toList(),
        );
      },
    );
  }

  Widget _kpiTile(String title, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: widget.innerBoxBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: widget.glassBorder),
      ),
      child: Row(
        children: [
          Icon(icon, size: 22, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: widget.appTextVariant.withOpacity(0.65),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: TextStyle(
                    color: color,
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterBar() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Search Input
        Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: widget.innerBoxBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: widget.glassBorder),
          ),
          child: Row(
            children: [
              Icon(Icons.search_rounded,
                  color: widget.appTextVariant.withOpacity(0.5), size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  onChanged: (val) => setState(() => _searchQuery = val),
                  style: TextStyle(color: widget.appText, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'Search by description, ID, or category...',
                    hintStyle: TextStyle(
                      color: widget.appTextVariant.withOpacity(0.4),
                      fontSize: 13,
                    ),
                    border: InputBorder.none,
                    isDense: true,
                  ),
                ),
              ),
              if (_searchQuery.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.clear, size: 16),
                  onPressed: () => setState(() => _searchQuery = ''),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Type Filter Chips
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _filterChip('All Activity', null),
              const SizedBox(width: 8),
              _filterChip('Sales', LedgerEntryType.sales),
              const SizedBox(width: 8),
              _filterChip('Waste', LedgerEntryType.waste),
              const SizedBox(width: 8),
              _filterChip('Expenses', LedgerEntryType.expense),
              const SizedBox(width: 8),
              _filterChip('Purchases', LedgerEntryType.purchase),
              const SizedBox(width: 8),
              _filterChip('Payroll', LedgerEntryType.payroll),
              const SizedBox(width: 8),
              _filterChip('Transfers', LedgerEntryType.transfer),
            ],
          ),
        ),
      ],
    );
  }

  Widget _filterChip(String label, LedgerEntryType? type) {
    final isSelected = _activeFilter == type;
    return FilterChip(
      selected: isSelected,
      label: Text(label),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
        color: isSelected ? Colors.white : widget.appText,
      ),
      selectedColor: const Color(0xFF3B82F6),
      backgroundColor: widget.innerBoxBg,
      side: BorderSide(
          color: isSelected ? const Color(0xFF3B82F6) : widget.glassBorder),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      onSelected: (_) {
        setState(() {
          _activeFilter = type;
          _currentPage = 0;
        });
      },
    );
  }

  Widget _buildEmptyState() {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Center(
        child: Column(
          children: [
            Icon(Icons.assignment_late_outlined,
                size: 48, color: widget.appTextVariant.withOpacity(0.3)),
            const SizedBox(height: 12),
            Text(
              'No matching transactions found.',
              style: TextStyle(
                  color: widget.appTextVariant.withOpacity(0.6), fontSize: 14),
            ),
            const SizedBox(height: 4),
            Text(
              'Try clearing search filters or selecting a wider date range.',
              style: TextStyle(
                  color: widget.appTextVariant.withOpacity(0.4), fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLedgerTable(List<LedgerEntry> entries) {
    final totalPages = (entries.length / _pageSize).ceil();
    final pageStart = _currentPage * _pageSize;
    final pageEnd = (pageStart + _pageSize).clamp(0, entries.length);
    final visibleEntries = entries.sublist(pageStart, pageEnd);

    return Column(
      children: [
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: widget.glassBorder),
          ),
          child: Column(
            children: [
              // Header Row
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: widget.innerBoxBg,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(16)),
                ),
                child: Row(
                  children: [
                    _headerCell('TIME', flex: 2),
                    _headerCell('TYPE', flex: 2),
                    _headerCell('DETAILS & REASON', flex: 4),
                    _headerCell('AMOUNT / IMPACT', flex: 2, align: TextAlign.right),
                  ],
                ),
              ),

              // Rows
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: visibleEntries.length,
                separatorBuilder: (_, __) =>
                    Divider(height: 1, color: widget.glassBorder),
                itemBuilder: (context, index) {
                  final entry = visibleEntries[index];
                  return _buildLedgerRow(entry);
                },
              ),
            ],
          ),
        ),

        // Pagination Bar
        if (totalPages > 1) ...[
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Showing ${pageStart + 1} to $pageEnd of ${entries.length} transactions',
                style: TextStyle(
                    color: widget.appTextVariant.withOpacity(0.6),
                    fontSize: 12),
              ),
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left_rounded),
                    onPressed: _currentPage > 0
                        ? () => setState(() => _currentPage--)
                        : null,
                  ),
                  Text(
                    'Page ${_currentPage + 1} of $totalPages',
                    style: TextStyle(
                        color: widget.appText,
                        fontSize: 12,
                        fontWeight: FontWeight.bold),
                  ),
                  IconButton(
                    icon: const Icon(Icons.chevron_right_rounded),
                    onPressed: _currentPage < totalPages - 1
                        ? () => setState(() => _currentPage++)
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _headerCell(String title,
      {int flex = 1, TextAlign align = TextAlign.left}) {
    return Expanded(
      flex: flex,
      child: Text(
        title,
        textAlign: align,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w800,
          color: widget.appTextVariant.withOpacity(0.6),
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  Widget _buildLedgerRow(LedgerEntry entry) {
    final isWaste = entry.type == LedgerEntryType.waste;
    final rowBg = isWaste ? Colors.amber.withOpacity(0.04) : Colors.transparent;

    final impactColor = entry.type == LedgerEntryType.sales
        ? const Color(0xFF22C55E)
        : entry.isDebit
            ? const Color(0xFFEF4444)
            : widget.appText;

    final sign = entry.type == LedgerEntryType.sales
        ? '+ '
        : entry.isDebit
            ? '− '
            : '';

    return InkWell(
      onTap: () => _showEntryDetails(entry),
      child: Container(
        color: rowBg,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            // Time
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    DateFormat('MMM dd, yyyy').format(entry.timestamp),
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: widget.appText),
                  ),
                  Text(
                    DateFormat('hh:mm a').format(entry.timestamp),
                    style: TextStyle(
                        fontSize: 11,
                        color: widget.appTextVariant.withOpacity(0.5)),
                  ),
                ],
              ),
            ),

            // Type Badge
            Expanded(
              flex: 2,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: _typeColor(entry.type).withOpacity(0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: _typeColor(entry.type).withOpacity(0.3)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(entry.type.icon, size: 14, color: _typeColor(entry.type)),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          entry.type.displayName,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: _typeColor(entry.type),
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Details & Reason
            Expanded(
              flex: 4,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: widget.appText,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    entry.description,
                    style: TextStyle(
                      fontSize: 11,
                      color: widget.appTextVariant.withOpacity(0.6),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),

            // Amount / Impact
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '$sign${CurrencyFormatter.format(entry.amount)}',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      color: impactColor,
                    ),
                  ),
                  if (entry.status != null)
                    Text(
                      entry.status!.toUpperCase(),
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        color: widget.appTextVariant.withOpacity(0.4),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Color _typeColor(LedgerEntryType type) {
    switch (type) {
      case LedgerEntryType.sales:
        return const Color(0xFF22C55E);
      case LedgerEntryType.waste:
        return const Color(0xFFEF4444);
      case LedgerEntryType.expense:
        return Colors.orange;
      case LedgerEntryType.purchase:
        return const Color(0xFF3B82F6);
      case LedgerEntryType.payroll:
        return const Color(0xFF8B5CF6);
      case LedgerEntryType.transfer:
        return Colors.teal;
      case LedgerEntryType.unknown:
        return Colors.grey;
    }
  }

  void _showEntryDetails(LedgerEntry entry) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(entry.type.icon, size: 24, color: _typeColor(entry.type)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.title,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold)),
                  Text(entry.type.displayName,
                      style: TextStyle(
                          fontSize: 12, color: Theme.of(context).hintColor)),
                ],
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _detailRow('Timestamp',
                  DateFormat('yyyy-MM-dd HH:mm:ss').format(entry.timestamp)),
              _detailRow('Impact',
                  '${entry.isDebit ? "- Debit (Expense/Loss)" : "+ Credit (Revenue)"} : ${CurrencyFormatter.format(entry.amount)}'),
              _detailRow('Description', entry.description),
              if (entry.category != null) _detailRow('Category', entry.category!),
              if (entry.status != null) _detailRow('Status', entry.status!),
              _detailRow('Source Collection', entry.sourceCollection),
              _detailRow('Source Doc ID', entry.sourceDocId),
              const Divider(height: 24),
              const Text('Raw Firestore Payload',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.05),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  entry.rawDetails?.toString() ?? 'No payload',
                  style: const TextStyle(fontSize: 10, fontFamily: 'monospace'),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).hintColor,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
