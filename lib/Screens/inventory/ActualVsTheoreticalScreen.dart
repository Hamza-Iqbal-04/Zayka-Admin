import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../main.dart';
import '../../services/export/csv_export_service.dart';
import '../../services/inventory/variance_analysis_service.dart';
import '../../services/inventory/replenishment_service.dart';
import '../../Models/inventory/stock_status.dart';

/// Inventory audit screen comparing recorded stock movement with current stock.
class ActualVsTheoreticalScreen extends StatefulWidget {
  const ActualVsTheoreticalScreen({super.key});
  @override
  State<ActualVsTheoreticalScreen> createState() =>
      _ActualVsTheoreticalScreenState();
}

class _ActualVsTheoreticalScreenState extends State<ActualVsTheoreticalScreen> {
  final VarianceAnalysisService _varianceService = VarianceAnalysisService();
  final ReplenishmentService _replenishmentService = ReplenishmentService();

  Map<String, String> _branchNames = {};
  String? _selectedBranchId;
  // FIX H16: track which branch+period the current report was loaded for so
  // we only call _loadReport when something actually changes, not on every
  // rebuild caused by an ancestor setState.
  String? _reportBranchId;
  String _selectedPeriod = '7d';
  DateTimeRange? _customDateRange;
  bool _isLoading = false;
  Map<String, dynamic>? _report;
  // FIX H15: store the last error so we can show a retry button
  String? _errorMessage;

  bool _initialized = false;

  static String _formatNum(num? val, [int decimals = 3]) {
    if (val == null) return (0.0).toStringAsFixed(decimals);
    final d = val.toDouble();
    if (!d.isFinite) return (0.0).toStringAsFixed(decimals);
    return d.toStringAsFixed(decimals);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      _loadBranchNames();
      final userScope = context.read<UserScopeService>();
      final branchFilter = context.read<BranchFilterService>();
      final ids = branchFilter.getFilterBranchIds(userScope.branchIds);
      if (ids.isNotEmpty) {
        _selectedBranchId = ids.first;
        _loadReport();
      } else if (userScope.branchIds.isNotEmpty) {
        _selectedBranchId = userScope.branchIds.first;
        _loadReport();
      }
    }
  }

  Future<void> _loadBranchNames() async {
    try {
      final names = await _replenishmentService.getBranchNames();
      if (mounted) {
        setState(() {
          _branchNames = names;
          if ((_selectedBranchId == null || _selectedBranchId!.isEmpty) &&
              names.isNotEmpty) {
            _selectedBranchId = names.keys.first;
            _loadReport();
          }
        });
      }
    } catch (e) {
      debugPrint('[ActualVsTheoreticalScreen] Failed to load branch names: $e');
    }
  }

  DateTimeRange _getDateRange() {
    final now = DateTime.now();
    if (_selectedPeriod == 'custom' && _customDateRange != null) {
      return _customDateRange!;
    }
    switch (_selectedPeriod) {
      case '7d':
        return DateTimeRange(
            start: now.subtract(const Duration(days: 7)), end: now);
      case '14d':
        return DateTimeRange(
            start: now.subtract(const Duration(days: 14)), end: now);
      case '30d':
        return DateTimeRange(
            start: now.subtract(const Duration(days: 30)), end: now);
      default:
        return DateTimeRange(
            start: now.subtract(const Duration(days: 7)), end: now);
    }
  }

  Future<void> _loadReport() async {
    if (_selectedBranchId == null || _selectedBranchId!.isEmpty) return;
    // FIX H16: skip if we already have a report for this branch+period
    final rangeKey = _selectedPeriod == 'custom' && _customDateRange != null
        ? '${_customDateRange!.start.millisecondsSinceEpoch}_${_customDateRange!.end.millisecondsSinceEpoch}'
        : _selectedPeriod;
    final key = '$_selectedBranchId|$rangeKey';
    if (_reportBranchId == key && !_isLoading && _report != null) return;
    _reportBranchId = key;
    setState(() {
      _isLoading = true;
      _errorMessage = null; // FIX H15: clear previous error
    });
    try {
      final range = _getDateRange();
      final report = await _varianceService.getVarianceSummary(
        branchId: _selectedBranchId!,
        startDate: range.start,
        endDate: range.end,
      );
      if (mounted) {
        setState(() {
          _report = report;
          _isLoading = false;
        });
      }
    } catch (e, stack) {
      debugPrint('[ActualVsTheoreticalScreen] Error loading report: $e\n$stack');
      // FIX H15: expose the error so the user can see what went wrong
      // and retry, instead of showing a blank screen silently.
      if (mounted) {
        setState(() {
          _isLoading = false;
          _reportBranchId = null; // allow retry
          _errorMessage =
              'Report could not load. Check your connection and try again.';
        });
      }
    }
  }

  Future<void> _exportVarianceReport(
    BuildContext context,
    List<StockVariance> items,
    String branchName,
    DateTimeRange range,
  ) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Export Audit Report',
            style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.table_view, color: Colors.green),
              title: const Text('CSV Format (.csv)'),
              subtitle: const Text('Compatible with spreadsheet tools'),
              onTap: () => Navigator.pop(ctx, 'csv'),
            ),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf, color: Colors.red),
              title: const Text('PDF Format (.pdf)'),
              subtitle: const Text('Printable audit document with header'),
              onTap: () => Navigator.pop(ctx, 'pdf'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;

    final nowStr = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final rangeStr =
        '${DateFormat('yyyy-MM-dd').format(range.start)} to ${DateFormat('yyyy-MM-dd').format(range.end)}';

    if (choice == 'csv') {
      final rows = <List<dynamic>>[];
      rows.add([
        'Ingredient Name',
        'Unit',
        'Opening Stock',
        'Stock In (+)',
        'Stock Out (-)',
        'Transit Shrinkage',
        'Manual Adjustments',
        'Theoretical Stock',
        'Actual Stock',
        'Variance (Diff)',
        'Variance %',
        'Unit Cost',
        'Unexplained Value',
        'Primary Cause',
        'Category',
      ]);

      for (final v in items) {
        rows.add([
          v.ingredientName,
          v.unit,
          _formatNum(v.openingStock, 2),
          _formatNum(v.stockIn, 2),
          _formatNum(v.stockOut, 2),
          _formatNum(v.transitShrinkage, 2),
          _formatNum(v.manualAdjustments, 2),
          _formatNum(v.theoreticalStock, 2),
          _formatNum(v.actualStock, 2),
          _formatNum(v.variance, 2),
          '${_formatNum(v.variancePercent, 1)}%',
          _formatNum(v.unitCost, 2),
          _formatNum(v.unexplainedVarianceValue, 2),
          v.primaryLeakageCauseLabel,
          v.varianceCategory.toUpperCase(),
        ]);
      }

      await CsvExportService.exportCustomRows(
        context,
        'Inventory_Audit_${branchName.replaceAll(' ', '_')}_$nowStr.csv',
        rows,
      );
    } else if (choice == 'pdf') {
      Uint8List? logoBytes;
      try {
        final logoData = await rootBundle.load('assets/chowking.webp');
        logoBytes = logoData.buffer.asUint8List();
      } catch (_) {}

      final pdf = pw.Document();
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4.landscape,
          margin: const pw.EdgeInsets.all(24),
          header: (ctx) => pw.Container(
            padding: const pw.EdgeInsets.only(bottom: 12),
            decoration: const pw.BoxDecoration(
              border: pw.Border(
                  bottom: pw.BorderSide(width: 1, color: PdfColors.grey300)),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    if (logoBytes != null) ...[
                      pw.Container(
                        width: 40,
                        height: 40,
                        child: pw.Image(
                          pw.MemoryImage(logoBytes),
                          fit: pw.BoxFit.contain,
                        ),
                      ),
                      pw.SizedBox(width: 10),
                    ],
                    pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text('Actual vs. Theoretical Inventory Audit',
                            style: pw.TextStyle(
                                fontSize: 16, fontWeight: pw.FontWeight.bold)),
                        pw.Text('Chowking Restaurant  |  Branch: $branchName  |  Period: $rangeStr',
                            style: const pw.TextStyle(
                                fontSize: 10, color: PdfColors.grey700)),
                      ],
                    ),
                  ],
                ),
                pw.Text(
                    'Generated: ${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}',
                    style: const pw.TextStyle(
                        fontSize: 10, color: PdfColors.grey700)),
              ],
            ),
          ),
          footer: (ctx) => pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('Powered by QORE ERP',
                  style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
              pw.Text('Page ${ctx.pageNumber} of ${ctx.pagesCount}',
                  style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
            ],
          ),
          build: (ctx) => [
            pw.SizedBox(height: 10),
            pw.TableHelper.fromTextArray(
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
              headerStyle: pw.TextStyle(
                  fontSize: 9,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white),
              headerDecoration:
                  const pw.BoxDecoration(color: PdfColors.indigo700),
              cellStyle: const pw.TextStyle(fontSize: 8),
              headers: [
                'Ingredient',
                'Opening',
                'In (+)',
                'Out (-)',
                'Theoretical',
                'Actual',
                'Variance',
                'Variance %',
                'Loss Value',
                'Primary Cause',
                'Category',
              ],
              data: items
                  .map((v) => [
                        v.ingredientName,
                        '${_formatNum(v.openingStock, 2)} ${v.unit}',
                        '${_formatNum(v.stockIn, 2)} ${v.unit}',
                        '${_formatNum(v.stockOut, 2)} ${v.unit}',
                        '${_formatNum(v.theoreticalStock, 2)} ${v.unit}',
                        '${_formatNum(v.actualStock, 2)} ${v.unit}',
                        '${_formatNum(v.variance, 2)} ${v.unit}',
                        '${_formatNum(v.variancePercent, 1)}%',
                        _formatNum(v.unexplainedVarianceValue, 2),
                        v.primaryLeakageCauseLabel,
                        v.varianceCategory.toUpperCase(),
                      ])
                  .toList(),
            ),
          ],
        ),
      );
      await Printing.layoutPdf(
        onLayout: (format) async => pdf.save(),
        name: 'Inventory_Audit_${branchName.replaceAll(' ', '_')}_$nowStr.pdf',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter
        .getFilterBranchIds(userScope.branchIds)
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toList();

    List<String> effectiveBranchIds = branchIds;
    if (effectiveBranchIds.isEmpty) {
      if (userScope.branchIds.isNotEmpty) {
        effectiveBranchIds = userScope.branchIds
            .map((id) => id.trim())
            .where((id) => id.isNotEmpty)
            .toList();
      }
      if (effectiveBranchIds.isEmpty && _branchNames.isNotEmpty) {
        effectiveBranchIds = _branchNames.keys
            .map((id) => id.trim())
            .where((id) => id.isNotEmpty)
            .toList();
      }
    }

    if (effectiveBranchIds.isNotEmpty &&
        (_selectedBranchId == null ||
            !effectiveBranchIds.contains(_selectedBranchId))) {
      // FIX H16: only schedule this once; _loadReport itself guards against
      // duplicate calls via _reportBranchId so repeated builds are safe.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _selectedBranchId = effectiveBranchIds.first);
        _loadReport();
      });
    }
    final branchItems = SafeDropdown.uniqueItems(
      effectiveBranchIds.map(
        (bid) => DropdownMenuItem<String>(
          value: bid,
          child: Text(_branchNames[bid] ?? bid),
        ),
      ),
    );
    final selectedBranchId = SafeDropdown.value(_selectedBranchId, branchItems);

    return Column(
      children: [
        // Controls bar
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF303134) : Colors.white,
            border: Border(
                bottom: BorderSide(
              color: isDark
                  ? const Color(0xFF3C4043).withOpacity(0.15)
                  : Colors.black.withOpacity(0.06),
            )),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isNarrow = constraints.maxWidth < 820;
              final controls = <Widget>[
                // Branch selector
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: isDark
                          ? const Color(0xFF3C4043).withOpacity(0.15)
                          : Colors.black.withOpacity(0.06),
                    ),
                    borderRadius: BorderRadius.circular(16),
                    color: isDark
                        ? const Color(0xFF202124)
                        : const Color(0xFFF9FAFB),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: selectedBranchId,
                      hint: const Text('Select Branch',
                          style: TextStyle(fontSize: 14)),
                      isDense: true,
                      style: TextStyle(
                          fontSize: 14,
                          color: theme.textTheme.bodyMedium?.color),
                      items: branchItems,
                      onChanged: (v) {
                        setState(() => _selectedBranchId = v);
                        _loadReport();
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                // Period selector
                ...['7d', '14d', '30d'].map((p) => Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(
                            p == '7d'
                                ? '7 Days'
                                : p == '14d'
                                    ? '14 Days'
                                    : '30 Days',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: _selectedPeriod == p
                                    ? Colors.white
                                    : theme.textTheme.bodyMedium?.color)),
                        selected: _selectedPeriod == p,
                        selectedColor: primary,
                        onSelected: (_) {
                          // FIX M10: setState so the chip highlight updates
                          // immediately, before the async _loadReport completes.
                          setState(() {
                            _selectedPeriod = p;
                            _reportBranchId = null; // force reload
                          });
                          _loadReport();
                        },
                        visualDensity: VisualDensity.compact,
                      ),
                    )),
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(
                      _selectedPeriod == 'custom' && _customDateRange != null
                          ? '${DateFormat('MM/dd').format(_customDateRange!.start)} - ${DateFormat('MM/dd').format(_customDateRange!.end)}'
                          : 'Custom',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: _selectedPeriod == 'custom'
                            ? Colors.white
                            : theme.textTheme.bodyMedium?.color,
                      ),
                    ),
                    selected: _selectedPeriod == 'custom',
                    selectedColor: primary,
                    onSelected: (_) async {
                      final picked = await showDateRangePicker(
                        context: context,
                        firstDate: DateTime(2022),
                        lastDate: DateTime.now(),
                        initialDateRange: _customDateRange ??
                            DateTimeRange(
                              start: DateTime.now()
                                  .subtract(const Duration(days: 7)),
                              end: DateTime.now(),
                            ),
                      );
                      if (picked != null) {
                        setState(() {
                          _selectedPeriod = 'custom';
                          _customDateRange = picked;
                          _reportBranchId = null;
                        });
                        _loadReport();
                      }
                    },
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                if (!isNarrow) const Spacer() else const SizedBox(width: 16),
                if (_report != null)
                  OutlinedButton.icon(
                    onPressed: _isLoading
                        ? null
                        : () {
                            final items =
                                (_report!['report'] as List<StockVariance>?) ??
                                    <StockVariance>[];
                            final bName = _selectedBranchId != null
                                ? (_branchNames[_selectedBranchId!] ??
                                    _selectedBranchId!)
                                : 'Branch';
                            _exportVarianceReport(
                                context, items, bName, _getDateRange());
                          },
                    icon: const Icon(Icons.download_rounded, size: 16),
                    label: const Text('Export Audit'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                    ),
                  ),
                const SizedBox(width: 8),
                IconButton(
                    onPressed: () {
                      setState(() => _reportBranchId = null);
                      _loadReport();
                    },
                    icon: const Icon(Icons.refresh, size: 18),
                    tooltip: 'Refresh'),
              ];
              if (isNarrow) {
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: controls),
                );
              }
              return Row(children: controls);
            },
          ),
        ),
        // Content
        Expanded(
          child: _isLoading
              ? const QoreAnalyticsSkeleton(showChart: false, tableRows: 7)
              // FIX H15: show error state with a retry button
              : _errorMessage != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.error_outline,
                              size: 48, color: Colors.red.shade300),
                          const SizedBox(height: 12),
                          Text(_errorMessage!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: theme.textTheme.bodyMedium?.color)),
                          const SizedBox(height: 16),
                          ElevatedButton.icon(
                            onPressed: () {
                              setState(() => _reportBranchId = null);
                              _loadReport();
                            },
                            icon: const Icon(Icons.refresh),
                            label: const Text('Retry'),
                          ),
                        ],
                      ),
                    )
                  : _report == null
                      ? Center(
                          child: Text('Select a branch to view audit report',
                              style: TextStyle(
                                  color: theme.textTheme.bodySmall?.color)))
                      : _buildReport(theme, isDark, primary),
        ),
      ],
    );
  }

  Widget _buildReport(ThemeData theme, bool isDark, Color primary) {
    // FIX H17: safe-cast every key with a fallback so missing or
    // differently-typed keys never throw a CastError.
    final critical = (_report!['critical'] as int?) ?? 0;
    final concerning = (_report!['concerning'] as int?) ?? 0;
    final items =
        (_report!['report'] as List<StockVariance>?) ?? <StockVariance>[];
    final acceptable =
        items.where((v) => v.varianceCategory == 'acceptable').length;
    final total = (_report!['totalItems'] as int?) ?? items.length;
    final avgVariance = (_report!['avgVariancePercent'] as num?)?.toDouble() ?? 0.0;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Text(
            'Audit Report',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: theme.textTheme.bodyLarge?.color,
            ),
          ),
        ),
        // Summary cards
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _summaryCard('Total Items', '$total', Icons.inventory_2, primary, theme),
            _summaryCard('Critical', '$critical', Icons.error, Colors.red, theme),
            _summaryCard('Concerning', '$concerning', Icons.warning, Colors.orange, theme),
            _summaryCard('Acceptable', '$acceptable', Icons.check_circle, Colors.green, theme),
            _summaryCard('Avg Difference', '${_formatNum(avgVariance, 2)}%', Icons.analytics, Colors.blue, theme),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.blue.withOpacity(0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.blue.withOpacity(0.2)),
          ),
          child: Row(
            children: [
              const Icon(Icons.info_outline, size: 18, color: Colors.blue),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Audit baseline is anchored to the most recent physical count prior to the audit window, factoring in all subsequent sales deductions, prep logs, waste entries, and supplier receipts.',
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.blue.shade200 : Colors.blue.shade900,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // Table header & rows wrapped in responsive horizontal scroll
        LayoutBuilder(
          builder: (context, constraints) {
            final tableWidth =
                constraints.maxWidth > 1050 ? constraints.maxWidth : 1050.0;
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: tableWidth,
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        color: primary.withOpacity(0.05),
                        borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(24)),
                      ),
                      child: Row(
                        children: [
                          const Expanded(
                              flex: 3,
                              child: Text('INGREDIENT',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5))),
                          const Expanded(
                              flex: 2,
                              child: Text('OPENING',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5),
                                  textAlign: TextAlign.right)),
                          const Expanded(
                              flex: 2,
                              child: Text('IN (+)',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5),
                                  textAlign: TextAlign.right)),
                          const Expanded(
                              flex: 2,
                              child: Text('OUT (−)',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5),
                                  textAlign: TextAlign.right)),
                          const Expanded(
                              flex: 2,
                              child: Text('THEORETICAL',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5),
                                  textAlign: TextAlign.right)),
                          const Expanded(
                              flex: 2,
                              child: Text('ACTUAL',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5),
                                  textAlign: TextAlign.right)),
                          const Expanded(
                              flex: 2,
                              child: Text('DIFFERENCE',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5),
                                  textAlign: TextAlign.right)),
                        ],
                      ),
                    ),
                    if (items.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(64.0),
                        child: Center(
                          child: Column(
                            children: [
                              Icon(Icons.inventory_2_outlined,
                                  size: 48, color: Colors.grey.shade400),
                              const SizedBox(height: 16),
                              Text('No variance records found.',
                                  style: TextStyle(
                                      color: Colors.grey.shade600,
                                      fontSize: 16)),
                            ],
                          ),
                        ),
                      )
                    else
                      ...items.map((v) {
                        Color vColor;
                        switch (v.varianceCategory) {
                          case 'critical':
                            vColor = Colors.red;
                            break;
                          case 'concerning':
                            vColor = Colors.orange;
                            break;
                          case 'warning':
                            vColor = Colors.amber.shade700;
                            break;
                          default:
                            vColor = Colors.green;
                        }
                        final totalIn = v.stockIn;
                        final totalOut = v.stockOut;

                        return Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 10),
                          decoration: BoxDecoration(
                            border: Border(
                                bottom: BorderSide(
                                    color: theme.dividerColor.withOpacity(0.5))),
                            color: v.hasSignificantVariance
                                ? vColor.withOpacity(0.03)
                                : null,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                  flex: 3,
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(v.ingredientName,
                                            style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                                color: theme
                                                    .textTheme.bodyLarge?.color)),
                                        Text(v.unit,
                                            style: TextStyle(
                                                fontSize: 12,
                                                color: theme
                                                    .textTheme.bodySmall?.color)),
                                      ])),
                              Expanded(
                                  flex: 2,
                                  child: Text(_formatNum(v.openingStock, 3),
                                      style: TextStyle(
                                          fontSize: 14,
                                          color: theme
                                              .textTheme.bodyMedium?.color),
                                      textAlign: TextAlign.right)),
                              Expanded(
                                  flex: 2,
                                  child: Text('+${_formatNum(totalIn, 3)}',
                                      style: const TextStyle(
                                          fontSize: 14, color: Colors.green),
                                      textAlign: TextAlign.right)),
                              Expanded(
                                  flex: 2,
                                  child: Text('-${_formatNum(totalOut, 3)}',
                                      style: const TextStyle(
                                          fontSize: 14, color: Colors.red),
                                      textAlign: TextAlign.right)),
                              Expanded(
                                  flex: 2,
                                  child: Text(
                                      _formatNum(v.theoreticalClosing, 3),
                                      style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: theme
                                              .textTheme.bodyLarge?.color),
                                      textAlign: TextAlign.right)),
                              Expanded(
                                  flex: 2,
                                  child: Text(_formatNum(v.actualClosing, 3),
                                      style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: theme
                                              .textTheme.bodyLarge?.color),
                                      textAlign: TextAlign.right)),
                              Expanded(
                                  flex: 2,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                        color: vColor.withOpacity(0.1),
                                        borderRadius:
                                            BorderRadius.circular(4)),
                                    child: Text(
                                      '${v.variance >= 0 ? '+' : ''}${_formatNum(v.variance, 3)} (${_formatNum(v.variancePercent, 2)}%)',
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: vColor),
                                      textAlign: TextAlign.right,
                                    ),
                                  )),
                            ],
                          ),
                        );
                      }),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _summaryCard(
      String label, String value, IconData icon, Color color, ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    return Container(
      width: 200,
      padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
              color: isDark ? glassBorder : color.withOpacity(0.15), width: 1),
          boxShadow: [
            BoxShadow(
              color: isDark
                  ? Colors.black.withOpacity(0.25)
                  : Colors.black.withOpacity(0.06),
              blurRadius: 32,
              spreadRadius: -4,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
                color: color.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -1.0,
                    color: theme.textTheme.bodyLarge?.color,
                  ),
                ),
                Text(
                  label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: theme.textTheme.bodySmall?.color?.withOpacity(0.6),
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
        ]),
      );
  }
}
